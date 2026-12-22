class_name AweRules
extends RefCounted
## 行動判定、移動、時間、NPC 作息。會改變世界的只有這裡的程式。

const SLICE := 30
const STAY := 60  ## 互動或來訪後，至少停留的分鐘數

var world: AweWorld
var busy := {}  ## 正在互動、不受作息移動的角色
var report := {}
var _ownership := RegEx.create_from_string("持有|擁有|獲得|身上|身分|身份|金額|現金|存款")


func _init(w: AweWorld) -> void:
	world = w
	begin("")


func begin(input: String) -> void:
	report = {"turn": world.s.turn, "input": input, "events": [], "observations": [], "npc_inputs": {},
		"results": [], "rejected": [], "progress": []}


func emit(actor: String, location: String, kw := {}, own := true, walk := false) -> Dictionary:
	var e := {"id": world.next_id("e"), "actor": actor, "location": location, "visible": "", "speech": "",
		"targets": [], "volume": "normal", "concealed": "", "noise": "", "knock": false}
	e.merge(kw, true)
	for k in ["visible", "concealed", "noise"]:
		e[k] = str(e[k]).strip_edges().trim_suffix("。")
	e.speech = str(e.speech).strip_edges().replace("「", "『").replace("」", "』")
	var obs := world.perceive(e)
	if not own:  # NPC 照作息走動：其他 NPC 不記錄，免得擠掉重要的記憶
		obs = obs.filter(func(o): return o.character == world.s.player)
	world.record(obs, walk)
	report.events.append(e)
	report.observations.append_array(obs)
	if e.speech != "" and actor != "":
		world.s.claims.append({"speaker": actor, "text": e.speech, "event_id": e.id, "turn": world.s.turn})
	return e


## 只有當事人知道的內容，例如讀到的文字。
func note(cid: String, event_id: String, text: String, importance := 6) -> void:
	var o := {"event_id": event_id, "turn": world.s.turn, "character": cid, "channel": "self", "text": text}
	world.record([o])
	world.s.memories[-1].importance = importance
	report.observations.append(o)


func _tell(cid: String, text: String) -> void:
	if cid == world.s.player:
		report.results.append(text)


func _progress(cid: String, text: String) -> void:
	if cid == world.s.player:
		report.progress.append(text)


# ================= 行動（玩家與 NPC 共用） =================
## 回傳額外耗費的分鐘數。
func perform(cid: String, act: Dictionary, noise := "") -> int:
	var me: Dictionary = world.s.characters[cid]
	var missing: Array = act.needs_items.filter(func(n): return not world.item_usable(cid, n))
	for n in missing:
		_tell(cid, "你手邊沒有「%s」，這件事做不到" % n)
	var ok := missing.is_empty()
	var minutes := 0
	if act.speech != "" and act.speech_before_move:
		_say(cid, act, {})
	for op in act.ops:
		if missing and not op.kind in ["move", "wait"]:
			continue
		var r := do_op(cid, op)
		ok = ok and r[0]
		minutes += r[1]
	# 有任何一步沒做到，就不採用文字描述，避免用敘述繞過判定
	var extra := {}
	if ok:
		extra = {"visible": act.visible_action, "concealed": act.concealed_action, "noise": noise}
	if act.speech != "" and not act.speech_before_move:
		_say(cid, act, extra)
	elif ok and (act.visible_action != "" or act.concealed_action != ""):
		emit(cid, me.location, extra)
	if act.inner != "":
		world.remember(cid, "你心想：" + act.inner, 2)
	return minutes


func _say(cid: String, act: Dictionary, extra: Dictionary) -> void:
	var t := world.find("characters", act.speech_target)
	var targets := []
	if not t.is_empty() and t.id != cid and world.can_hear(cid, t.id, act.volume):
		targets = [t.id]
	elif act.speech_target != "":
		_tell(cid, "%s不在聽得到的地方" % act.speech_target)
	var kw := {"speech": act.speech, "targets": targets, "volume": act.volume}
	kw.merge(extra)
	emit(cid, world.s.characters[cid].location, kw)


func _fail(cid: String, text: String) -> Array:
	_tell(cid, text)
	return [false, 0]


