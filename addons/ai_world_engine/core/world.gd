class_name AweWorld
extends RefCounted
## 世界是一份資料。這裡放狀態、感知計算和記憶，不碰畫面，也不呼叫模型。
##
## 三種資訊不可混用：
## - facts：世界真正的狀態，locked 的永遠不能改
## - beliefs：某個角色以為的事，可以是錯的
## - claims：某個角色說出口的話，可能是謊話

const SHORT_TERM := 12
const KEEP_OBSERVATIONS := 40

const DEFAULTS := {
	"character": {
		"name": "", "is_player": false, "minor": false, "location": "", "public": "",
		"self_knowledge": [], "core_facts": [], "goals": [], "voice": {}, "authority": [],
		"money": 0, "attention": 0.3, "gossip": 0.0, "schedule": [], "activity": "",
		"asleep": false, "stay_until": 0, "beliefs": [],
	},
	"location": {
		"name": "", "description": "", "adjacent": [], "visible_from": [], "audible_to": {},
		"residents": [], "door": "", "keys": [],
	},
	"item": {
		"name": "", "holder": "", "location": "", "hidden": false, "hidden_hint": "",
		"difficulty": 0.2, "portable": true, "description": "", "content": "",
	},
}

var s: Dictionary = {}


static func create(data: Dictionary) -> AweWorld:
	var w := AweWorld.new()
	w.s = {
		"title": "", "seed": 1, "turn": 0, "time": 540, "player": "player",
		"facts": [], "characters": {}, "relationships": {}, "locations": {}, "items": {},
		"observations": {}, "memories": [], "claims": [], "processes": [], "permissions": [],
		"interests": [], "stall": 0, "counter": 0, "rolls": 0,
		"flags": {}, "story": {"node": "", "index": 0, "seen": {}, "ended": false},
	}
	w.s.merge(data.duplicate(true), true)
	for pair in [["characters", "character"], ["locations", "location"], ["items", "item"]]:
		var rows: Dictionary = w.s[pair[0]]
		for id in rows:
			rows[id].merge(DEFAULTS[pair[1]].duplicate(true))
			rows[id]["id"] = id
			if rows[id].get("location") == null:
				rows[id]["location"] = ""
	for f in w.s.facts:
		f.merge({"locked": false, "source": "setup", "turn": 0})
	for p in w.s.processes:
		p.merge({"at": "09:00", "conditions": [], "effects": [], "status": "pending"})
	return w


# ---------- 查詢 ----------
func player() -> Dictionary:
	return s.characters[s.player]


func next_id(prefix: String) -> String:
	s.counter += 1
	return prefix + str(s.counter)


func name_of(id: String) -> String:
	return s.characters[id].name if s.characters.has(id) else "有人"


func day() -> int:
	return int(s.time) / 1440 + 1


func hhmm() -> String:
	return "%02d:%02d" % [int(s.time) / 60 % 24, int(s.time) % 60]


func clock() -> String:
	return "第 %d 天 %s" % [day(), hhmm()]


func rel(a: String, b: String) -> Dictionary:
	if not s.relationships.has(a):
		s.relationships[a] = {}
	if not s.relationships[a].has(b):
		s.relationships[a][b] = {}
	var r: Dictionary = s.relationships[a][b]
	r.merge({"trust": 0, "fear": 0, "debt": "", "reason": ""})
	return r


func present(location: String, exclude := "") -> Array:
	var out := []
	if location != "":
		for c in s.characters.values():
			if c.location == location and c.id != exclude:
				out.append(c)
	return out


## 用 id 或名稱尋找。找不到就回傳空字典，不會憑空產生。
func find(table: String, key: String) -> Dictionary:
	key = key.strip_edges()
	if key == "":
		return {}
	var rows: Dictionary = s[table]
	if rows.has(key):
		return rows[key]
	var near := []
	for r in rows.values():
		if r.name == key:
			return r
		if key.length() >= 2 and (key in r.name or r.name in key):
			near.append(r)
	return near[0] if near.size() == 1 else {}


func item_usable(cid: String, key: String) -> bool:
	if key in ["錢", "現金", "鈔票"]:
		return s.characters[cid].money > 0
	var i := find("items", key)
	return not i.is_empty() and (i.holder == cid or (
		i.holder == "" and i.location == s.characters[cid].location and not i.hidden))


# ---------- 事實 ----------
## 唯一的事實寫入口。回傳空字串代表成功，否則是拒絕原因。
func add_fact(subject: String, relation: String, object: String, source: String) -> String:
	for f in s.facts:
		if f.subject == subject and f.relation == relation:
			if f.object == object:
				return "重複的事實"
			if f.locked:
				return "與鎖定事實衝突：%s｜%s" % [subject, relation]
	s.facts.append({"id": next_id("f"), "subject": subject, "relation": relation, "object": object,
		"locked": false, "source": source, "turn": s.turn})
	return ""


func has_fact(subject: String, relation: String, object := "") -> bool:
	for f in s.facts:
		if f.subject == subject and f.relation == relation and (object == "" or f.object == object):
			return true
	return false


# ---------- 隨機 ----------
## 可重現的隨機值。同一份存檔重玩，結果一樣。
func roll() -> float:
	s.rolls += 1
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%s:%s:%s" % [s.seed, s.turn, s.rolls])
	rng.randf()
	return rng.randf()


