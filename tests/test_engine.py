"""引擎驗收測試。全部使用假的 LLM。"""
import ast
from pathlib import Path

import httpx
import pytest

import world_engine
from world_engine import Engine, World
from world_engine.context import build_npc
from world_engine.llm import ChatLLM, FakeLLM, LLMError
from world_engine.models import Effect, Intent, Memory, Process, ScheduleSlot
from world_engine.storage import Store

SECRET = "機密代號七七"


def make_world() -> World:
    def person(cid, name, loc, **kw):
        return {"id": cid, "name": name, "location": loc, "attention": 0, **kw}
    return World.model_validate({
        "player": "me", "seed": 7,
        "locations": {
            "hall": {"id": "hall", "name": "大廳", "adjacent": ["room", "yard", "den"], "audible_to": {"den": "muffled"}},
            "room": {"id": "room", "name": "書房", "adjacent": ["hall"]},
            "yard": {"id": "yard", "name": "庭院", "adjacent": ["hall"]},
            "den": {"id": "den", "name": "乙的房間", "adjacent": ["hall"], "residents": ["b"], "door": "hall"},
        },
        "characters": {
            "me": person("me", "玩家", "hall", is_player=True, money=100),
            "a": person("a", "甲", "hall", core_facts=["玩家是屋主"], authority=["借書"]),
            "b": person("b", "乙", "den", core_facts=["玩家是屋主"]),
        },
        "items": {"book": {"id": "book", "name": "舊書", "location": "hall", "content": "頁尾有簽名"}},
        "facts": [{"id": "s0", "subject": "屋主", "relation": "是", "object": "玩家", "locked": True}],
    })


def run(world, intent, npc=None, **more):
    llm = FakeLLM(parse=lambda _: intent, npc=npc or (lambda _: {}), **more)
    engine = Engine(world, llm)
    return engine, engine.play(f"原始輸入 {SECRET}")


def npc_prompts(engine):
    live = [p for role, p in engine.llm.prompts if role == "npc"]
    return live + [build_npc(engine.world, c, set()) for c in ("a", "b")]


# ---------- 資訊隔離 ----------
def test_unwitnessed_action_reaches_no_npc():
    w = make_world()
    w.characters["me"].location = "room"
    engine, _ = run(w, {"visible_action": f"把{SECRET}寫在紙上", "concealed_action": f"藏起{SECRET}"})
    assert all(SECRET not in p for p in npc_prompts(engine))


def test_inner_concealed_and_raw_input_never_reach_present_npc():
    w = make_world()
    w.characters["a"].attention = 1.0  # 一定會察覺異狀
    engine, r = run(w, {"speech": "今天天氣不錯", "speech_target": "甲",
                        "inner": f"我在想{SECRET}", "concealed_action": f"把{SECRET}塞進口袋"})
    prompts = npc_prompts(engine)
    assert "a" in r.npc_inputs and "今天天氣不錯" in r.npc_inputs["a"]
    assert "遮掩什麼" in r.npc_inputs["a"]  # 知道有異狀，但不知道是什麼
    assert all(SECRET not in p for p in prompts)


def test_muffled_sound_hides_content_and_identity():
    engine, _ = run(make_world(), {"speech": f"告訴你{SECRET}", "speech_target": "甲"})
    b = build_npc(engine.world, "b", set())
    assert "隔壁有說話聲" in b and SECRET not in b
    assert SECRET in build_npc(engine.world, "a", set())


def test_whisper_only_reaches_target():
    w = make_world()
    w.characters["b"].location = "hall"
    engine, _ = run(w, {"speech": SECRET, "speech_target": "甲", "volume": "whisper"})
    assert SECRET in build_npc(engine.world, "a", set())
    assert SECRET not in build_npc(engine.world, "b", set())


def test_parse_failure_leaks_nothing_and_does_not_advance():
    llm = FakeLLM(parse=lambda _: LLMError("壞掉"))
    engine = Engine(make_world(), llm)
    r = engine.play(SECRET)
    assert not r.advanced and engine.world.turn == 0
    assert all(SECRET not in p for p in npc_prompts(engine))


