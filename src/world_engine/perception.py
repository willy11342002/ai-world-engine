"""感知計算：由程式決定誰看到、聽到什麼。這裡不呼叫 LLM。"""
from __future__ import annotations

import random

from .models import Character, Event, Observation, World


def roll(world: World) -> float:
    """可重現的隨機值。同一份存檔重玩，結果一樣。"""
    world.rolls += 1
    return random.Random(f"{world.seed}:{world.turn}:{world.rolls}").random()


def sound_level(world: World, source: str, listener: str, volume: str) -> str | None:
    if volume == "whisper":
        return None
    loc = world.locations[source]
    level = loc.audible_to.get(listener)
    if not level and (world.locations[listener].door == source or loc.door == listener):
        level = "muffled"  # 門內和門外一定聽得到彼此
    if volume == "loud":
        if level:
            return "clear"
        return "muffled" if listener in loc.adjacent else None
    return level


def _direct(world: World, e: Event, c: Character) -> tuple[str, str]:
    who = world.name(e.actor) if e.actor else ""
    parts, channel = [], "direct"
    if e.visible:
        parts.append(f"{who}{e.visible}")
    if e.speech:
        if e.volume == "whisper" and c.id not in e.targets:
            to = "、".join(world.name(t) for t in e.targets) or "旁人"
            parts.append(f"{who}低聲對{to}說了幾句話，你聽不清楚")
            channel = "partial"
        else:
            to = "你" if c.id in e.targets else "、".join(world.name(t) for t in e.targets)
            parts.append(f"{who}{'對' + to if to else ''}說：「{e.speech}」")
    if e.noise and not e.visible:
        parts.append(f"你聽到{e.noise}")
    if e.concealed and roll(world) < c.attention:
        # 只洩漏「有異狀」，絕不洩漏隱藏內容本身
        parts.append(f"{who}的動作有點不自然，好像在遮掩什麼，但你沒看清楚")
        channel = "partial"
    return "。".join(parts), channel


def perceive(world: World, e: Event) -> list[Observation]:
    out: list[Observation] = []

    def add(c: Character, channel: str, text: str) -> None:
        if text:
            out.append(Observation(event_id=e.id, turn=e.turn, character=c.id,
                                   channel=channel, text=text))

    for c in world.characters.values():
        if c.location is None:
            continue
        if c.id == e.actor:
            mine = [x for x in (e.visible, f"說：「{e.speech}」" if e.speech else "",
                                f"（暗中）{e.concealed}" if e.concealed else "") if x]
            add(c, "self", "你" + "；".join(mine) if mine else "")
            continue
        if c.asleep and e.volume != "loud" and not e.knock:
            continue
        if c.location == e.location:
            text, channel = _direct(world, e, c)
            add(c, channel, text)
            continue
        # 有人敲你家的門，可以從門孔看到是誰
        if e.knock and c.id in e.targets:
            add(c, "direct", f"有人敲你的門。你從門孔看到是{world.name(e.actor)}")
            continue
        parts, channel = [], "heard_muffled"
        level = sound_level(world, e.location, c.location, e.volume)
        if e.speech and level:
            if level == "clear" or c.id in e.targets:
                to_you = "對你" if c.id in e.targets else ""
                parts.append(f"你隔著牆聽到像是{world.name(e.actor)}的聲音{to_you}說：「{e.speech}」")
                channel = "heard_clear"
            else:
                parts.append("你隱約聽到隔壁有說話聲，聽不清楚內容，也不確定是誰")
        if e.noise and level:
            parts.append(f"你隱約聽到{e.noise}，不知道是誰弄的")
        if e.visible and c.location in world.locations[e.location].visible_from:
            parts.append(f"你遠遠看到{world.name(e.actor) if e.actor else ''}{e.visible}")
            channel = "distant" if channel == "heard_muffled" else channel
        add(c, channel, "。".join(parts))
    return out
