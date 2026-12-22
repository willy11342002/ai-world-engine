"""世界狀態與 LLM 輸出的資料模型。

三種資訊不可混用：
- Fact：世界真正的狀態
- belief：某個角色以為的事，可以是錯的
- Claim：某個角色說出口的話，可能是謊話
"""
from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, Field

Volume = Literal["whisper", "normal", "loud"]


# ---------- 世界狀態 ----------
class Fact(BaseModel):
    id: str
    subject: str
    relation: str
    object: str
    locked: bool = False
    source: str = "setup"
    turn: int = 0

    def text(self) -> str:
        return f"{self.subject}｜{self.relation}｜{self.object}"


class Voice(BaseModel):
    style: str = "語氣平常，句子不長"
    habits: list[str] = []
    never_says: list[str] = []
    avoids: list[str] = []
    when_pressed: str = ""
    when_lying: str = ""
    when_relaxed: str = ""
    samples: list[str] = []


class ScheduleSlot(BaseModel):
    start: str  # "08:00"，允許跨午夜
    end: str
    location: str | None  # None 代表離開舞台
    activity: str = ""
    asleep: bool = False


class Character(BaseModel):
    id: str
    name: str
    is_player: bool = False
    minor: bool = False  # 遊玩中長出來的小角色
    location: str | None = None
    public: str = ""  # 別人看得出來的樣子
    self_knowledge: list[str] = []  # 只有自己知道的事
    core_facts: list[str] = []  # 每回合必帶，不能被摘要掉
    goals: list[str] = []
    voice: Voice = Field(default_factory=Voice)
    authority: list[str] = []  # 能決定的主題
    money: int = 0
    attention: float = 0.3  # 察覺別人偷偷動作的機率
    gossip: float = 0.0  # 閒聊時把見聞說出去的機率
    schedule: list[ScheduleSlot] = []
    activity: str = ""
    asleep: bool = False
    stay_until: int = 0  # 正在和玩家互動或來訪，這之前不照作息離開
    beliefs: list[str] = []


class Relationship(BaseModel):
    trust: int = 0  # -100 ~ 100
    fear: int = 0
    debt: str = ""
    reason: str = ""


class Location(BaseModel):
    id: str
    name: str
    description: str = ""
    adjacent: list[str] = []
    visible_from: list[str] = []  # 從這些地點看得到這裡
    audible_to: dict[str, Literal["muffled", "clear"]] = {}  # 這裡的聲音會傳到哪
    residents: list[str] = []  # 非空代表私人空間
    door: str | None = None  # 私人空間的門外是哪裡
    keys: list[str] = []  # 能開門的物品


class Item(BaseModel):
    id: str
    name: str
    holder: str | None = None
    location: str | None = None
    hidden: bool = False
    hidden_hint: str = ""
    difficulty: float = 0.2
    portable: bool = True
    description: str = ""
    content: str = ""  # 閱讀或檢查後才知道的內容


class Event(BaseModel):
    id: str
    turn: int
    time: int
    actor: str | None = None
    location: str
    visible: str = ""
    speech: str = ""
    targets: list[str] = []
    volume: Volume = "normal"
    concealed: str = ""  # 刻意隱藏，只會寫進當事人自己的感知
    noise: str = ""
    knock: bool = False
    routine: bool = False  # NPC 的日常走動，只有玩家會留下記憶


class Observation(BaseModel):
    event_id: str
    turn: int
    character: str
    channel: Literal["self", "direct", "partial", "heard_clear", "heard_muffled", "distant"]
    text: str


class Memory(BaseModel):
    character: str
    turn: int
    text: str
    importance: int = 3
    event_id: str | None = None
    private: bool = False  # 不會拿去閒聊


class Claim(BaseModel):
    speaker: str
    text: str
    event_id: str
    turn: int


class Condition(BaseModel):
    kind: Literal["fact", "no_fact", "at"]
    subject: str = ""
    relation: str = ""
    object: str = ""


class Effect(BaseModel):
    kind: Literal["event", "move", "goal", "fact", "belief", "talk", "trust", "core"]
    character: str | None = None
    target: str | None = None
    location: str | None = None
    text: str = ""
    speech: str = ""
    relation: str = ""
    amount: int = 0


class Process(BaseModel):
    id: str
    day: int
    at: str = "09:00"
    conditions: list[Condition] = []
    effects: list[Effect] = []
    status: Literal["pending", "done", "cancelled"] = "pending"


