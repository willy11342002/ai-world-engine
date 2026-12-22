class_name AweEngine
extends Node
## 遊戲進行的核心。不依賴任何畫面，測試、桌面版和網頁版都用同一份。
##
## 用法：open(資料夾) → new_game() → 反覆呼叫 next()，依回傳的 type 處理：
##   line     {speaker, name, text}   顯示一句
##   choices  {options}               等玩家選，再呼叫 choose(i)
##   hub      {options}               自由行動，再呼叫 act(i)
##   end      章節結束
## 接了模型時，choices 和 hub 都可以改呼叫 await say(text)。

signal model_failed(message: String)

const SAVE_VERSION := 1
const MAX_NPCS := 3
const STALL_LIMIT := 3
const PUSH := "你決定主動推動局勢：說出一件你確實知道、對對方有用的事，或提出一個具體的條件或要求。不要再拖延。"

var dir := ""
var config := {}
var world: AweWorld
var rules: AweRules
var script_data: AweStoryScript
var settings := AweSettings.new()
var safety := AweSafety.new()
var llm  ## AweProvider，或測試用的替身
var suspended := false  ## 模型斷線後暫停，直到玩家按重試
var thinking := false
var save_dir := "user://saves"
var _data := {}
var _session := 0  ## 讀檔或開新遊戲後，還在路上的模型回應要作廢
var _buck := RegEx.create_from_string("上面的人|上面還有|上頭|更上層|更高層|高層(決定|說|不)|幕後|背後(的人|還有|那位)|老闆的老闆|真正做主的")


# ================= 載入 =================
## 回傳錯誤清單，空的代表可以開始。
func open(folder: String) -> Array:
	dir = folder.trim_suffix("/")
	var errors := []
	config = _read_json(dir + "/game.json", errors)
	_data = {}
	for file in _files(dir + "/world", ".json"):
		var part := _read_json(file, errors)
		for k in part:
			if _data.has(k):
				errors.append("%s 重複定義 %s" % [file, k])
		_data.merge(part)
	if errors:
		return errors
	errors.append_array(_check_data(_data))
	if errors:
		return errors
	world = AweWorld.create(_data)
	var files := {}
	for file in _files(dir + "/story", ".story"):
		files[file.get_file()] = FileAccess.get_file_as_string(file)
	script_data = AweStoryScript.parse(files, world)
	errors.append_array(script_data.errors)
	for p in world.s.processes:
		for c in p.conditions:
			errors.append_array(AweConditions.lint(c, world, false, script_data.nodes))
	for n in script_data.nodes.values():
		if n.auto and not n.once:
			errors.append("%s @auto 段落要加 @once，否則會一直重複" % n.where)
	for bg in script_data.backgrounds():
		if not world.s.locations.has(bg[0]) and art("bg", bg[0]) == "":
			errors.append("%s 沒有這張場景圖「%s」" % [bg[1], bg[0]])
	var start: String = config.get("start", "")
	if start != "" and not script_data.nodes.has(start):
		errors.append("game.json 的 start 指向不存在的段落「%s」" % start)
	if "key" in JSON.stringify(config.get("llm", {})).to_lower():
		errors.append("game.json 不能放 API key，打包後任何人都能取出")
	settings.setup(config.get("llm", {}))
	safety = AweSafety.new(config.get("safety", {}).get("blocked", []))
	if llm == null:
		llm = AweProvider.new(settings)
		add_child(llm)
	return errors


## 圖片路徑，沒有就回傳空字串。kind 是 bg 或 chars。
func art(kind: String, id: String) -> String:
	for ext in ["png", "webp", "jpg", "svg"]:
		var p := "%s/art/%s/%s.%s" % [dir, kind, id, ext]
		if ResourceLoader.exists(p):
			return p
	return ""


static func _files(folder: String, ext: String) -> Array:
	return Array(DirAccess.get_files_at(folder)).filter(func(f): return f.ends_with(ext)).map(
		func(f): return folder + "/" + f)


