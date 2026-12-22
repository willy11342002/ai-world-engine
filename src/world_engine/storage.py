"""SQLite 存檔。事件只增不改，每回合另存一份世界快照，可回到任一回合。"""
from __future__ import annotations

import sqlite3
import time
from pathlib import Path

from .models import Event, TurnReport, World

SCHEMA = """
CREATE TABLE IF NOT EXISTS snapshots(turn INTEGER PRIMARY KEY, world TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS reports(turn INTEGER PRIMARY KEY, report TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS events(id TEXT PRIMARY KEY, turn INTEGER NOT NULL, time INTEGER NOT NULL,
  actor TEXT, location TEXT NOT NULL, body TEXT NOT NULL);
CREATE TRIGGER IF NOT EXISTS events_no_update BEFORE UPDATE ON events
  BEGIN SELECT RAISE(ABORT, '事件紀錄不可修改'); END;
"""


class Store:
    def __init__(self, path: str | Path):
        self.path = Path(path)
        self.db = sqlite3.connect(self.path)
        self.db.executescript(SCHEMA)

    def save(self, world: World, report: TurnReport | None = None) -> None:
        with self.db:
            self.db.execute("INSERT OR REPLACE INTO snapshots VALUES(?,?)", (world.turn, world.model_dump_json()))
            if report:
                self.db.execute("INSERT OR REPLACE INTO reports VALUES(?,?)", (report.turn, report.model_dump_json()))
                self.db.executemany("INSERT INTO events VALUES(?,?,?,?,?,?)", [
                    (e.id, e.turn, e.time, e.actor, e.location, e.model_dump_json()) for e in report.events])

    def load(self, turn: int | None = None) -> World | None:
        row = self.db.execute("SELECT world FROM snapshots WHERE turn=?" if turn is not None else
                              "SELECT world FROM snapshots ORDER BY turn DESC LIMIT 1",
                              (turn,) if turn is not None else ()).fetchone()
        return World.model_validate_json(row[0]) if row else None

    def report(self, turn: int) -> TurnReport | None:
        row = self.db.execute("SELECT report FROM reports WHERE turn=?", (turn,)).fetchone()
        return TurnReport.model_validate_json(row[0]) if row else None

    def events(self) -> list[Event]:
        return [Event.model_validate_json(r[0]) for r in
                self.db.execute("SELECT body FROM events ORDER BY turn, rowid")]

    def rewind(self, turn: int) -> World:
        """回到某一回合。原本的進度會先另存成備份檔，不會消失。"""
        world = self.load(turn)
        if world is None:
            raise ValueError(f"沒有第 {turn} 回合的紀錄")
        backup = self.path.with_name(f"{self.path.stem}.backup-{time.strftime('%Y%m%d-%H%M%S')}{self.path.suffix}")
        self.db.rollback()  # 未結束的交易會讓備份一直等待
        copy = sqlite3.connect(backup)
        self.db.backup(copy)
        copy.close()
        with self.db:
            for table in ("snapshots", "reports", "events"):
                self.db.execute(f"DELETE FROM {table} WHERE turn>?", (turn,))
        return world

    def close(self) -> None:
        self.db.close()