func _show(cid: String, op: Dictionary, text: String, noise := "") -> Dictionary:
	return emit(cid, world.s.characters[cid].location,
		{"concealed": text} if op.concealed else {"visible": text, "noise": noise})


func do_op(cid: String, op: Dictionary) -> Array:
	var s := world.s
	var me: Dictionary = s.characters[cid]
	var person := world.find("characters", op.target)
	var near: bool = not person.is_empty() and person.id != cid and person.location == me.location
	var item := world.find("items", op.item if op.item != "" else op.target)
	var label: String = op.item if op.item != "" else op.target
	match op.kind:
		"move":
			var place := world.find("locations", op.target)
			if place.is_empty():
				return _fail(cid, "你不知道怎麼去「%s」" % op.target)
			return go(cid, place.id, op.use_key, op.concealed)
		"wait":
			return [true, clampi(op.amount, 1, 1440)]
		"give":
			if item.is_empty() or item.holder != cid:
				return _fail(cid, "你身上沒有「%s」" % label)
			if not near:
				return _fail(cid, "對方不在這裡")
			item.holder = person.id
			_show(cid, op, "把%s交給%s" % [item.name, person.name])
			_progress(cid, "交出" + item.name)
			return [true, 0]
		"examine":
			if item.is_empty() or not world.item_usable(cid, item.name):
				return _fail(cid, "這裡沒有看到「%s」" % label)
			var e := _show(cid, op, "查看" + item.name)
			var body := "。".join([item.description, item.content].filter(func(x): return x != ""))
			note(cid, e.id, "你查看%s：%s" % [item.name, body if body != "" else "沒什麼特別的"])
			if item.content != "":
				_progress(cid, "得知%s的內容" % item.name)
			return [true, 5]
		"take":
			if item.is_empty() or item.hidden:
				return _fail(cid, "這裡沒有看到「%s」" % label)
			if item.holder == cid:
				return [true, 0]
			var at: String = s.characters[item.holder].location if item.holder != "" else item.location
			if at != me.location:
				return _fail(cid, "這裡沒有看到「%s」" % label)
			if not item.portable:
				return _fail(cid, item.name + "搬不走")
			if item.holder != "" and world.roll() < 0.6:
				emit(cid, me.location, {"visible": "想拿走%s的%s，被當場發現" % [world.name_of(item.holder), item.name]})
				return [false, 0]
			item.holder = cid
			item.location = ""
			_show(cid, op, "拿走" + item.name)
			_progress(cid, "取得" + item.name)
			return [true, 1]
		"pay":
			if op.amount <= 0 or op.amount > me.money:
				return _fail(cid, "你沒有 %d 元可以付" % op.amount)
			if not near:
				return _fail(cid, "對方不在這裡")
			me.money -= op.amount
			person.money += op.amount
			_show(cid, op, "付給%s %d 元" % [person.name, op.amount])
			_progress(cid, "付出 %d 元" % op.amount)
			return [true, 0]
		"search":
			var e := _show(cid, op, "四處翻找", "翻東西的聲音")
			var found := false
			for i in s.items.values():
				if i.hidden and i.location == me.location:
					var hint := AweWorld.grams(i.name + i.hidden_hint)
					var hit := AweWorld.grams(op.text).keys().any(func(k): return hint.has(k))
					if world.roll() >= i.difficulty - (0.3 if hit else 0.0):
						i.hidden = false
						found = true
						note(cid, e.id, "你在%s找到%s" % [i.hidden_hint if i.hidden_hint != "" else "角落", i.name])
						_progress(cid, "找到" + i.name)
			if not found:
				_tell(cid, "翻了一陣子，沒找到特別的東西")
			return [true, 10]
		"invite":
			var home: Dictionary = s.locations.get(me.location, {})
			if home.is_empty() or not cid in home.residents:
				return _fail(cid, "這裡不是你的住處，你不能讓人進來")
			if person.is_empty():
				return _fail(cid, "沒有這個人")
			s.permissions.append(person.id + ":" + home.id)
			var e := emit(cid, home.id, {"visible": "打開門，示意%s可以進來" % person.name})
			if person.location == home.door:
				if person.is_player:
					note(person.id, e.id, "%s打開門，示意你可以進去" % me.name, 4)
				else:
					go(person.id, home.id)
					person.stay_until = s.time + STAY
			return [true, 0]
		"decide":
			var topic := ""
			for t in me.authority:
				if op.topic != "" and (op.topic in t or t in op.topic):
					topic = t
			if topic == "" or op.text == "":
				report.rejected.append("%s無權決定「%s」：%s" % [me.name, op.topic, op.text])
				return _fail(cid, "你沒有權力決定「%s」" % op.topic)
			var kept: Array = s.facts
			s.facts = kept.filter(func(f): return f.subject != me.name or f.relation != topic or f.locked)
			var error := world.add_fact(me.name, topic, op.text, me.name + "的決定")
			if error != "":
				s.facts = kept
				report.rejected.append("%s：%s" % [op.text, error])
				return _fail(cid, "這個決定和既有的事實衝突")
			var e := _show(cid, op, "正式決定「%s」：%s" % [topic, op.text])
			for m in s.memories:
				if m.event_id == e.id:
					m.importance = 9
			report.progress.append("%s決定：%s" % [me.name, op.text])
			return [true, 0]
	# attempt：其他有難度的行動
	var d := clampf(op.difficulty, 0.05, 0.95)
	var x := world.roll()
	var outcome := "失敗"
	if x >= d + 0.15:
		outcome = "成功"
	elif x >= d:
		outcome = "成功，但付出一點代價"
	elif x >= d - 0.15:
		outcome = "只成功了一部分"
	_show(cid, op, "試著%s，結果%s" % [op.text, outcome])
	if x >= d:
		_progress(cid, op.text)
		var f: Array = op.result_fact
		if f.size() == 3:
			var error := "不能靠敘述取得物品、金錢或身分" if _ownership.search(f[1]) else world.add_fact(f[0], f[1], f[2], "行動結果")
			if error != "":
				report.rejected.append("%s：%s" % ["｜".join(f), error])
	return [x >= d, 10]