static func _read_json(file: String, errors: Array) -> Dictionary:
	var json := JSON.new()
	if not FileAccess.file_exists(file):
		errors.append("找不到 " + file)
	elif json.parse(FileAccess.get_file_as_string(file)) != OK:
		errors.append("%s 第 %d 行：%s" % [file, json.get_error_line() + 1, json.get_error_message()])
	elif json.data is Dictionary:
		return _whole(json.data)
	return {}


## JSON 只有浮點數，把整數還原，避免畫面出現 5.0。
static func _whole(v):
	if v is Dictionary:
		for k in v:
			v[k] = _whole(v[k])
	elif v is Array:
		for i in v.size():
			v[i] = _whole(v[i])
	elif v is float and v == floorf(v):
		return int(v)
	return v


static func _check_data(d: Dictionary) -> Array:
	var errors := []
	var need := func(table: String, key, where: String) -> void:
		if key != null and key != "" and key != "@player" and not d.get(table, {}).has(key):
			errors.append("%s 引用不存在的 %s：%s" % [where, table, key])
	need.call("characters", d.get("player", "player"), "player")
	for id in d.get("characters", {}):
		var c: Dictionary = d.characters[id]
		need.call("locations", c.get("location"), id)
		for slot in c.get("schedule", []):
			need.call("locations", slot.get("location"), id + " 的作息")
	for id in d.get("locations", {}):
		var l: Dictionary = d.locations[id]
		for x in l.get("adjacent", []) + l.get("visible_from", []) + l.get("audible_to", {}).keys() + [l.get("door")]:
			need.call("locations", x, id)
		for x in l.get("residents", []):
			need.call("characters", x, id)
		for x in l.get("keys", []):
			need.call("items", x, id)
	for id in d.get("items", {}):
		need.call("characters", d.items[id].get("holder"), id)
		need.call("locations", d.items[id].get("location"), id)
	for a in d.get("relationships", {}):
		for x in [a] + d.relationships[a].keys():
			need.call("characters", x, "relationships")
	for p in d.get("processes", []):
		for e in p.effects:
			for k in ["character", "target"]:
				need.call("characters", e.get(k), p.id)
			need.call("locations", e.get("location"), p.id)
	return errors


func new_game(player_name := "") -> void:
	_session += 1
	thinking = false
	world = AweWorld.create(_data)
	world.s.seed = randi()
	if player_name.strip_edges() != "":
		world.player().name = player_name.strip_edges().left(12)
	rules = AweRules.new(world)
	if config.get("start", "") != "":
		_enter(config.start)


# ================= 分支劇情 =================
func next() -> Dictionary:
	var st: Dictionary = world.s.story
	while true:
		if st.ended:
			return {"type": "end"}
		if st.node == "":
			var auto := _auto_node()
			if auto == "":
				return {"type": "hub", "options": hub_options()}
			_enter(auto)
		var node: Dictionary = script_data.nodes[st.node]
		if st.index >= node.steps.size():
			_leave()
			continue
		var step: Dictionary = node.steps[st.index]
		if step.type == "choices":
			return {"type": "choices", "options": _open_choices(step)}
		st.index += 1
		if step.get("if", "") != "" and not AweConditions.check(step.if, world):
			continue
		match step.type:
			"bg": st["bg"] = step.bg
			"jump": _jump(step.to)
			"effect":
				_hold_scene()
				var from: int = rules.report.events.size()
				AweConditions.apply(step.text, rules)
				var heard := _speech_beats(from)
				if heard:
					return heard[0]
			"line":
				if step.speaker != "":
					st["last"] = step.speaker
					_authored_speech(step.speaker, step.text)
				else:
					# 旁白是玩家的見聞，只有玩家自己記得
					rules.note(world.s.player, "", step.text, 3)
				return line(step.speaker, step.text)
	return {}


