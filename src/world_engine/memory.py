"""分層記憶：核心事實（永遠帶著）、長期（依相關性取出）、短期（最近感知的原文）。"""
from __future__ import annotations

from .models import Memory, Observation, World

SHORT_TERM = 12
KEEP_OBSERVATIONS = 40


def grams(text: str) -> set[str]:
    """中文不分詞，用雙字組合比對就夠用，不必依賴向量資料庫。"""
    t = "".join(ch for ch in text if ch.isalnum())
    return {t[i:i + 2] for i in range(len(t) - 1)}


def recall(world: World, cid: str, query: str, limit: int = 8) -> list[Memory]:
    q = grams(query)
    recent = {o.event_id for o in world.observations.get(cid, [])[-SHORT_TERM:]}

    def score(m: Memory) -> float:
        g = grams(m.text)
        overlap = len(q & g) / (len(g) ** 0.5 or 1)
        age = world.turn - m.turn
        return overlap * 3 + m.importance * 0.4 + 1 / (1 + age / 20)

    # 已經在短期記憶裡的事件，不重複取出
    mine = [m for m in world.memories if m.character == cid and m.event_id not in recent]
    best = sorted(mine, key=score, reverse=True)[:limit]
    return sorted(best, key=lambda m: m.turn)


def short_term(world: World, cid: str) -> list[Observation]:
    return world.observations.get(cid, [])[-SHORT_TERM:]


def record(world: World, obs: list[Observation], minor: bool = False) -> None:
    """minor 是單純的來去走動，重要性較低，也不會被拿去閒聊。"""
    for o in obs:
        rows = world.observations.setdefault(o.character, [])
        rows.append(o)
        del rows[:-KEEP_OBSERVATIONS]
        world.memories.append(Memory(
            character=o.character, turn=o.turn, text=o.text, event_id=o.event_id,
            importance=3 if not minor and o.channel in ("direct", "self", "heard_clear") else 1,
            private=o.channel == "self"))
