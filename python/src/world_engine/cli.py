"""文字介面。世界引擎不綁定任何遊戲：world-engine <遊戲資料夾>"""
from __future__ import annotations

import argparse
from pathlib import Path

from .engine import Engine
from .llm import ChatLLM, LLMError, OfflineLLM
from .loader import load_world
from .models import TurnReport, World
from .storage import Store

HELP = """直接打字就是行動，可以混合說話、動作、偷偷做的事和想法。
/hint      給我幾個方向
/debug     開關除錯面板（會爆雷）
/input 名字  這回合某個 NPC 實際收到的完整輸入（會爆雷）
/goto N    回到第 N 回合（目前進度會先備份）
/quit      離開，進度每回合自動存檔"""


def panel(w: World, r: TurnReport) -> str:
    names = {e.id: e for e in r.events}
    out = [f"──── 除錯｜第 {r.turn} 回合 ────", "【狀態變化】"]
    out += [f"  {x}" for x in r.changes] or ["  （無）"]
    out.append("【事件與感知】")
    for eid, e in names.items():
        if e.routine and not any(o.event_id == eid for o in r.observations):
            continue  # 玩家沒看到的日常走動，看「狀態變化」就夠了
        body = "／".join(x for x in (e.visible, f"說「{e.speech}」" if e.speech else "",
                                    f"暗中：{e.concealed}" if e.concealed else "", e.noise) if x)
        out.append(f"  {w.name(e.actor) if e.actor else '環境'}＠{w.locations[e.location].name}：{body}")
        who = [f"{w.name(o.character)}({o.channel})" for o in r.observations
               if o.event_id == eid and o.character != e.actor]
        out.append(f"    感知到的人：{'、'.join(who) or '沒有人'}")
    if r.rejected:
        out += ["【被擋下的內容】"] + [f"  {x}" for x in r.rejected]
    out.append(f"【推進】{'、'.join(r.progress) or '無'}（連續卡關 {w.stall}）")
    out.append(f"【呼叫】{len(r.calls)} 次，輸入 {sum(c.tokens_in for c in r.calls)}、"
               f"輸出 {sum(c.tokens_out for c in r.calls)} tokens，"
               f"{sum(c.seconds for c in r.calls):.1f} 秒；NPC：{'、'.join(w.name(c) for c in r.npc_inputs) or '無'}")
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="world-engine", description="AI 世界引擎")
    ap.add_argument("game", help="遊戲內容資料夾（YAML）")
    ap.add_argument("--save", default="save.db", help="存檔路徑")
    ap.add_argument("--name", default="", help="玩家名字，只在新遊戲有效")
    ap.add_argument("--seed", type=int)
    ap.add_argument("--debug", action="store_true")
    ap.add_argument("--offline", action="store_true", help="不呼叫 LLM，只確認流程")
    a = ap.parse_args(argv)
    try:
        llm = OfflineLLM() if a.offline else ChatLLM.from_env()
    except LLMError as e:
        print(e)
        return 2
    Path(a.save).parent.mkdir(parents=True, exist_ok=True)
    store = Store(a.save)
    world, debug = store.load(), a.debug
    if world is None:
        world = load_world(a.game, a.name, a.seed)
        store.save(world)
        print(f"《{world.title}》\n\n{world.opening}\n\n輸入 /help 看指令。")
    else:
        last = store.report(world.turn)
        print(f"《{world.title}》繼續第 {world.turn} 回合\n\n{last.text if last else world.opening}")
    engine = Engine(world, llm, store)
    while True:
        try:
            text = input(f"\n[{engine.world.clock()}] > ").strip()
        except (EOFError, KeyboardInterrupt):
            break
        if not text:
            continue
        if text == "/quit":
            break
        if text == "/help":
            print(HELP)
        elif text == "/hint":
            print(engine.hint())
        elif text == "/debug":
            debug = not debug
            print("除錯面板已" + ("開啟" if debug else "關閉"))
        elif text.startswith("/input"):
            c = engine.world.find("characters", text[6:].strip())
            print(engine.report.npc_inputs.get(c.id if c else "", "這個人這回合沒有收到輸入"))
        elif text.startswith("/goto"):
            try:
                engine.world = store.rewind(int(text[5:]))
                print(f"已回到第 {engine.world.turn} 回合")
            except ValueError as e:
                print(e)
        elif text.startswith("/"):
            print("沒有這個指令，輸入 /help 查看")
        else:
            r = engine.play(text)
            print("\n" + r.text)
            if debug:
                print("\n" + panel(engine.world, r))
    store.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