def test_npc_private_thoughts_do_not_reach_others_or_narrator():
    w = make_world()
    w.characters["b"].location = "hall"
    npc = lambda p: {"speech": "嗯", "inner": SECRET, "memory": SECRET, "concealed_action": SECRET} if "你是甲" in p else {}
    engine, _ = run(w, {"speech": "嗨", "speech_target": "甲"}, npc, narrator=lambda p: {"text": "場景{{S1}}{{S2}}"})
    assert SECRET not in build_npc(engine.world, "b", set())
    assert all(SECRET not in p for role, p in engine.llm.prompts if role == "narrator")


def test_gossip_spreads_by_real_conversation_only():
    w = make_world()
    w.characters["me"].location = "yard"
    w.characters["a"].location = w.characters["b"].location = "room"
    w.characters["a"].gossip = 1.0
    w.memories = [Memory(character="a", turn=0, text="玩家對你說：「門沒鎖」", importance=8),
                  Memory(character="a", turn=0, text=f"玩家{SECRET}", importance=9, private=True)]
    engine, r = run(w, {"minutes": 240})
    b = build_npc(engine.world, "b", set())
    assert "門沒鎖" in b and SECRET not in b
    assert any(e.actor == "a" and "門沒鎖" in e.speech for e in r.events)


# ---------- 記憶 ----------
def test_core_fact_survives_100_turns():
    engine = Engine(make_world(), FakeLLM(parse=lambda _: {"speech": "聊天", "speech_target": "甲"}))
    for _ in range(100):
        engine.play("聊天")
    for c in ("a", "b"):
        assert "玩家是屋主" in build_npc(engine.world, c, set())
    assert len(build_npc(engine.world, "a", set())) < 6000  # 輸入不會無限變長


def test_daily_routine_does_not_flood_memory():
    w = make_world()
    w.characters["b"].schedule = [ScheduleSlot(start="09:30", end="10:00", location="yard"),
                                  ScheduleSlot(start="10:00", end="09:30", location="hall")]
    engine, _ = run(w, {"visible_action": "揮手"})
    engine.llm.handlers["parse"] = lambda _: {"ops": [{"kind": "wait", "amount": 1440}]}
    for _ in range(10):
        engine.play("等")
    assert not any("乙" in m.text for m in engine.world.memories if m.character == "a")
    assert "揮手" in build_npc(engine.world, "a", set())


def test_old_relevant_memory_is_recalled():
    engine = Engine(make_world(), FakeLLM(parse=lambda _: {"speech": "鋼琴的鑰匙給你保管", "speech_target": "甲"}))
    engine.play("x")
    engine.llm.handlers["parse"] = lambda _: {"speech": "今天吃什麼", "speech_target": "甲"}
    for _ in range(60):
        engine.play("x")
    engine.llm.handlers["parse"] = lambda _: {"speech": "鋼琴的鑰匙呢", "speech_target": "甲"}
    assert "鋼琴的鑰匙給你保管" in engine.play("x").npc_inputs["a"]


# ---------- 事實 ----------
def test_npc_lie_is_only_a_claim():
    engine, _ = run(make_world(), {"speech": "?", "speech_target": "甲"}, lambda _: {"speech": "屋主其實是我"})
    assert [f.object for f in engine.world.facts] == ["玩家"]
    assert engine.world.claims[-1].speaker == "a"


def test_locked_fact_cannot_change():
    engine, r = run(make_world(), {"ops": [{"kind": "attempt", "text": "改名", "difficulty": 0,
                                            "result_fact": ["屋主", "是", "甲"]}]},
                    narrator=lambda _: {"text": "一片安靜"},
                    audit=lambda _: {"facts": [{"subject": "屋主", "relation": "是", "object": "乙"}]})
    assert [f.object for f in engine.world.facts if f.subject == "屋主"] == ["玩家"]
    assert any("鎖定事實" in x for x in r.rejected)


