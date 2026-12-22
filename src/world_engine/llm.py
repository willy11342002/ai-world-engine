"""LLM 抽象介面。任何相容 OpenAI chat completions 的服務都能用，包含本機的 Ollama。"""
from __future__ import annotations

import json
import os
import re
import time
from typing import Callable, Protocol, TypeVar

import httpx
from pydantic import BaseModel, ValidationError

from .models import LlmCall

T = TypeVar("T", bound=BaseModel)


class LLMError(Exception):
    pass


class LLM(Protocol):
    calls: list[LlmCall]

    def ask(self, role: str, system: str, user: str, schema: type[T]) -> T: ...


def extract_json(text: str) -> str:
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.S)
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end < start:
        raise ValueError("回覆中沒有 JSON")
    return text[start:end + 1]


class ChatLLM:
    """role 為 parse / npc / narrator / audit / hint，可用環境變數各自指定模型。"""

    def __init__(self, base_url: str, api_key: str, model: str,
                 models: dict[str, str] | None = None, client: httpx.Client | None = None):
        self.url = base_url.rstrip("/") + "/chat/completions"
        self.model, self.models = model, models or {}
        self.client = client or httpx.Client(timeout=90)
        self.headers = {"Authorization": f"Bearer {api_key}"} if api_key else {}
        self.calls: list[LlmCall] = []

    @classmethod
    def from_env(cls) -> "ChatLLM":
        env = os.environ
        if not env.get("WORLD_LLM_BASE_URL") or not env.get("WORLD_LLM_MODEL"):
            raise LLMError("請設定 WORLD_LLM_BASE_URL 與 WORLD_LLM_MODEL，或改用 --offline")
        prefix = "WORLD_LLM_MODEL_"
        models = {k[len(prefix):].lower(): v for k, v in env.items() if k.startswith(prefix) and v}
        return cls(env["WORLD_LLM_BASE_URL"], env.get("WORLD_LLM_API_KEY", ""),
                   env["WORLD_LLM_MODEL"], models)

    def ask(self, role: str, system: str, user: str, schema: type[T]) -> T:
        rule = ("\n\n只輸出一個符合這份 JSON Schema 的 JSON 物件，不要加說明：\n"
                + json.dumps(schema.model_json_schema(), ensure_ascii=False))
        messages = [{"role": "system", "content": system + rule}, {"role": "user", "content": user}]
        model, error = self.models.get(role, self.model), "未知錯誤"
        for _ in range(3):  # 第一次加上最多 2 次重試
            began = time.monotonic()
            call = LlmCall(role=role, model=model, failed=True)
            self.calls.append(call)
            try:
                r = self.client.post(self.url, headers=self.headers,
                                     json={"model": model, "messages": messages})
                r.raise_for_status()
                data = r.json()
                usage = data.get("usage") or {}
                call.tokens_in = usage.get("prompt_tokens") or 0
                call.tokens_out = usage.get("completion_tokens") or 0
                content = data["choices"][0]["message"]["content"] or ""
            except httpx.HTTPStatusError as e:
                error = f"HTTP {e.response.status_code}：{e.response.text[:200]}"
                if e.response.status_code in (400, 401, 403, 404):
                    break  # 設定錯誤，重試沒有用
                continue
            except (httpx.HTTPError, KeyError, IndexError, TypeError, ValueError) as e:
                error = f"連線或回應格式錯誤：{type(e).__name__}"
                continue
            finally:
                call.seconds = round(time.monotonic() - began, 2)
            try:
                out = schema.model_validate_json(extract_json(content))
                call.failed = False
                return out
            except (ValidationError, ValueError) as e:
                error = f"輸出格式錯誤：{str(e)[:300]}"
                messages = messages[:2] + [{"role": "assistant", "content": content or "（空白）"},
                                           {"role": "user", "content": error + "\n請修正，只輸出 JSON。"}]
        raise LLMError(f"{role} 呼叫失敗。{error}")


class FakeLLM:
    """測試用。handlers[role](user_prompt) 回傳 dict 或 BaseModel；沒設定的 role 回傳空結果。"""

    def __init__(self, **handlers: Callable[[str], object]):
        self.handlers, self.calls = handlers, []
        self.prompts: list[tuple[str, str]] = []

    def ask(self, role: str, system: str, user: str, schema: type[T]) -> T:
        self.calls.append(LlmCall(role=role, model="fake"))
        self.prompts.append((role, user))
        if role not in self.handlers:
            if role in ("narrator", "hint"):
                raise LLMError("fake：未提供")
            return schema()
        out = self.handlers[role](user)
        if isinstance(out, Exception):
            raise out
        return schema.model_validate(out.model_dump() if isinstance(out, BaseModel) else out)


class OfflineLLM(FakeLLM):
    """沒有 API key 時的極簡規則模式，只用來確認流程，不代表真正的遊玩品質。"""

    def __init__(self):
        super().__init__(parse=self._parse, npc=self._npc)
        self.n = 0

    @staticmethod
    def _parse(user: str) -> dict:
        t = user.split("玩家輸入：\n", 1)[1].strip()
        said = re.search(r"[「\"](.+?)[」\"]", t)
        out: dict = {"ops": [], "speech": said.group(1) if said else ""}
        body = re.sub(r"[「\"].+?[」\"]", "", t).strip("，。 ")
        rules = {r"(?:去|到|回|上|找)(.+)": "move", r"拿(.+)": "take", r"(?:看|讀|檢查)(.+)": "examine",
                 r"(?:翻|搜|找東西)(.*)": "search", r"等(\d+)": "wait"}
        for pattern, kind in rules.items():
            m = re.fullmatch(pattern, body)
            if m:
                x = m.group(1).strip()
                key = {"move": "target", "take": "item", "examine": "item", "search": "text"}.get(kind)
                out["ops"] = [{"kind": kind, **({key: x} if key else {"amount": int(x)})}]
                return out
        if body:
            out["inner"] = body  # 看不懂就當成內心想法，寧可不洩漏
        return out

    def _npc(self, user: str) -> dict:
        self.n += 1
        block = user.split("範例台詞：\n", 1)[1].split("\n\n", 1)[0]
        lines = [x[2:] for x in block.splitlines() if x.startswith("- ")]
        return {"speech": lines[self.n % len(lines)] if lines else "……"}