# ================= 移動 =================
func path(start: String, end: String) -> Array:
	var queue := [[start]]
	var seen := {start: true}
	while queue:
		var p: Array = queue.pop_front()
		if p[-1] == end:
			return p.slice(1)
		for n in world.s.locations[p[-1]].adjacent:
			# 不能把別人的家當成通道
			if not seen.has(n) and (n == end or world.s.locations[n].residents.is_empty()):
				seen[n] = true
				queue.append(p + [n])
	return []


func may_enter(cid: String, dest: String) -> bool:
	var place: Dictionary = world.s.locations[dest]
	return place.residents.is_empty() or cid in place.residents or (cid + ":" + dest) in world.s.permissions


func go(cid: String, dest: String, use_key := false, concealed := false, own := true) -> Array:
	var s := world.s
	var me: Dictionary = s.characters[cid]
	var place: Dictionary = s.locations[dest]
	if me.location == dest:
		return [true, 0]
	var has_key: bool = place.keys.any(func(k): return s.items.has(k) and s.items[k].holder == cid)
	var allowed := may_enter(cid, dest)
	if use_key and not allowed and not has_key:
		_tell(cid, "你沒有%s的鑰匙" % place.name)
	var goal: String = dest if allowed or (use_key and has_key) or place.door == "" else place.door
	var steps := 0
	if me.location != goal:
		var key := "concealed" if concealed else "visible"
		if me.location != "":
			var p := path(me.location, goal)
			if p.is_empty():
				return _fail(cid, "從這裡到不了" + place.name)
			steps = p.size()
			s.permissions = s.permissions.filter(func(x): return x != cid + ":" + me.location)
			emit(cid, me.location, {key: "偷偷離開" if concealed else "離開了"}, own, true)
		me.location = goal
		me.asleep = false
		me.activity = ""
		emit(cid, goal, {key: ("悄悄" if concealed else "") + "來到" + s.locations[goal].name}, own, true)
	if goal == dest:
		return [true, steps]
	var home: Array = place.residents.filter(func(c): return s.characters[c].location == dest)
	emit(cid, goal, {"visible": "敲了敲%s的門" % place.name, "noise": "敲門聲", "knock": true, "targets": home})
	if home.is_empty():
		_tell(cid, place.name + "沒有人應門")
	return [true, steps + 1]