@pytest.mark.parametrize("answer", [
    {"speech": "這要問上面的人"},
    {"speech": "我不能決定", "defer_to": "神秘董事長"},
    {"speech": "董事長說了算", "mentions": [{"name": "董事長", "kind": "person", "higher_authority": True}]},
])
def test_cannot_push_to_a_new_higher_authority(answer):
    engine, r = run(make_world(), {"speech": "誰能決定", "speech_target": "甲"}, lambda _: answer)
    assert len(engine.world.characters) == 3
    assert sum("被退回" in x for x in r.rejected) == 2  # 退回一次重寫，再犯就不採用
    assert not any(e.actor == "a" and e.speech for e in r.events)


def test_can_defer_to_existing_decision_maker():
    w = make_world()
    w.characters["b"].location = "hall"
    engine, r = run(w, {"speech": "誰能決定", "speech_target": "乙"},
                    lambda p: {"speech": "上面的人是甲", "defer_to": "甲"} if "你是乙" in p else {})
    assert not any("被退回" in x for x in r.rejected)
    assert any(e.actor == "b" and e.speech for e in r.events)


def test_mentioned_person_can_really_be_found():
    engine, _ = run(make_world(), {"speech": "?", "speech_target": "甲"},
                    lambda _: {"speech": "阿明知道", "mentions": [{"name": "阿明", "kind": "person", "description": "水電工"}]})
    ming = engine.world.find("characters", "阿明")
    assert ming and ming.schedule[0].location in engine.world.locations


# ---------- 行動判定 ----------
def test_claimed_item_does_not_exist():
    engine, r = run(make_world(), {"visible_action": "掏出槍指著甲", "needs_items": ["槍"]})
    assert "槍" not in build_npc(engine.world, "a", set())
    assert r.results and not engine.world.find("items", "槍")


def test_cannot_pay_more_than_you_have():
    engine, _ = run(make_world(), {"ops": [{"kind": "pay", "target": "甲", "amount": 9999}], "visible_action": "遞出一疊鈔票"})
    assert engine.world.characters["me"].money == 100
    assert "鈔票" not in build_npc(engine.world, "a", set())


def test_decide_requires_authority():
    ask = {"speech": "借我", "speech_target": "甲"}
    engine, _ = run(make_world(), ask, lambda _: {"ops": [{"kind": "decide", "topic": "借書", "text": "可以借三天"}]})
    assert any(f.object == "可以借三天" for f in engine.world.facts)
    engine, r = run(make_world(), ask, lambda _: {"ops": [{"kind": "decide", "topic": "賣房子", "text": "賣了"}]})
    assert not any(f.object == "賣了" for f in engine.world.facts) and r.rejected


def test_private_room_requires_invitation():
    engine, r = run(make_world(), {"ops": [{"kind": "move", "target": "乙的房間"}]},
                    lambda _: {"speech": "請進", "ops": [{"kind": "invite", "target": "玩家"}]})
    assert "請進" in r.text  # 隔著門也聽得到回應
    assert engine.world.characters["me"].location == "hall" and "b" in r.npc_inputs
    engine.play("進去")
    assert engine.world.characters["me"].location == "den"


def test_visitor_knocks_waits_and_can_be_let_in():
    w = make_world()
    w.locations["room"].residents, w.locations["room"].door = ["me"], "hall"
    w.characters["me"].location, w.characters["a"].location = "room", "yard"
    w.characters["a"].schedule = [ScheduleSlot(start="00:00", end="23:59", location="yard")]
    w.processes = [Process(id="來訪", day=1, at="10:00", effects=[
        Effect(kind="move", character="a", location="@player"),
        Effect(kind="event", character="a", target="me", speech="有人在嗎")])]
    engine, r = run(w, {"ops": [{"kind": "wait", "amount": 600}]})
    assert "有人在嗎" in r.text and engine.world.time < 11 * 60  # 有人來訪會打斷等待
    engine.llm.handlers["parse"] = lambda _: {"ops": [{"kind": "invite", "target": "甲"}]}
    engine.play("開門")
    assert engine.world.characters["a"].location == "room"


def test_npc_failure_does_not_stop_the_game():
    engine, r = run(make_world(), {"speech": "嗨", "speech_target": "甲"}, lambda _: LLMError("逾時"))
    assert r.advanced and "嗨" in r.text


