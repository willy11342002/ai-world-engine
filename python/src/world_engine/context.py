"""所有 LLM 輸入都在這裡組裝。

資訊隔離的關鍵：build_npc 只能讀取該角色自己的資料。
它刻意不接收玩家的原始輸入、Intent 或 Event，因此沒有東西可以洩漏。
"""
from __future__ import annotations

from .memory import recall, short_term
from .models import World

OPS_HELP = """ops 可用的動作（能不能成功由程式判定，不要自行宣告結果）：
- move：target=地點名稱。前往私人空間預設是去敲門；明說要用鑰匙開門才設 use_key=true
- take：item；give：item、target；pay：amount、target
- search：在目前地點翻找，text=找什麼；examine：item，閱讀或仔細檢查
- attempt：其他有難度的行動，text=做什麼，difficulty 0~1；成功會留下長久改變時，填 result_fact=[主詞, 關係, 受詞]
- wait：amount=分鐘；invite：target=人，讓對方進入你的住處
- decide：對你有權決定的事做出正式決定，topic=主題，text=內容"""

PARSE_SYSTEM = f"""你是文字冒險遊戲的意圖解析器。把玩家輸入拆成 JSON，不要寫劇情，不要補玩家沒說的事。
最重要的規則是分清楚四種內容：
- speech：說出口的話
- visible_action：旁人看得見的動作，以「他人視角可見」描述，不含動機與目的
- concealed_action：玩家明說或暗示要偷偷做、不讓人發現的動作
- inner：內心想法、動機、情緒、旁白說明
speech_target 填說話對象的名字，隔著門說話時填門內的人。
有疑慮時，一律放進 inner 或 concealed_action，絕對不要放進 visible_action。
visible_action 省略主詞，例如「笑著搖搖頭」。
needs_items 列出這個行動需要用到的所有物品，包含玩家自稱持有的。
玩家宣稱的事不會成真，例如「我掏出槍」要把「槍」列入 needs_items。
minutes 是合理耗時。玩家積極想達成某件事時 seeking=true，閒聊或休息是 false。
玩家表示不知道要做什麼時 asks_hint=true。interest 簡短寫出玩家目前在意的事。
偷偷進行的 op 要設 concealed=true。
{OPS_HELP}"""

NPC_SYSTEM = f"""你扮演一個角色，只輸出 JSON。
- 你只知道下面列出的事。沒列出的就是不知道，不要猜中，也不要暗示你知道。
- 用這個角色的說話規則講話。範例台詞用來抓語氣，不要照抄。
- 你有自己的目標。可以拒絕、說謊、離開、轉移話題，也可以被說服。
- 不要一直故作神秘。對方問到你知道的事，要嘛回答，要嘛拒絕並讓人看出原因，要嘛說謊。
- 如果這件事你無權決定，defer_to 必須填一個你認識、真正能決定的人。不可以說「上面還有人」卻不說是誰。
- speech 是說出口的話；visible_action 省略主詞；想瞞著別人做的事放 concealed_action；想法放 inner。
- 提到清單以外的新人物、地點、物品時，列進 mentions。
- trust_delta、fear_delta 是你對對方看法的變化，-10 到 10，大多數時候是 0 到 3。
- memory 用你的主觀角度記下這件事，importance 1 到 10。beliefs 只寫新產生的看法。
- 沒必要說話時 speech 留空。
{OPS_HELP}"""

NARRATOR_SYSTEM = """你是文字冒險遊戲的旁白，用繁體中文、第二人稱「你」寫場景，只輸出 JSON。
- 只能寫下面列出的內容。玩家沒看到、沒聽到的，完全不提，也不要暗示有隱情。
- 台詞用 {{S1}} 這種標記表示，把標記原樣放在適當位置，每個標記用一次。
- 不要自己寫任何台詞，不要使用「」，不要描述任何人的想法或動機。
- 不要替玩家做決定或增加玩家沒做的動作。
- 不要新增重要的人、線索或轉折。可以寫光線、氣味、聲音等小細節。
- 80 到 200 字，具體平實，不要用選項或問句結尾。"""

AUDIT_SYSTEM = """你是世界狀態的核對員，只輸出 JSON。比對場景文字與世界事實：
- contradictions：與事實矛盾的句子，quote 必須逐字引用
- mentions：清單上沒有、之後可能再出現的新人物、地點、物品。一般家具和氣氛描寫不算
角色對外的說法或表面印象，與秘密事實不同時不算矛盾。
- facts：場景中新成立、之後必須保持一致的事實。角色說的話不算事實
higher_authority 只有在該人物被描述成能凌駕現有決策者時才是 true。沒有就回傳空陣列。"""

HINT_SYSTEM = """玩家不知道要做什麼。根據玩家目前知道的事，給 3 個方向，只輸出 JSON。
三個方向性質要不同，其中一個可以和主要壓力無關。每個 25 字以內，只寫可以做什麼，不要透露玩家不知道的事。"""