func line(speaker: String, text: String) -> Dictionary:
	return {"type": "line", "speaker": speaker, "name": world.name_of(speaker) if speaker != "" else "",
		"text": text.replace("{player}", world.player().name)}


## 寫好的台詞也是真實發生的事件，在場的人都會記得，之後接上模型才會連貫。
func _authored_speech(speaker: String, text: String) -> void:
	var c: Dictionary = world.s.characters[speaker]
	if c.location == "":
		return
	var targets := []
	if speaker != world.s.player:
		targets = [world.s.player]
	elif world.s.story.get("last_npc", "") != "":
		targets = [world.s.story.last_npc]
	if speaker != world.s.player:
		world.s.story["last_npc"] = speaker
	rules.emit(speaker, c.location, {"speech": text.replace("{player}", world.player().name), "targets": targets})


func _auto_node() -> String:
	for id in script_data.order:
		var n: Dictionary = script_data.nodes[id]
		if n.auto and _available(n):
			return id
	return ""


func _available(n: Dictionary) -> bool:
	return not (n.once and world.s.story.seen.has(n.id)) and n.when.all(
		func(c): return AweConditions.check(c, world))


func _enter(id: String) -> void:
	world.s.story.merge({"node": id, "index": 0, "last_npc": ""}, true)
	world.s.story.seen[id] = world.s.story.seen.get(id, 0) + 1


func _leave() -> void:
	world.s.story.merge({"node": "", "index": 0, "bg": ""}, true)


func _jump(to: String) -> void:
	if to == "END":
		world.s.story.ended = true
		_leave()
	elif to == "HUB":
		_leave()
	else:
		_enter(to)


## 對話進行中，在場的人不會照作息走開。
func _hold_scene() -> void:
	rules.busy = {}
	for c in world.present(world.player().location):
		rules.busy[c.id] = true


func _open_choices(step: Dictionary) -> Array:
	var out := []
	for o in step.options:
		if AweConditions.check(o.if, world):
			out.append({"label": o.text, "to": o.to})
	return out


func choose(i: int) -> void:
	var step: Dictionary = script_data.nodes[world.s.story.node].steps[world.s.story.index]
	var o: Dictionary = _open_choices(step)[i]
	_begin(o.label)
	_record_choice(o.label)
	_jump(o.to)


func _begin(input: String) -> void:
	world.s.turn += 1
	rules.begin(input)
	rules.busy = {}


func _record_choice(label: String) -> void:
	var t := label.replace("（", "(").replace("）", ")").strip_edges()
	var here: String = world.player().location
	if t.begins_with("(略)"):
		return
	if t.begins_with("(心想)"):
		world.remember(world.s.player, "你心想：" + t.substr(4).strip_edges(), 2)
	elif t.begins_with("(偷偷)"):
		rules.emit(world.s.player, here, {"concealed": t.substr(4).strip_edges()})
	elif t.begins_with("「"):
		_authored_speech(world.s.player, t.get_slice("「", 1).get_slice("」", 0))
	else:
		rules.emit(world.s.player, here, {"visible": t})


func hub_options() -> Array:
	var out := []
	for id in script_data.order:
		var n: Dictionary = script_data.nodes[id]
		if n.menu != "" and _available(n):
			out.append({"label": n.menu, "kind": "node", "id": id})
	var here: Dictionary = world.s.locations[world.player().location]
	for id in here.adjacent:
		if rules.may_enter(world.s.player, id):
			out.append({"label": "前往" + world.s.locations[id].name, "kind": "move", "id": id})
	var wait: int = config.get("hub_wait", 30)
	if wait > 0:
		out.append({"label": "打發時間（%d 分鐘）" % wait, "kind": "wait", "id": ""})
	return out


