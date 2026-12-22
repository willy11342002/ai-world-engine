"""回合流程。只有這裡（以及它呼叫的程式規則）會改變世界；LLM 只能提議。"""
from __future__ import annotations

import re
from collections import deque

from . import context
from .llm import LLM, LLMError
from .memory import grams, record
from .models import (Act, Audit, Character, Claim, Event, Hints, Intent, Item, Location, Memory, Mention,
                     NpcAct, Observation, Op, Scene, ScheduleSlot, TurnReport, World)
from .perception import perceive, roll, sound_level

MAX_NPCS = 3
STALL_LIMIT = 3
SLICE = 30
STAY = 60  # 互動或來訪後，至少停留的分鐘數
# 「再往上推一層」的說法。沒有指向真實存在的決策者時，一律退回重寫。
PASS_THE_BUCK = re.compile(
    r"上面的人|上面還有|上頭|更上層|更高層|高層(?:決定|說|不)|幕後|背後(?:的人|還有|那位)|老闆的老闆|真正做主的")
OWNERSHIP = re.compile(r"持有|擁有|獲得|身上|身分|身份|金額|現金|存款")
PUSH = "你決定主動推動局勢：說出一件你確實知道、對對方有用的事，或提出一個具體的條件或要求。不要再拖延。"


class Engine:
    def __init__(self, world: World, llm: LLM, store=None):
        self.world, self.llm, self.store = world, llm, store
        self.report = TurnReport(turn=world.turn, player_input="")
        self.busy: set[str] = set()  # 這回合正在互動、不受作息移動的角色

    # ================= 對外介面 =================
    def play(self, text: str) -> TurnReport:
        """進行一回合。中途出現例外時，世界會維持在回合開始前的樣子。"""
        before = self.world
        self.world = before.model_copy(deep=True)
        self.world.turn += 1
        self.report = TurnReport(turn=self.world.turn, player_input=text)
        self.busy = set()
        first_call = len(self.llm.calls)
        try:
            self._turn(text)
        except BaseException:
            self.world = before
            raise
        self.report.calls = list(self.llm.calls[first_call:])
        if not self.report.advanced:
            self.world = before
            return self.report
        self.report.changes = diff(before, self.world)
        if self.store:
            self.store.save(self.world, self.report)
        return self.report

    def hint(self) -> str:
        try:
            out = self.llm.ask("hint", context.HINT_SYSTEM, context.build_hint(self.world), Hints)
            options = out.options[:3]
        except LLMError:
            here = self.world.locations[self.world.characters[self.world.player].location]
            people = [c.name for c in self.world.present(here.id, self.world.player)]
            options = [f"和{people[0]}聊聊" if people else "找個人聊聊",
                       f"在{here.name}仔細翻找", "什麼都不管，出門走走"]
        return "\n".join(f"・{o}" for o in options)

    # ================= 回合流程 =================
    def _turn(self, text: str) -> None:
        w, r = self.world, self.report
        try:
            intent = self.llm.ask("parse", context.PARSE_SYSTEM, context.build_parse(w, text), Intent)
        except LLMError as e:
            # 解析失敗時絕不能把原文當成行動，否則隱藏的內容會外洩
            r.advanced, r.text = False, f"（這句沒有處理成功，世界沒有變化。{e}）"
            return
        if intent.asks_hint:
            r.advanced, r.text = False, self.hint()
            return
        if intent.interest and intent.interest not in w.interests:
            w.interests = (w.interests + [intent.interest])[-10:]

        minutes = max(1, min(intent.minutes, 240))
        minutes += self.perform(w.player, intent, noise=intent.noise)
        self._npcs_react(intent)
        self.advance(minutes)
        w.stall = w.stall + 1 if intent.seeking and not r.progress else 0
        self._narrate()

    # ================= 事件與感知 =================
    def emit(self, actor: str | None, location: str, own: bool = True, walk: bool = False, **kw) -> Event:
        """own=False 代表 NPC 照作息走動：其他 NPC 不記錄，免得擠掉真正重要的記憶。"""
        w = self.world
        for key in ("visible", "speech", "concealed", "noise"):
            kw[key] = (kw.get(key) or "").strip().rstrip("。")
        kw["speech"] = kw["speech"].replace("「", "『").replace("」", "』")
        e = Event(id=w.next_id("e"), turn=w.turn, time=w.time, actor=actor, location=location, routine=not own, **kw)
        obs = perceive(w, e)
        if not own:
            obs = [o for o in obs if o.character == w.player]
        record(w, obs, minor=walk)
        self.report.events.append(e)
        self.report.observations.extend(obs)
        if e.speech and actor:
            w.claims.append(Claim(speaker=actor, text=e.speech, event_id=e.id, turn=w.turn))
        return e

    def note(self, cid: str, event_id: str, text: str, importance: int = 6) -> None:
        """只有當事人知道的內容，例如讀到的文字。"""
        o = Observation(event_id=event_id, turn=self.world.turn, character=cid, channel="self", text=text)
        record(self.world, [o])
        self.world.memories[-1].importance = importance
        self.report.observations.append(o)

    # ================= 行動判定（玩家與 NPC 共用） =================
    def perform(self, cid: str, act: Act, noise: str = "") -> int:
        """執行一個角色的行動，回傳額外耗費的分鐘數。"""
        w = self.world
        me = w.characters[cid]
        missing = [n for n in act.needs_items if not self._usable(cid, n)]
        for n in missing:
            self._result(cid, f"你手邊沒有「{n}」，這件事做不到")
        ok, minutes = not missing, 0

        def say(**extra) -> None:
            target = w.find("characters", act.speech_target)
            targets = [target.id] if target and self._can_hear(cid, target, act.volume) else []
            if act.speech and act.speech_target and not targets:
                self._result(cid, f"{act.speech_target}不在聽得到的地方")
            self.emit(cid, me.location, speech=act.speech, targets=targets, volume=act.volume, **extra)

        if act.speech and act.speech_before_move:
            say()
        for op in act.ops[:5]:
            if missing and op.kind not in ("move", "wait"):
                continue
            done, extra = self._op(cid, op)
            ok, minutes = ok and done, minutes + extra
        # 有任何一步沒做到，就不採用文字描述，避免用敘述繞過判定
        visible = act.visible_action if ok else ""
        concealed = act.concealed_action if ok else ""
        speech = "" if act.speech_before_move else act.speech
        if visible or concealed or speech:
            if speech:
                say(visible=visible, concealed=concealed, noise=noise if ok else "")
            else:
                self.emit(cid, me.location, visible=visible, concealed=concealed, noise=noise if ok else "")
        if act.inner:
            w.memories.append(Memory(character=cid, turn=w.turn, text=f"你心想：{act.inner}",
                                     importance=2, private=True))
        return minutes

    def _result(self, cid: str, text: str) -> None:
        if cid == self.world.player:
            self.report.results.append(text)

    def _progress(self, cid: str, text: str) -> None:
        if cid == self.world.player:
            self.report.progress.append(text)

    def _usable(self, cid: str, name: str) -> bool:
        w = self.world
        if name in ("錢", "現金", "鈔票"):
            return w.characters[cid].money > 0
        item = w.find("items", name)
        return bool(item) and (item.holder == cid or (
            item.holder is None and item.location == w.characters[cid].location and not item.hidden))

    def _can_hear(self, cid: str, other: Character, volume: str) -> bool:
        here = self.world.characters[cid].location
        if other.location is None or here is None:
            return False
        return other.location == here or bool(sound_level(self.world, here, other.location, volume))

    def _op(self, cid: str, op: Op) -> tuple[bool, int]:
        w = self.world
        me = w.characters[cid]
        person = w.find("characters", op.target)
        near = bool(person) and person.id != cid and person.location == me.location

        def fail(text: str) -> tuple[bool, int]:
            self._result(cid, text)
            return False, 0

        def show(text: str, noise: str = "") -> Event:
            return self.emit(cid, me.location, **({"concealed": text} if op.concealed
                                                  else {"visible": text, "noise": noise}))

        if op.kind == "move":
            place = w.find("locations", op.target) or (w.locations.get(person.location or "") if person and near else None)
            if not place:
                return fail(f"你不知道怎麼去「{op.target or '那裡'}」")
            return self.go(cid, place.id, op.use_key, op.concealed)

        if op.kind == "wait":
            return True, max(1, min(op.amount, 1440))

        if op.kind in ("take", "give", "examine"):
            item = w.find("items", op.item or op.target)
            label = op.item or op.target or "東西"
            if op.kind == "give":
                if not item or item.holder != cid:
                    return fail(f"你身上沒有「{label}」")
                if not near:
                    return fail("對方不在這裡")
                item.holder = person.id
                show(f"把{item.name}交給{person.name}")
                self._progress(cid, f"交出{item.name}")
                return True, 0
            if op.kind == "examine":
                if not item or not self._usable(cid, item.name):
                    return fail(f"這裡沒有看到「{label}」")
                e = show(f"查看{item.name}")
                text = "。".join(x.rstrip("。") for x in (item.description, item.content) if x) or "沒什麼特別的"
                self.note(cid, e.id, f"你查看{item.name}：{text}")
                if item.content:
                    self._progress(cid, f"得知{item.name}的內容")
                return True, 5
            owner = w.characters.get(item.holder) if item and item.holder else None
            if item and item.holder == cid:
                return True, 0
            if not item or item.hidden or (owner.location if owner else item.location) != me.location:
                return fail(f"這裡沒有看到「{label}」")
            if not item.portable:
                return fail(f"{item.name}搬不走")
            if owner and roll(w) < 0.6:
                self.emit(cid, me.location, visible=f"想拿走{owner.name}的{item.name}，被當場發現")
                return False, 0
            item.holder, item.location = cid, None
            show(f"拿走{item.name}")
            self._progress(cid, f"取得{item.name}")
            return True, 1

        if op.kind == "pay":
            if op.amount <= 0 or op.amount > me.money:
                return fail(f"你沒有 {op.amount} 元可以付")
            if not near:
                return fail("對方不在這裡")
            me.money -= op.amount
            person.money += op.amount
            show(f"付給{person.name} {op.amount} 元")
            self._progress(cid, f"付出 {op.amount} 元")
            return True, 0

        if op.kind == "search":
            show("四處翻找", noise="翻東西的聲音")
            found = []
            for i in w.items.values():
                if i.hidden and i.location == me.location:
                    match = bool(grams(op.text) & grams(i.name + i.hidden_hint))
                    if roll(w) >= i.difficulty - (0.3 if match else 0):
                        i.hidden = False
                        found.append(i)
            for i in found:
                self.note(cid, self.report.events[-1].id, f"你在{i.hidden_hint or '角落'}找到{i.name}")
                self._progress(cid, f"找到{i.name}")
            if not found:
                self._result(cid, "翻了一陣子，沒找到特別的東西")
            return True, 10

        if op.kind == "invite":
            home = w.locations.get(me.location or "")
            if not home or cid not in home.residents:
                return fail("這裡不是你的住處，你不能讓人進來")
            if not person:
                return fail("沒有這個人")
            w.permissions.append(f"{person.id}:{home.id}")
            self.emit(cid, home.id, visible=f"打開門，示意{person.name}可以進來")
            if person.location == home.door and not person.is_player:
                self.go(person.id, home.id)
                person.stay_until = w.time + STAY
            elif person.location == home.door:
                self.note(person.id, self.report.events[-1].id, f"{me.name}打開門，示意你可以進去", 4)
            return True, 0

        if op.kind == "decide":
            topic = next((t for t in me.authority if op.topic and (op.topic in t or t in op.topic)), None)
            if not topic:
                self.report.rejected.append(f"{me.name}無權決定「{op.topic}」：{op.text}")
                return fail(f"你沒有權力決定「{op.topic}」")
            old = [f for f in w.facts if f.subject == me.name and f.relation == topic and not f.locked]
            w.facts = [f for f in w.facts if f not in old]
            error = w.add_fact(me.name, topic, op.text, f"{me.name}的決定")
            if error:
                w.facts.extend(old)
                self.report.rejected.append(f"{op.text}：{error}")
                return fail("這個決定和既有的事實衝突")
            e = show(f"正式決定「{topic}」：{op.text}")
            for m in w.memories:
                if m.event_id == e.id:
                    m.importance = 9
            self.report.progress.append(f"{me.name}決定：{op.text}")
            return True, 0

        # attempt：其他有難度的行動
        d, x = max(0.05, min(op.difficulty, 0.95)), roll(w)
        outcome = "成功" if x >= d + 0.15 else "成功，但付出一點代價" if x >= d else \
            "只成功了一部分" if x >= d - 0.15 else "失敗"
        show(f"試著{op.text}，結果{outcome}")
        won = x >= d
        if won:
            self._progress(cid, op.text)
            f = op.result_fact
            if f and len(f) == 3 and all(f):
                error = "不能靠敘述取得物品、金錢或身分" if OWNERSHIP.search(f[1]) else w.add_fact(*f, source="行動結果")
                if error:
                    self.report.rejected.append(f"{'｜'.join(f)}：{error}")
        return won, 10

    # ================= 移動 =================
    def _path(self, start: str, end: str) -> list[str] | None:
        queue, seen = deque([[start]]), {start}
        while queue:
            path = queue.popleft()
            if path[-1] == end:
                return path[1:]
            for n in self.world.locations[path[-1]].adjacent:
                # 不能把別人的家當成通道
                if n not in seen and (n == end or not self.world.locations[n].residents):
                    seen.add(n)
                    queue.append(path + [n])
        return None

    def go(self, cid: str, dest: str, use_key: bool = False, concealed: bool = False,
           own: bool = True) -> tuple[bool, int]:
        w = self.world
        me, place = w.characters[cid], w.locations[dest]
        if me.location == dest:
            return True, 0
        has_key = any(w.items[k].holder == cid for k in place.keys if k in w.items)
        allowed = not place.residents or cid in place.residents or f"{cid}:{dest}" in w.permissions
        entering = allowed or (use_key and has_key)
        if use_key and not allowed and not has_key:
            self._result(cid, f"你沒有{place.name}的鑰匙")
        goal = dest if entering or not place.door else place.door
        steps = 0
        if me.location != goal:
            if me.location is not None:
                path = self._path(me.location, goal)
                if path is None:
                    self._result(cid, f"從這裡到不了{place.name}")
                    return False, 0
                steps = len(path)
                w.permissions = [p for p in w.permissions if p != f"{cid}:{me.location}"]
                self.emit(cid, me.location, own=own, walk=True,
                          **{"concealed" if concealed else "visible": "偷偷離開" if concealed else "離開了"})
            me.location, me.asleep, me.activity = goal, False, ""
            name = w.locations[goal].name
            self.emit(cid, goal, own=own, walk=True,
                      **{"concealed" if concealed else "visible": f"{'悄悄' if concealed else ''}來到{name}"})
        if goal == dest:
            return True, steps
        self.emit(cid, goal, visible=f"敲了敲{place.name}的門", noise="敲門聲", knock=True,
                  targets=[c for c in place.residents if w.characters[c].location == dest])
        if not any(w.characters[c].location == dest for c in place.residents):
            self._result(cid, f"{place.name}沒有人應門")
        return True, steps + 1

    # ================= NPC =================
    def _responders(self, intent: Intent) -> list[str]:
        """只有確實感知到玩家、而且有理由反應的人，才會呼叫 LLM。"""
        w, p = self.world, self.world.characters[self.world.player]
        mine = {e.id: e for e in self.report.events if e.actor == p.id}
        ranked: dict[str, int] = {}
        for o in self.report.observations:
            e = mine.get(o.event_id)
            if not e or o.character == p.id:
                continue
            c = w.characters[o.character]
            if o.character in e.targets:
                ranked[c.id] = 0
            elif c.location == p.location and (e.speech or e.visible or o.channel == "partial"):
                ranked[c.id] = min(ranked.get(c.id, 9), 1)
        return sorted(ranked, key=ranked.get)[:MAX_NPCS]

    def _npcs_react(self, intent: Intent) -> None:
        w = self.world
        who = self._responders(intent)
        push = intent.seeking and w.stall + 1 >= STALL_LIMIT and not self.report.progress
        if push and not who:
            helper = self._helper()
            if helper:
                self.go(helper, w.characters[w.player].location)
                w.characters[helper].stay_until = w.time + STAY
                who = [helper]
        for i, cid in enumerate(who):
            self.busy.add(cid)
            self._npc(cid, PUSH if push and i == 0 else "")
        if push and who:
            w.stall = 0
            self.report.progress.append(f"{w.name(who[0])}主動推動局勢")

    def _helper(self) -> str | None:
        w = self.world
        pool = [c for c in w.characters.values()
                if not c.is_player and not c.minor and c.location and not c.asleep]
        return max(pool, key=lambda c: w.rel(c.id, w.player).trust).id if pool else None

    def _npc(self, cid: str, directive: str) -> None:
        w, r = self.world, self.report
        c = w.characters[cid]
        c.asleep, c.activity = False, "正在和人互動"
        c.stay_until = w.time + STAY
        now = {e.id for e in r.events}
        act, problem = None, ""
        for _ in range(2):
            extra = "\n".join(x for x in (directive, problem) if x)
            prompt = context.build_npc(w, cid, now, extra)
            r.npc_inputs[cid] = prompt
            try:
                act = self.llm.ask("npc", context.NPC_SYSTEM, prompt, NpcAct)
            except LLMError as e:
                r.rejected.append(f"{c.name}沒有反應：{e}")
                return
            reason = self._stalling(cid, act)
            if not reason:
                break
            r.rejected.append(f"{c.name}的回應被退回：{reason}（{act.speech}）")
            problem = f"剛才的回應不成立：{reason}。請直接回應，或明確說出能決定的人是誰。"
        else:
            act.speech, act.speech_target, act.mentions = "", None, []
            act.visible_action = "沉默了一下，沒有正面回答"
        for m in act.mentions[:2]:
            self._admit(m, speaker=c)
        if act.speech and not w.find("characters", act.speech_target):
            act.speech_target = w.player  # 沒指定對象時，就是在回應玩家
        self.perform(cid, act)
        rel = w.rel(cid, w.player)
        dt, df = (max(-10, min(10, x)) for x in (act.trust_delta, act.fear_delta))
        rel.trust = max(-100, min(100, rel.trust + dt))
        rel.fear = max(0, min(100, rel.fear + df))
        if abs(dt) >= 5 or abs(df) >= 5:
            r.progress.append(f"{c.name}的態度明顯改變")
        c.beliefs = (c.beliefs + [b for b in act.beliefs if b not in c.beliefs])[-30:]
        if act.memory:
            w.memories.append(Memory(character=cid, turn=w.turn, text=act.memory,
                                     importance=max(1, min(act.importance, 10)), private=True))

    def _stalling(self, cid: str, act: NpcAct) -> str:
        """擋下「再往上推一層」。能決定的人必須已經存在。"""
        boss = self.world.find("characters", act.defer_to)
        if act.defer_to and (not boss or boss.id == cid or not boss.authority):
            return f"「{act.defer_to}」不是已存在、能做決定的人"
        if any(m.higher_authority for m in act.mentions):
            return "不能新增更上層的決策者"
        if not boss and PASS_THE_BUCK.search(act.speech):
            return "把決定推給沒有指名的人"
        return ""

    # ================= 新內容 =================
    def _admit(self, m: Mention, speaker: Character | None = None) -> None:
        """讓世界長出新的人或地點。存進去之後就是事實，不能反悔。"""
        w, r = self.world, self.report
        name = m.name.strip()
        if not name or len(name) > 20 or w.find("characters", name) or w.find("locations", name) \
                or w.find("items", name):
            return
        if m.higher_authority or PASS_THE_BUCK.search(m.description):
            r.rejected.append(f"不能新增更上層的決策者：{name}")
            return
        here = w.locations[w.characters[w.player].location]
        public = here if not here.residents else w.locations[here.door] if here.door else here
        source = speaker.name if speaker else "場景"
        if m.kind == "person":
            cid = w.next_id("npc")
            person = Character(id=cid, name=name, minor=True, public=m.description,
                               core_facts=[f"你是{name}。{m.description}"])
            if speaker:
                # 被提到的人必須真的找得到，線索才能兌現
                spots = [l for l in w.locations.values() if not l.residents]
                spot = spots[int(roll(w) * len(spots))]
                person.schedule = [ScheduleSlot(start="17:00", end="21:00", location=spot.id)]
                w.add_fact(name, "傍晚常出現在", spot.name, source)
                w.rel(speaker.id, cid).reason = f"傍晚常在{spot.name}"
            else:
                person.location = here.id
            w.characters[cid] = person
            w.rel(w.player, cid).reason = m.description
            w.add_fact(name, "身分", m.description or "普通人", source)
        elif m.kind == "place":
            lid = w.next_id("loc")
            w.locations[lid] = Location(id=lid, name=name, description=m.description, adjacent=[public.id])
            public.adjacent.append(lid)
        elif not speaker:
            iid = w.next_id("item")
            w.items[iid] = Item(id=iid, name=name, location=here.id, description=m.description, portable=False)
        else:
            return  # 角色口頭提到的物品只算宣稱

    # ================= 時間與背景世界 =================
    def advance(self, minutes: int) -> None:
        w = self.world
        while minutes > 0:
            step = min(SLICE, minutes)
            w.time += step
            minutes -= step
            if self._processes():
                return  # 有事找上門，等待就到此為止
            self._schedules()
            self._gossip()

    def _schedules(self) -> None:
        w = self.world
        now = f"{w.time // 60 % 24:02d}:{w.time % 60:02d}"
        for c in w.characters.values():
            if c.is_player or c.id in self.busy or w.time < c.stay_until:
                continue
            for s in c.schedule:
                inside = s.start <= now < s.end if s.start < s.end else now >= s.start or now < s.end
                if not inside:
                    continue
                if s.location is None:
                    if c.location is not None:
                        self.emit(c.id, c.location, own=False, visible="離開了")
                        c.location = None
                elif c.location != s.location:
                    self.go(c.id, s.location, own=False)
                if c.location == s.location:
                    c.activity, c.asleep = s.activity, s.asleep
                break

    def _holds(self, k) -> bool:
        w = self.world
        if k.kind == "at":
            return k.subject in w.characters and w.characters[k.subject].location == k.object
        hit = any(f.subject == k.subject and f.relation == k.relation and k.object in ("", f.object)
                  for f in w.facts)
        return hit if k.kind == "fact" else not hit

    def _processes(self) -> bool:
        """時間到了就發生，不管玩家有沒有在意。回傳玩家是否當場遇上。"""
        w = self.world
        start = len(self.report.observations)
        for p in w.processes:
            hh, mm = map(int, p.at.split(":"))
            if p.status != "pending" or w.time < (p.day - 1) * 1440 + hh * 60 + mm:
                continue
            if not all(self._holds(k) for k in p.conditions):
                p.status = "cancelled"
                continue
            p.status = "done"
            for e in p.effects:
                self._effect(e)
        return any(o.character == w.player and o.channel != "heard_muffled"
                   for o in self.report.observations[start:])

    def _effect(self, e) -> None:
        w = self.world
        c = w.characters.get(e.character or "")
        place = w.characters[w.player].location if e.location == "@player" else e.location
        if e.kind == "move" and c and place:
            self.go(c.id, place)
            c.stay_until = w.time + STAY
        elif e.kind in ("event", "talk"):
            where = place or (c.location if c else None)
            targets = [e.target] if e.target else []
            if where and e.kind == "talk" and c and e.target:
                for x in (c, w.characters[e.target]):
                    x.location, x.asleep = where, False
            if where:
                self.emit(c.id if c else None, where, visible=e.text, speech=e.speech, targets=targets)
        elif e.kind == "goal" and c:
            c.goals.append(e.text)
        elif e.kind == "belief" and c:
            c.beliefs.append(e.text)
        elif e.kind == "trust" and c and e.target:
            w.rel(c.id, e.target).trust += e.amount
        elif e.kind == "fact":
            w.add_fact(w.name(c.id) if c else e.target or "", e.relation, e.text, "事件")
        elif e.kind == "core" and c:
            w.change_core_fact(c.id, e.relation or None, e.text, w.next_id("e"))

    def _gossip(self) -> None:
        """不在玩家身邊的 NPC 相遇時，可能把見聞說出去。訊息只能靠真實發生的對話傳播。"""
        w = self.world
        here = w.characters[w.player].location
        for a in w.characters.values():
            if a.is_player or not a.gossip or a.asleep or a.location in (None, here) or a.id in self.busy:
                continue
            for b in w.present(a.location, a.id):
                if b.asleep or b.id in self.busy or roll(w) >= a.gossip * 0.3:
                    continue
                known = {m.text for m in w.memories if m.character == b.id}
                pool = [m for m in w.memories if m.character == a.id and not m.private
                        and m.importance >= 3 and b.name not in m.text and "『" not in m.text
                        and w.name(w.player) in m.text and w.turn - m.turn <= 30]
                pool = [m for m in pool if not any(retell(m.text) in k for k in known)]
                if pool:
                    best = max(pool, key=lambda m: (m.importance, m.turn))
                    self.emit(a.id, a.location, speech=f"我跟你說，{retell(best.text)}", targets=[b.id])
                    self.busy.update((a.id, b.id))
                    break

    # ================= 旁白與核對 =================
    def _narrate(self) -> None:
        w, r = self.world, self.report
        seen = [o for o in r.observations if o.character == w.player]
        lines, speeches = [], []
        for o in seen:
            def mark(m: re.Match) -> str:
                speeches.append((m.group(1), o.text))
                return "{{S%d}}" % len(speeches)
            lines.append(re.sub(r"「([^」]*)」", mark, o.text))
        feedback = ""
        for _ in range(2):
            try:
                raw = self.llm.ask("narrator", context.NARRATOR_SYSTEM,
                                   context.build_narrator(w, lines, r.results, feedback), Scene).text
            except LLMError as e:
                r.rejected.append(f"旁白改用基本文字：{e}")
                break
            if "「" in raw:
                r.rejected.append("旁白自行寫了台詞，已退回")
                feedback = "不要使用「」，台詞只能用標記"
                continue
            text = raw
            for i, (speech, whole) in enumerate(speeches, 1):
                tag = "{{S%d}}" % i
                text = text.replace(tag, f"「{speech}」", 1).replace(tag, "") if tag in text else f"{text}\n\n{whole}。"
            text = re.sub(r"\{\{S\d+\}\}", "", text).strip()
            try:
                audit = self.llm.ask("audit", context.AUDIT_SYSTEM, context.build_audit(w, raw), Audit)
            except LLMError as e:
                r.rejected.append(f"這回合沒有完成事實核對：{e}")
                audit = Audit()
            bad = [p for p in audit.contradictions if p.quote and p.quote in raw]
            if bad:
                r.rejected.extend(f"旁白與事實矛盾：{p.quote}（{p.reason}）" for p in bad)
                feedback = "\n".join(p.quote for p in bad)  # 只給原句，不給理由，避免洩漏秘密
                continue
            for m in audit.mentions[:2]:
                self._admit(m)
            for f in audit.facts[:3]:
                error = w.add_fact(f.subject, f.relation, f.object, "場景")
                if error and error != "重複的事實":
                    r.rejected.append(f"{f.subject}｜{f.relation}｜{f.object}：{error}")
            r.text = text
            return
        r.text = "\n".join([f"{o.text}。" for o in seen] + [f"（{x}）" for x in r.results]) or "時間靜靜過去。"