def _list(rows, empty: str = "（無）") -> str:
    rows = [r for r in rows if r]
    return "\n".join(f"- {r}" for r in rows) if rows else empty


def _inventory(world: World, cid: str) -> str:
    items = [i.name for i in world.items.values() if i.holder == cid]
    return f"{'、'.join(items) or '沒有特別的東西'}；現金 {world.characters[cid].money} 元"


def _here(world: World, cid: str) -> str:
    loc = world.locations.get(world.characters[cid].location or "")
    if not loc:
        return "（不在場）"
    people = [f"{c.name}（{c.activity or '在場'}）" for c in world.present(loc.id, cid)]
    items = [i.name for i in world.items.values() if i.location == loc.id and not i.hidden]
    return (f"{loc.name}。{loc.description}\n在場的人：{'、'.join(people) or '沒有別人'}"
            f"\n看得到的物品：{'、'.join(items) or '沒有特別的'}")


def build_parse(world: World, text: str) -> str:
    p = world.characters[world.player]
    recent = [o.text for o in short_term(world, p.id)[-5:]]
    return (f"目前位置：\n{_here(world, p.id)}\n\n玩家身上：{_inventory(world, p.id)}\n"
            f"玩家有權決定：{'、'.join(p.authority) or '無'}\n"
            f"地點：{'、'.join(l.name for l in world.locations.values())}\n"
            f"玩家知道的人：{'、'.join(world.name(c) for c in world.relationships.get(p.id, {}))}\n"
            f"最近發生：\n{_list(recent)}\n\n玩家輸入：\n{text}")


def build_npc(world: World, cid: str, now_ids: set[str], directive: str = "") -> str:
    """now_ids 是這回合的事件編號，只用來把「自己的」感知分成剛剛與先前。"""
    c = world.characters[cid]
    v = c.voice
    obs = short_term(world, cid)
    now = [o.text for o in obs if o.event_id in now_ids]
    before = [f"（第 {o.turn} 回合）{o.text}" for o in obs if o.event_id not in now_ids]
    past = [f"（第 {m.turn} 回合）{m.text}" for m in recall(world, cid, " ".join(now))]
    rels = []
    for other, r in world.relationships.get(cid, {}).items():
        if other in world.characters:
            o = world.characters[other]
            extra = "；".join(x for x in (o.public, r.debt, r.reason) if x)
            rels.append(f"{o.name}：信任 {r.trust}、畏懼 {r.fear}。{extra}")
    return f"""# 你是{c.name}
{c.public}

## 絕對不會忘記的事
{_list(c.core_facts)}

## 只有你自己知道的事
{_list(c.self_knowledge)}

## 你的目標
{_list(c.goals)}

## 你能決定的事
{_list(c.authority, '（沒有特別的權限）')}

## 說話規則
語氣：{v.style}
習慣：{'；'.join(v.habits) or '無'}
絕不會說：{'；'.join(v.never_says) or '無'}
會迴避：{'；'.join(v.avoids) or '無'}
被逼急時：{v.when_pressed or '無'}
說謊時：{v.when_lying or '無'}
放鬆時：{v.when_relaxed or '無'}
範例台詞：
{_list(v.samples)}

## 你認識的人
{_list(rels)}

## 你目前的看法（可能是錯的）
{_list(c.beliefs[-12:])}

## 想起的往事
{_list(past)}

## 最近的經過
{_list(before)}

## 現在
{world.clock()}，你在{_here(world, cid)}
你身上：{_inventory(world, cid)}
你知道的地點：{'、'.join(l.name for l in world.locations.values())}

## 剛剛發生
{_list(now)}
{chr(10) + '## 這一刻' + chr(10) + directive if directive else ''}
請決定你的反應。"""


def build_narrator(world: World, seen: list[str], results: list[str], feedback: str = "") -> str:
    return (f"時間：{world.clock()}\n地點：{_here(world, world.player)}\n\n"
            f"玩家這回合經歷的事（依序）：\n{_list(seen)}\n\n行動結果：\n{_list(results)}"
            + (f"\n\n上一版有問題，重寫時不要出現這些內容：\n{feedback}" if feedback else ""))


def build_audit(world: World, text: str) -> str:
    names = [c.name for c in world.characters.values()] + [l.name for l in world.locations.values()] \
        + [i.name for i in world.items.values()]
    return (f"已存在的人物、地點、物品：{'、'.join(names)}\n\n世界事實：\n"
            f"{_list(f.text() for f in world.facts[:40] + world.facts[40:][-60:])}\n\n場景文字：\n{text}")


def build_hint(world: World) -> str:
    p = world.characters[world.player]
    obs = [o.text for o in short_term(world, p.id)]
    return (f"處境：\n{_list(p.core_facts)}\n\n現在：{world.clock()}，{_here(world, p.id)}\n"
            f"身上：{_inventory(world, p.id)}\n地點：{'、'.join(l.name for l in world.locations.values())}\n"
            f"最近在意：{'、'.join(world.interests[-3:]) or '還不明顯'}\n最近經過：\n{_list(obs)}")