## 執行自由行動的選項，回傳要顯示的內容。之後繼續呼叫 next()。
func act(i: int) -> Array:
	var o: Dictionary = hub_options()[i]
	_begin(o.label)
	match o.kind:
		"node":
			_enter(o.id)
			return []
		"move":
			var r := rules.go(world.s.player, o.id)
			rules.advance(maxi(5, r[1]))
			return arrival()
	var minutes: int = config.get("hub_wait", 30)
	rules.advance(minutes)
	var heard := _speech_beats(0)
	return heard if heard else [line("", "時間慢慢過去。現在是 %s。" % world.hhmm())]


func arrival() -> Array:
	var here: Dictionary = world.s.locations[world.player().location]
	var text := "%s。%s。" % [here.name, here.description]
	var people: Array = world.present(here.id, world.s.player).map(
		func(c): return "%s在這裡%s" % [c.name, "，" + c.activity if c.activity != "" else ""])
	if people:
		text += "\n" + "。".join(people) + "。"
	return [line("", text)] + _speech_beats(0)


## 把玩家聽得清楚的話，轉成要顯示的台詞。
func _speech_beats(from: int) -> Array:
	var heard := {}
	for o in rules.report.observations:
		if o.character == world.s.player and o.channel in ["self", "direct", "heard_clear"]:
			heard[o.event_id] = true
	var out := []
	for e in rules.report.events.slice(from):
		if e.speech != "" and heard.has(e.id):
			out.append(line(e.actor, e.speech))
	return out


func background() -> String:
	var bg: String = world.s.story.get("bg", "")
	return bg if bg != "" else world.player().location


# ================= 模型模式 =================
## 目前的玩法：none、local、remote。開發用的 cli 玩法和 remote 相同。
func mode() -> String:
	if suspended:
		return "none"
	return "remote" if settings.mode == "cli" else settings.mode


func can_talk() -> bool:
	return mode() != "none" and not thinking and not world.s.story.ended


## 玩家自由輸入。target 只有本地模式會用到。
## 失敗時世界會回到輸入前的樣子，並自動退回分支劇情。
func say(text: String, target := "") -> Array:
	text = text.strip_edges().left(500)
	if text == "" or not can_talk():
		return []
	if safety.blocked(text):
		return [line("", "（這個內容不能放進遊戲，換個方式試試。世界沒有變化。）")]
	var backup: Dictionary = world.s.duplicate(true)
	var session := _session
	thinking = true
	_begin(text)
	var beats: Array
	if mode() == "local":
		beats = await _chat_turn(text, target)
	else:
		beats = await _full_turn(text)
	if session != _session:
		return []  # 期間讀檔或開了新遊戲
	thinking = false
	if beats and beats[0].type == "error":
		world.s = backup
		suspended = true
		model_failed.emit(beats[0].text)
		return [line("", "（%s。已切回分支劇情，剛才的輸入沒有生效。）" % beats[0].text)]
	return beats


func retry_model() -> void:
	suspended = false


func hint() -> Array:
	if mode() != "remote" or thinking:
		return []
	var session := _session
	thinking = true
	var r: Dictionary = await llm.ask("hint", AweContext.HINT, AweContext.hint(world))
	if session != _session:
		return []
	thinking = false
	var options := AweSchema.texts(r.data.get("options"), 3).filter(func(t): return not safety.blocked(t))
	return [line("", "你可以試試：\n・" + "\n・".join(options) if options else "（現在想不到提示。）")]


## 本地小模型：只有對話，一回合只呼叫一次，不解析行動，也不能改變事實。
func _chat_turn(text: String, target: String) -> Array:
	var me := world.player()
	var people := world.present(me.location, me.id).filter(func(c): return not c.asleep)
	if people.is_empty():
		return [line("", "這裡沒有人可以說話。")]
	var who: Dictionary = people[0]
	for c in people:
		if c.id == target:
			who = c
	_hold_scene()
	rules.emit(me.id, me.location, {"speech": text.trim_prefix("「").trim_suffix("」"), "targets": [who.id]})
	var prompt := AweContext.npc(world, who.id, _now(), "", true)
	rules.report.npc_inputs[who.id] = prompt
	var r: Dictionary = await llm.ask("npc", AweContext.CHAT, prompt)
	if not r.ok:
		return [{"type": "error", "text": r.error}]
	var act := AweSchema.chat_act(r.data)
	if act.speech == "" or safety.blocked(act.speech):
		act.speech = "……"
	rules.emit(who.id, who.location, {"speech": act.speech, "targets": [me.id]})
	_feel(who.id, act)
	rules.advance(3)
	return _speech_beats(0)


