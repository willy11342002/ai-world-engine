"""從遊戲資料夾載入 YAML，並檢查所有引用都存在。"""
from __future__ import annotations

from pathlib import Path

import yaml

from .models import World


def load_world(folder: str | Path, player_name: str = "", seed: int | None = None) -> World:
    data: dict = {}
    for path in sorted(Path(folder).glob("*.yaml")):
        part = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        if dup := data.keys() & part.keys():
            raise ValueError(f"{path.name} 重複定義：{'、'.join(dup)}")
        data.update(part)
    if not data:
        raise ValueError(f"{folder} 裡沒有 YAML 檔")
    for table in ("characters", "locations", "items"):
        for key, row in data.get(table, {}).items():
            row["id"] = key
    for n, fact in enumerate(data.get("facts", [])):
        fact.setdefault("id", f"s{n}")
    if player_name:
        data["characters"][data.get("player", "player")]["name"] = player_name
    if seed is not None:
        data["seed"] = seed
    world = World.model_validate(data)
    check(world)
    return world


def check(w: World) -> None:
    errors = []

    def need(table: str, key: str | None, where: str) -> None:
        if key and key != "@player" and key not in getattr(w, table):
            errors.append(f"{where} 引用不存在的 {table}：{key}")

    need("characters", w.player, "player")
    for c in w.characters.values():
        need("locations", c.location, c.name)
        for s in c.schedule:
            need("locations", s.location, f"{c.name}的作息")
    for l in w.locations.values():
        for x in [*l.adjacent, *l.visible_from, *l.audible_to, l.door]:
            need("locations", x, l.name)
        for x in l.residents:
            need("characters", x, l.name)
        for x in l.keys:
            need("items", x, l.name)
    for i in w.items.values():
        need("characters", i.holder, i.name)
        need("locations", i.location, i.name)
    for a, others in w.relationships.items():
        for x in [a, *others]:
            need("characters", x, "relationships")
    for p in w.processes:
        for e in p.effects:
            need("characters", e.character, p.id)
            need("characters", e.target, p.id)
            need("locations", e.location, p.id)
    if errors:
        raise ValueError("遊戲資料有誤：\n" + "\n".join(errors))