def retell(text: str) -> str:
    """把「你」經歷的事改成「我」來轉述，引號內的原話不動。"""
    parts = re.split(r"(「[^」]*」)", text)
    return "".join(p if p.startswith("「") else p.replace("你", "我") for p in parts) \
        .replace("「", "『").replace("」", "』")


def diff(a: World, b: World) -> list[str]:
    out = []
    place = lambda w, x: w.locations[x].name if x in w.locations else "場外"
    for cid, c in b.characters.items():
        old = a.characters.get(cid)
        if not old:
            out.append(f"新角色：{c.name}")
            continue
        if old.location != c.location:
            out.append(f"{c.name}：{place(b, old.location)} → {place(b, c.location)}")
        if old.money != c.money:
            out.append(f"{c.name}現金：{old.money} → {c.money}")
        x = a.relationships.get(cid, {}).get(b.player)
        y = b.relationships.get(cid, {}).get(b.player)
        if y and ((x.trust, x.fear) if x else (0, 0)) != (y.trust, y.fear):
            out.append(f"{c.name}對玩家：信任 {x.trust if x else 0} → {y.trust}，畏懼 {x.fear if x else 0} → {y.fear}")
        out += [f"{c.name}的新看法：{t}" for t in c.beliefs if t not in old.beliefs]
    for iid, i in b.items.items():
        old = a.items.get(iid)
        if not old:
            out.append(f"新物品：{i.name}")
        elif (old.holder, old.hidden) != (i.holder, i.hidden):
            out.append(f"{i.name}：{'被發現' if i.holder is None else '現在由' + b.name(i.holder) + '持有'}")
    out += [f"新地點：{l.name}" for k, l in b.locations.items() if k not in a.locations]
    known = {f.id for f in a.facts}
    out += [f"新事實：{f.text()}" for f in b.facts if f.id not in known]
    out += [f"事件觸發：{p.id}（{p.status}）" for p, q in zip(b.processes, a.processes) if p.status != q.status]
    return out