func _now() -> Dictionary:
	var out := {}
	for e in rules.report.events:
		out[e.id] = true
	return out


func _feel(cid: String, act: Dictionary) -> void:
	var r := world.rel(cid, world.s.player)
	r.trust = clampi(r.trust + act.trust_delta, -100, 100)
	r.fear = clampi(r.fear + act.fear_delta, 0, 100)
	if absi(act.trust_delta) >= 5 or absi(act.fear_delta) >= 5:
		rules.report.progress.append(world.name_of(cid) + "的態度明顯改變")


func _full_turn(text: String) -> Array:
	var r: Dictionary = await llm.ask("parse", AweContext.PARSE, AweContext.parse(world, text))
	if not r.ok:
		# 解析失敗時絕不能把原文當成行動，否則隱藏的內容會外洩
		return [{"type": "error", "text": r.error}]
	var intent := AweSchema.intent(r.data)
	if intent.asks_hint:
		thinking = false
		return await hint()
	if intent.interest != "" and not intent.interest in world.s.interests:
		world.s.interests = (world.s.interests + [intent.interest]).slice(-10)
	if world.s.story.node != "":
		intent.ops = intent.ops.filter(func(o): return not o.kind in ["move", "wait"])
		_hold_scene()
	var minutes: int = intent.minutes + rules.perform(world.s.player, intent, intent.noise)
	await _npcs_react(intent)
	rules.advance(minutes)
	world.s.stall = world.s.stall + 1 if intent.seeking and not rules.report.progress else 0
	return await _narrate()


## 只有確實感知到玩家、而且有理由反應的人，才會呼叫模型。
func _responders() -> Array:
	var me := world.player()
	var mine := {}
	for e in rules.report.events:
		if e.actor == me.id:
			mine[e.id] = e
	var first := []
	var rest := []
	for o in rules.report.observations:
		if o.character == me.id or not mine.has(o.event_id):
			continue
		var e: Dictionary = mine[o.event_id]
		if o.character in e.targets:
			if not o.character in first:
				first.append(o.character)
		elif world.s.characters[o.character].location == me.location and not o.character in rest:
			rest.append(o.character)
	return (first + rest.filter(func(c): return not c in first)).slice(0, MAX_NPCS)


func _npcs_react(intent: Dictionary) -> void:
	var who := _responders()
	var push: bool = intent.seeking and world.s.stall + 1 >= STALL_LIMIT and not rules.report.progress
	if push and who.is_empty():
		var best := ""
		for c in world.s.characters.values():
			if not c.is_player and not c.minor and c.location != "" and not c.asleep and (
					best == "" or world.rel(c.id, world.s.player).trust > world.rel(best, world.s.player).trust):
				best = c.id
		if best != "":
			rules.go(best, world.player().location)
			who = [best]
	for i in who.size():
		rules.busy[who[i]] = true
		await _npc(who[i], PUSH if push and i == 0 else "")
	if push and who:
		world.s.stall = 0
		rules.report.progress.append(world.name_of(who[0]) + "主動推動局勢")