# ---------- 感知 ----------
func sound_level(source: String, listener: String, volume: String) -> String:
	if volume == "whisper" or not s.locations.has(source) or not s.locations.has(listener):
		return ""
	var loc: Dictionary = s.locations[source]
	var level: String = loc.audible_to.get(listener, "")
	if level == "" and (s.locations[listener].door == source or loc.door == listener):
		level = "muffled"  # 門內和門外一定聽得到彼此
	if volume == "loud":
		return "clear" if level != "" else ("muffled" if listener in loc.adjacent else "")
	return level


func can_hear(cid: String, other: String, volume: String) -> bool:
	var a: String = s.characters[cid].location
	var b: String = s.characters[other].location
	return a != "" and b != "" and (a == b or sound_level(a, b, volume) != "")


## 由程式決定誰看到、聽到什麼。隱藏內容絕不會寫進別人的感知。
func perceive(e: Dictionary) -> Array:
	var out := []
	var who := name_of(e.actor) if e.actor != "" else ""
	for c in s.characters.values():
		if c.location == "":
			continue
		var parts: Array[String] = []
		var channel := "direct"
		if c.id == e.actor:
			channel = "self"
			if e.visible != "":
				parts.append(e.visible)
			if e.speech != "":
				parts.append("說：「%s」" % e.speech)
			if e.concealed != "":
				parts.append("（暗中）" + e.concealed)
			if parts:
				_observe(out, e, c.id, channel, "你" + "；".join(parts))
			continue
		if c.asleep and e.volume != "loud" and not e.knock:
			continue
		if c.location == e.location:
			if e.visible != "":
				parts.append(who + e.visible)
			if e.speech != "":
				if e.volume == "whisper" and not c.id in e.targets:
					parts.append("%s低聲說了幾句話，你聽不清楚" % who)
					channel = "partial"
				else:
					var to := ""
					if c.id in e.targets:
						to = "對你"
					elif e.targets:
						to = "對" + "、".join(e.targets.map(name_of))
					parts.append("%s%s說：「%s」" % [who, to, e.speech])
			if e.noise != "" and e.visible == "":
				parts.append("你聽到" + e.noise)
			if e.concealed != "" and roll() < c.attention:
				# 只洩漏「有異狀」，不洩漏內容
				parts.append("%s的動作有點不自然，好像在遮掩什麼，但你沒看清楚" % who)
				channel = "partial"
		elif e.knock and c.id in e.targets:
			parts.append("有人敲你的門。你從門孔看到是" + who)
		else:
			channel = "heard_muffled"
			var level := sound_level(e.location, c.location, e.volume)
			if e.speech != "" and level != "":
				if level == "clear" or c.id in e.targets:
					parts.append("你隔著牆聽到像是%s的聲音%s說：「%s」" % [who, "對你" if c.id in e.targets else "", e.speech])
					channel = "heard_clear"
				else:
					parts.append("你隱約聽到隔壁有說話聲，聽不清楚內容，也不確定是誰")
			if e.noise != "" and level != "":
				parts.append("你隱約聽到%s，不知道是誰弄的" % e.noise)
			if e.visible != "" and c.location in s.locations[e.location].visible_from:
				parts.append("你遠遠看到" + who + e.visible)
				if channel == "heard_muffled":
					channel = "distant"
		if parts:
			_observe(out, e, c.id, channel, "。".join(parts))
	return out


func _observe(out: Array, e: Dictionary, cid: String, channel: String, text: String) -> void:
	out.append({"event_id": e.id, "turn": s.turn, "character": cid, "channel": channel, "text": text})


# ---------- 記憶 ----------
## minor 是單純的來去走動，重要性較低，也不會被拿去閒聊。
func record(obs: Array, minor := false) -> void:
	for o in obs:
		if not s.observations.has(o.character):
			s.observations[o.character] = []
		var rows: Array = s.observations[o.character]
		rows.append(o)
		while rows.size() > KEEP_OBSERVATIONS:
			rows.pop_front()
		remember(o.character, o.text, 3 if not minor and o.channel in ["direct", "self", "heard_clear"] else 1,
			o.channel == "self", o.event_id)


func remember(cid: String, text: String, importance := 3, private := true, event_id := "") -> void:
	s.memories.append({"character": cid, "turn": s.turn, "text": text, "importance": importance,
		"private": private, "event_id": event_id})


func short_term(cid: String) -> Array:
	return s.observations.get(cid, []).slice(-SHORT_TERM)


## 中文不分詞，用雙字組合比對就夠用。
static func grams(text: String) -> Dictionary:
	var t := ""
	for ch in text:
		if not ch in " ，。、；：「」『』（）！？…\n":
			t += ch
	var out := {}
	for i in t.length() - 1:
		out[t.substr(i, 2)] = true
	return out


func recall(cid: String, query: String, limit := 8) -> Array:
	var q := grams(query)
	var recent := {}
	for o in short_term(cid):
		recent[o.event_id] = true
	var scored := []
	for m in s.memories:
		if m.character != cid or (m.event_id != "" and recent.has(m.event_id)):
			continue
		var g := grams(m.text)
		var hit := 0
		for k in g:
			if q.has(k):
				hit += 1
		scored.append([hit / maxf(1.0, sqrt(g.size())) * 3.0 + m.importance * 0.4 + 1.0 / (1.0 + (s.turn - m.turn) / 20.0), m])
	scored.sort_custom(func(a, b): return a[0] > b[0])
	var best := scored.slice(0, limit).map(func(x): return x[1])
	best.sort_custom(func(a, b): return a.turn < b.turn)
	return best