# ================= 時間與背景世界 =================
func advance(minutes: int) -> void:
	while minutes > 0:
		var step := mini(SLICE, minutes)
		world.s.time += step
		minutes -= step
		if _processes():
			return  # 有事找上門，等待就到此為止
		_schedules()
		_gossip()


func _schedules() -> void:
	var now := world.hhmm()
	for c in world.s.characters.values():
		if c.is_player or busy.has(c.id) or world.s.time < c.stay_until:
			continue
		for slot in c.schedule:
			var inside: bool = (slot.start <= now and now < slot.end) if slot.start < slot.end else (now >= slot.start or now < slot.end)
			if not inside:
				continue
			var where = slot.get("location")
			if where == null:
				if c.location != "":
					emit(c.id, c.location, {"visible": "離開了"}, false, true)
					c.location = ""
			elif c.location != where:
				go(c.id, where, false, false, false)
			if where != null and c.location == where:
				c.activity = slot.get("activity", "")
				c.asleep = slot.get("asleep", false)
			break


func _processes() -> bool:
	var s := world.s
	var start: int = report.observations.size()
	for p in s.processes:
		var hm: PackedStringArray = p.at.split(":")
		if p.status != "pending" or s.time < (int(p.day) - 1) * 1440 + int(hm[0]) * 60 + int(hm[1]):
			continue
		if not p.conditions.all(func(k): return AweConditions.check(k, world)):
			p.status = "cancelled"
			continue
		p.status = "done"
		for e in p.effects:
			_effect(e)
	return report.observations.slice(start).any(
		func(o): return o.character == s.player and o.channel != "heard_muffled")


func _effect(e: Dictionary) -> void:
	var s := world.s
	var c: Dictionary = s.characters.get(e.get("character", ""), {})
	var place: String = e.get("location", "")
	if place == "@player":
		place = world.player().location
	match e.kind:
		"move":
			go(c.id, place)
			c.stay_until = s.time + STAY
		"event", "talk":
			var target: String = e.get("target", "")
			if e.kind == "talk":
				for id in [c.id, target]:
					s.characters[id].location = place
					s.characters[id].asleep = false
			var where: String = place if place != "" else c.get("location", "")
			if where != "":
				emit(c.get("id", ""), where, {"visible": e.get("text", ""), "speech": e.get("speech", ""),
					"targets": [target] if target != "" else []})
		"goal":
			c.goals.append(e.text)
		"belief":
			c.beliefs.append(e.text)


## 不在玩家身邊的 NPC 相遇時，可能把見聞說出去。訊息只能靠真實發生的對話傳播。
func _gossip() -> void:
	var s := world.s
	var here: String = world.player().location
	var pname: String = world.player().name
	for a in s.characters.values():
		if a.is_player or a.gossip <= 0 or a.asleep or a.location in ["", here] or busy.has(a.id):
			continue
		for b in world.present(a.location, a.id):
			if b.asleep or busy.has(b.id) or world.roll() >= a.gossip * 0.3:
				continue
			var known: Array = s.memories.filter(func(m): return m.character == b.id).map(func(m): return m.text)
			var best := {}
			for m in s.memories:
				if m.character == a.id and not m.private and m.importance >= 3 and pname in m.text \
						and not b.name in m.text and not "『" in m.text and s.turn - m.turn <= 30 \
						and (best.is_empty() or m.importance >= best.importance) \
						and not known.any(func(k): return retell(m.text) in k):
					best = m
			if not best.is_empty():
				emit(a.id, a.location, {"speech": "我跟你說，" + retell(best.text), "targets": [b.id]})
				busy[a.id] = true
				busy[b.id] = true
				break


## 把「你」經歷的事改成「我」來轉述，引號內的原話不動。
static func retell(text: String) -> String:
	var out := ""
	var quoted := false
	for ch in text:
		if ch == "「":
			quoted = true
			ch = "『"
		elif ch == "」":
			quoted = false
			ch = "』"
		elif ch == "你" and not quoted:
			ch = "我"
		out += ch
	return out