func _npc(cid: String, directive: String) -> void:
	var c: Dictionary = world.s.characters[cid]
	var report: Dictionary = rules.report
	c.merge({"asleep": false, "activity": "正在和人互動", "stay_until": world.s.time + AweRules.STAY}, true)
	var now := _now()
	var act := {}
	var problem := ""
	for attempt in 2:
		var prompt := AweContext.npc(world, cid, now, (directive + "\n" + problem).strip_edges())
		report.npc_inputs[cid] = prompt
		var r: Dictionary = await llm.ask("npc", AweContext.NPC, prompt)
		if not r.ok:
			report.rejected.append("%s沒有反應：%s" % [c.name, r.error])
			return
		act = AweSchema.npc_act(r.data)
		var reason := _npc_problem(cid, act)
		if reason == "":
			problem = ""
			break
		report.rejected.append("%s的回應被退回：%s" % [c.name, reason])
		problem = "剛才的回應不成立：%s。請直接回應，或明確說出能決定的人是誰。" % reason
	if problem != "":
		act = AweSchema.npc_act({"visible_action": "沉默了一下，沒有正面回答"})
	for m in act.mentions:
		_admit(m, c)
	if act.speech != "" and world.find("characters", act.speech_target).is_empty():
		act.speech_target = world.player().name  # 沒指定對象時，就是在回應玩家
	rules.perform(cid, act)
	_feel(cid, act)
	c.beliefs = (c.beliefs + act.beliefs.filter(func(b): return not b in c.beliefs)).slice(-30)
	if act.memory != "":
		world.remember(cid, act.memory, act.importance)


## 擋下「再往上推一層」和不當內容。能決定的人必須已經存在。
func _npc_problem(cid: String, act: Dictionary) -> String:
	var said: String = act.speech + act.visible_action + act.concealed_action
	for o in act.ops:
		said += o.text
	if safety.blocked(said):
		return "內容不適合放進遊戲"
	var boss := world.find("characters", act.defer_to)
	if act.defer_to != "" and (boss.is_empty() or boss.id == cid or boss.authority.is_empty()):
		return "「%s」不是已存在、能做決定的人" % act.defer_to
	if act.mentions.any(func(m): return m.higher_authority):
		return "不能新增更上層的決策者"
	if boss.is_empty() and _buck.search(act.speech):
		return "把決定推給沒有指名的人"
	return ""


## 讓世界長出新的人或地點。存進去之後就是事實，不能反悔。
func _admit(m: Dictionary, speaker := {}) -> void:
	var s := world.s
	if m.name == "" or safety.blocked(m.name + m.description):
		return
	for table in ["characters", "locations", "items"]:
		if not world.find(table, m.name).is_empty():
			return
	if m.higher_authority or _buck.search(m.description):
		rules.report.rejected.append("不能新增更上層的決策者：" + m.name)
		return
	var here: Dictionary = s.locations[world.player().location]
	var public: Dictionary = here if here.residents.is_empty() or here.door == "" else s.locations[here.door]
	match m.kind:
		"person":
			var id := world.next_id("npc")
			var c := AweWorld.DEFAULTS.character.duplicate(true)
			c.merge({"id": id, "name": m.name, "minor": true, "public": m.description,
				"core_facts": ["你是%s。%s" % [m.name, m.description]]}, true)
			s.characters[id] = c
			if speaker:
				# 被提到的人必須真的找得到，線索才能兌現
				var spots: Array = s.locations.values().filter(func(l): return l.residents.is_empty())
				var spot: Dictionary = spots[int(world.roll() * spots.size())]
				c.schedule = [{"start": "17:00", "end": "21:00", "location": spot.id}]
				world.add_fact(m.name, "傍晚常出現在", spot.name, speaker.name)
				world.rel(speaker.id, id).reason = "傍晚常在" + spot.name
			else:
				c.location = here.id
			world.rel(s.player, id).reason = m.description
		"place":
			var id := world.next_id("loc")
			var l := AweWorld.DEFAULTS.location.duplicate(true)
			l.merge({"id": id, "name": m.name, "description": m.description, "adjacent": [public.id]}, true)
			s.locations[id] = l
			public.adjacent.append(id)
		"item":
			if speaker:
				return  # 角色口頭提到的物品只算宣稱
			var id := world.next_id("item")
			var i := AweWorld.DEFAULTS.item.duplicate(true)
			i.merge({"id": id, "name": m.name, "location": here.id, "description": m.description, "portable": false}, true)
			s.items[id] = i


