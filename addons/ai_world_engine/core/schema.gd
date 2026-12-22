class_name AweSchema
extends RefCounted
## 把模型輸出整理成固定格式。型別不對就用安全的預設值，不讓壞資料進入世界。

const OP_KINDS := ["move", "take", "give", "pay", "search", "examine", "attempt", "wait", "invite", "decide"]


static func text(v, limit := 600) -> String:
	return str(v).strip_edges().left(limit) if v is String or v is int or v is float else ""


static func whole(v, lo: int, hi: int, fallback := 0) -> int:
	return clampi(int(v), lo, hi) if v is int or v is float or (v is String and v.is_valid_int()) else fallback


static func number(v, fallback: float) -> float:
	return clampf(float(v), 0.0, 1.0) if v is int or v is float else fallback


static func list(v, limit := 5) -> Array:
	return v.slice(0, limit) if v is Array else []


static func texts(v, limit := 5) -> Array:
	return list(v, limit).map(func(x): return text(x, 200)).filter(func(x): return x != "")


static func act(d: Dictionary) -> Dictionary:
	var volume := text(d.get("volume"))
	return {
		"speech": text(d.get("speech")), "speech_target": text(d.get("speech_target"), 30),
		"speech_before_move": d.get("speech_before_move") == true,
		"volume": volume if volume in ["whisper", "loud"] else "normal",
		"visible_action": text(d.get("visible_action")), "concealed_action": text(d.get("concealed_action")),
		"inner": text(d.get("inner")), "needs_items": texts(d.get("needs_items")),
		"ops": list(d.get("ops")).filter(func(o): return o is Dictionary and o.get("kind") in OP_KINDS).map(op),
	}


static func op(o: Dictionary) -> Dictionary:
	return {
		"kind": o.kind, "target": text(o.get("target"), 40), "item": text(o.get("item"), 40),
		"amount": whole(o.get("amount"), 0, 100000000), "text": text(o.get("text"), 200),
		"topic": text(o.get("topic"), 40), "use_key": o.get("use_key") == true,
		"concealed": o.get("concealed") == true, "difficulty": number(o.get("difficulty"), 0.4),
		"result_fact": texts(o.get("result_fact"), 3),
	}


static func intent(d: Dictionary) -> Dictionary:
	var out := act(d)
	out.merge({"minutes": whole(d.get("minutes"), 1, 240, 5), "noise": text(d.get("noise"), 60),
		"asks_hint": d.get("asks_hint") == true, "seeking": d.get("seeking") == true,
		"interest": text(d.get("interest"), 60)})
	return out


static func npc_act(d: Dictionary) -> Dictionary:
	var out := act(d)
	out.merge({"trust_delta": whole(d.get("trust_delta"), -10, 10), "fear_delta": whole(d.get("fear_delta"), -10, 10),
		"beliefs": texts(d.get("beliefs")), "memory": text(d.get("memory"), 200),
		"importance": whole(d.get("importance"), 1, 10, 3), "defer_to": text(d.get("defer_to"), 30),
		"mentions": mentions(d.get("mentions"))})
	return out


## 本地小模型只負責對話，其他欄位一律不採用。
static func chat_act(d: Dictionary) -> Dictionary:
	return npc_act({"speech": d.get("speech"), "trust_delta": whole(d.get("trust_delta"), -5, 5)})


static func mentions(v) -> Array:
	return list(v, 2).filter(func(m): return m is Dictionary and m.get("kind") in ["person", "place", "item"]).map(
		func(m): return {"name": text(m.get("name"), 20), "kind": m.kind,
			"description": text(m.get("description"), 120), "higher_authority": m.get("higher_authority") == true})


static func audit(d: Dictionary) -> Dictionary:
	return {
		"contradictions": list(d.get("contradictions")).filter(func(x): return x is Dictionary).map(
			func(x): return {"quote": text(x.get("quote")), "reason": text(x.get("reason"))}),
		"mentions": mentions(d.get("mentions")),
		"facts": list(d.get("facts"), 3).filter(func(x): return x is Dictionary).map(
			func(x): return [text(x.get("subject"), 40), text(x.get("relation"), 40), text(x.get("object"), 120)]).filter(
			func(x): return not "" in x),
	}