# ---------- 旁白、卡關、時間 ----------
def test_npc_speech_is_verbatim_and_narrator_cannot_invent_lines():
    say = lambda _: {"speech": "我只說這一句"}
    engine, r = run(make_world(), {"speech": "嗨", "speech_target": "甲"}, say, narrator=lambda _: {"text": "他抬起頭。"})
    assert "我只說這一句" in r.text
    engine, r = run(make_world(), {"speech": "嗨", "speech_target": "甲"}, say, narrator=lambda _: {"text": "他說：「假台詞」"})
    assert "假台詞" not in r.text and "我只說這一句" in r.text


def test_contradicting_narration_is_dropped():
    bad = "牆上寫著甲是屋主"
    _, r = run(make_world(), {"visible_action": "看牆"}, narrator=lambda _: {"text": bad},
               audit=lambda _: {"contradictions": [{"quote": bad, "reason": SECRET}]})
    assert bad not in r.text and r.text


def test_stall_makes_someone_act():
    w = make_world()
    w.characters["me"].location = "yard"
    engine = Engine(w, FakeLLM(parse=lambda _: {"visible_action": "四處找線索", "seeking": True},
                               npc=lambda _: {"speech": "我來告訴你"}))
    reports = [engine.play("找") for _ in range(3)]
    assert not reports[1].npc_inputs
    assert "主動推動局勢" in "".join(reports[2].npc_inputs.values())


def test_rest_is_not_a_stall():
    engine = Engine(make_world(), FakeLLM(parse=lambda _: {"visible_action": "發呆", "seeking": False}))
    for _ in range(6):
        r = engine.play("發呆")
    assert engine.world.stall == 0 and "推動局勢" not in "".join(r.npc_inputs.values())


# ---------- 存檔 ----------
def test_save_load_rewind(tmp_path):
    store = Store(tmp_path / "s.db")
    engine = Engine(make_world(), FakeLLM(parse=lambda _: {"visible_action": "揮手"}), store)
    store.save(engine.world)
    for _ in range(5):
        engine.play("揮手")
    assert store.load() == engine.world and store.events()
    with pytest.raises(Exception, match="不可修改"):
        store.db.execute("UPDATE events SET body='x'")
    engine.world = store.rewind(2)
    assert engine.world.turn == 2 and list(tmp_path.glob("*backup*"))
    assert engine.play("揮手").turn == 3


def test_crash_rolls_back():
    engine = Engine(make_world(), FakeLLM(parse=lambda _: RuntimeError("當機")))
    with pytest.raises(RuntimeError):
        engine.play("x")
    assert engine.world.turn == 0


# ---------- LLM 連線與架構 ----------
def test_chat_llm_retries_bad_json_and_counts_tokens():
    replies = iter(["不是 JSON", '```json\n{"speech": "好"}\n```'])
    def handler(request):
        return httpx.Response(200, json={"choices": [{"message": {"content": next(replies)}}],
                                         "usage": {"prompt_tokens": 10, "completion_tokens": 5}})
    llm = ChatLLM("http://x/v1", "k", "m", {"parse": "small"}, httpx.Client(transport=httpx.MockTransport(handler)))
    assert llm.ask("parse", "s", "u", Intent).speech == "好"
    assert len(llm.calls) == 2 and llm.calls[0].failed and llm.calls[1].model == "small"


def test_chat_llm_stops_on_auth_error():
    llm = ChatLLM("http://x", "k", "m", client=httpx.Client(transport=httpx.MockTransport(lambda _: httpx.Response(401))))
    with pytest.raises(LLMError, match="401"):
        llm.ask("npc", "s", "u", Intent)
    assert len(llm.calls) == 1


def test_engine_has_no_game_dependency():
    allowed = {"pydantic", "httpx", "yaml"}
    import sys
    for path in Path(world_engine.__file__).parent.glob("*.py"):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
                [node.module] if isinstance(node, ast.ImportFrom) and node.level == 0 else []
            for n in names:
                assert n.split(".")[0] in allowed | set(sys.stdlib_module_names)
        assert not any(x in path.read_text(encoding="utf-8") for x in ("公寓", "陳秀枝", "鼎新"))