func _narrate() -> Array:
	var quotes := RegEx.create_from_string("「[^」]*」")
	var seen := []
	for o in rules.report.observations:
		if o.character == world.s.player:
			seen.append(quotes.sub(o.text, "（台詞）", true))
	var text := ""
	var feedback := ""
	for attempt in 2:
		var r: Dictionary = await llm.ask("narrator", AweContext.NARRATOR, AweContext.narrator(world, seen, rules.report.results, feedback))
		if not r.ok:
			rules.report.rejected.append("旁白改用基本文字：" + r.error)
			break
		var draft := AweSchema.text(r.data.get("text"), 500)
		if draft == "" or "「" in draft or safety.blocked(draft):
			rules.report.rejected.append("旁白不符合規則，已退回")
			feedback = "不要寫台詞，也不要使用「」"
			continue
		var a: Dictionary = await llm.ask("audit", AweContext.AUDIT, AweContext.audit(world, draft))
		var audit := AweSchema.audit(a.data)
		var bad: Array = audit.contradictions.filter(func(c): return c.quote != "" and c.quote in draft)
		if bad:
			for c in bad:
				rules.report.rejected.append("旁白與事實矛盾：%s（%s）" % [c.quote, c.reason])
			feedback = "\n".join(bad.map(func(c): return c.quote))  # 只給原句，不給理由，避免洩漏秘密
			continue
		for m in audit.mentions:
			_admit(m)
		for f in audit.facts:
			var error := world.add_fact(f[0], f[1], f[2], "場景")
			if error != "" and error != "重複的事實":
				rules.report.rejected.append("%s：%s" % ["｜".join(f), error])
		text = draft
		break
	if text == "":
		var rows: Array = seen.filter(func(t): return not "（台詞）" in t) + rules.report.results
		text = "\n".join(rows)
	var out := _speech_beats(0)
	if text != "":
		out.push_front(line("", text))
	return out if out else [line("", "時間靜靜過去。")]


# ================= 存檔與檢舉 =================
func save_game(slot: String) -> Error:
	DirAccess.make_dir_recursive_absolute(save_dir)
	var f := FileAccess.open("%s/%s.sav" % [save_dir, slot.validate_filename()], FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_var({"version": SAVE_VERSION, "game": config.get("id", ""), "label": "%s・%s" % [world.clock(), world.s.locations[world.player().location].name], "state": world.s})
	return OK


## 讀檔不允許內含物件，避免別人給的存檔夾帶程式。
func read_save(slot: String) -> Dictionary:
	var f := FileAccess.open("%s/%s.sav" % [save_dir, slot.validate_filename()], FileAccess.READ)
	if f == null:
		return {}
	var d = f.get_var(false)
	return d if d is Dictionary and d.get("version") == SAVE_VERSION and d.get("game") == config.get("id", "") and d.get("state") is Dictionary else {}


func load_game(slot: String) -> bool:
	var d := read_save(slot)
	if d.is_empty():
		return false
	_session += 1
	thinking = false
	world = AweWorld.new()
	world.s = d.state
	rules = AweRules.new(world)
	var node: String = world.s.story.node
	if node != "" and not script_data.nodes.has(node):
		_leave()  # 改版後段落不存在，回到自由行動
	return true


## 把有問題的內容存成檔案，回傳路徑。不會自動送出任何東西。
func save_report(shown: String, reason: String) -> String:
	DirAccess.make_dir_recursive_absolute("user://reports")
	var path := "user://reports/%s.json" % Time.get_datetime_string_from_system().replace(":", "-")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return ""
	f.store_string(JSON.stringify({"game": config.get("id", ""), "mode": settings.mode, "model": settings.endpoint().get("model", ""),
		"input": rules.report.input, "shown": shown, "reason": reason}, "  "))
	return ProjectSettings.globalize_path(path)