class World(BaseModel):
    title: str = ""
    opening: str = ""
    seed: int = 1
    turn: int = 0
    time: int = 9 * 60  # 從第 1 天 00:00 起算的分鐘數
    player: str = "player"
    facts: list[Fact] = []
    characters: dict[str, Character] = {}
    relationships: dict[str, dict[str, Relationship]] = {}
    locations: dict[str, Location] = {}
    items: dict[str, Item] = {}
    observations: dict[str, list[Observation]] = {}
    memories: list[Memory] = []
    claims: list[Claim] = []
    processes: list[Process] = []
    permissions: list[str] = []  # "訪客:地點"
    interests: list[str] = []
    stall: int = 0
    counter: int = 0
    rolls: int = 0

    # ---- 查詢 ----
    def next_id(self, prefix: str) -> str:
        self.counter += 1
        return f"{prefix}{self.counter}"

    def name(self, cid: str | None) -> str:
        return self.characters[cid].name if cid in self.characters else "有人"

    def clock(self) -> str:
        return f"第 {self.time // 1440 + 1} 天 {self.time // 60 % 24:02d}:{self.time % 60:02d}"

    def rel(self, a: str, b: str) -> Relationship:
        return self.relationships.setdefault(a, {}).setdefault(b, Relationship())

    def present(self, location: str | None, exclude: str | None = None) -> list[Character]:
        if location is None:
            return []
        return [c for c in self.characters.values() if c.location == location and c.id != exclude]

    def find(self, table: str, key: str | None):
        """用 id 或名稱找角色、地點、物品。找不到就回傳 None，不會憑空產生。"""
        if not key:
            return None
        rows = getattr(self, table)
        if key in rows:
            return rows[key]
        key = key.strip()
        exact = [r for r in rows.values() if r.name == key]
        if exact:
            return exact[0]
        near = [r for r in rows.values() if len(key) >= 2 and (key in r.name or r.name in key)]
        return near[0] if len(near) == 1 else None

    # ---- 唯一的事實寫入口 ----
    def add_fact(self, subject: str, relation: str, obj: str, source: str) -> str | None:
        """回傳 None 代表成功，否則是拒絕原因。鎖定的事實永遠不能被覆蓋。"""
        same = [f for f in self.facts if f.subject == subject and f.relation == relation]
        if any(f.object == obj for f in same):
            return "重複的事實"
        if any(f.locked for f in same):
            return f"與鎖定事實衝突：{subject}｜{relation}"
        self.facts.append(Fact(id=self.next_id("f"), subject=subject, relation=relation,
                               object=obj, source=source, turn=self.turn))
        return None

    def change_core_fact(self, cid: str, old: str | None, new: str, event_id: str) -> None:
        """核心事實只能因為一個真實發生的事件而改變。"""
        if not event_id:
            raise ValueError("核心事實的變更必須對應到世界事件")
        c = self.characters[cid]
        if old in c.core_facts:
            c.core_facts.remove(old)
        c.core_facts.append(new)


# ---------- LLM 輸出 ----------
class Op(BaseModel):
    """會改變世界的動作。能不能成，由程式判定。"""
    kind: Literal["move", "take", "give", "pay", "search", "examine", "attempt",
                  "wait", "invite", "decide"]
    target: str | None = None  # 地點、人或物品
    item: str | None = None
    amount: int = 0
    text: str = ""
    topic: str = ""  # decide 用
    use_key: bool = False
    concealed: bool = False
    difficulty: float = 0.4
    result_fact: list[str] | None = None  # attempt 成功後成立的 [主詞, 關係, 受詞]


class Act(BaseModel):
    speech: str = ""
    speech_target: str | None = None
    speech_before_move: bool = False
    volume: Volume = "normal"
    visible_action: str = ""
    concealed_action: str = ""
    inner: str = ""
    needs_items: list[str] = []
    ops: list[Op] = []


class Intent(Act):
    minutes: int = 5
    noise: str = ""
    asks_hint: bool = False
    seeking: bool = False  # 玩家正積極想達成某件事
    interest: str = ""


class Mention(BaseModel):
    name: str
    kind: Literal["person", "place", "item"]
    description: str = ""
    higher_authority: bool = False


class NpcAct(Act):
    trust_delta: int = 0
    fear_delta: int = 0
    beliefs: list[str] = []
    memory: str = ""
    importance: int = 3
    defer_to: str | None = None  # 說「我不能決定」時，必須指向的人
    mentions: list[Mention] = []


class Scene(BaseModel):
    text: str


class Problem(BaseModel):
    quote: str
    reason: str


class NewFact(BaseModel):
    subject: str
    relation: str
    object: str


class Audit(BaseModel):
    contradictions: list[Problem] = []
    mentions: list[Mention] = []
    facts: list[NewFact] = []


class Hints(BaseModel):
    options: list[str]


# ---------- 每回合紀錄 ----------
class LlmCall(BaseModel):
    role: str
    model: str = ""
    tokens_in: int = 0
    tokens_out: int = 0
    seconds: float = 0
    failed: bool = False


class TurnReport(BaseModel):
    turn: int
    player_input: str
    text: str = ""
    advanced: bool = True
    events: list[Event] = []
    observations: list[Observation] = []
    npc_inputs: dict[str, str] = {}
    results: list[str] = []
    changes: list[str] = []
    rejected: list[str] = []
    progress: list[str] = []
    calls: list[LlmCall] = []
