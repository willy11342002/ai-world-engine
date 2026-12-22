class_name AweStoryScript
extends RefCounted
## 分支劇情腳本（.story）的解析與檢查。
##
## === 段落名稱
## @menu 敲 2A 的門        自由行動時出現在選單
## @auto                   條件成立時自動觸發
## @when 條件              可寫多行，全部成立才算
## @once                   只會發生一次
## @bg 圖片                換場景圖，用 art/bg 裡的檔名（地點的圖會自動顯示）
## 一般文字是旁白
## 角色名：台詞            名稱或 id 都可以，用全形或半形冒號
## ~ 效果                  可寫條件：~ {flag x} trust.chen += 5
## * 選項文字 {條件} -> 段落
##     「」開頭是說出口的話，(偷偷) 是暗中行動，(心想) 是想法，其他是看得見的動作
## -> 段落                 -> END 結束章節，-> HUB 回到自由行動
## // 註解

var nodes := {}
var order := []
var errors := []


static func parse(files: Dictionary, w: AweWorld) -> AweStoryScript:
	var out := AweStoryScript.new()
	var speakers := {}
	for c in w.s.characters.values():
		speakers[c.id] = c.id
		speakers[c.name] = c.id
	for file in files:
		out._parse_file(file, files[file], speakers)
	out._validate(w)
	return out


func _parse_file(file: String, text: String, speakers: Dictionary) -> void:
	var node := {}
	var n := 0
	for raw in text.split("\n"):
		n += 1
		var line := raw.strip_edges()
		var where := "%s:%d" % [file, n]
		if line == "" or line.begins_with("//"):
			continue
		if line.begins_with("==="):
			var id := line.trim_prefix("===").trim_suffix("===").strip_edges()
			if id == "" or nodes.has(id):
				errors.append("%s 段落名稱空白或重複「%s」" % [where, id])
			node = {"id": id, "menu": "", "auto": false, "once": false, "when": [], "steps": [], "where": where}
			nodes[id] = node
			order.append(id)
			continue
		if node.is_empty():
			errors.append(where + " 內容要寫在 === 段落 之後")
			continue
		if line.begins_with("@"):
			var word := line.get_slice(" ", 0)
			var arg := line.substr(word.length()).strip_edges()
			match word:
				"@menu": node.menu = arg
				"@auto": node.auto = true
				"@once": node.once = true
				"@when": node.when.append(arg)
				"@bg": node.steps.append({"type": "bg", "bg": arg, "where": where})
				_: errors.append("%s 不認得 %s" % [where, word])
		elif line.begins_with("->"):
			node.steps.append({"type": "jump", "to": line.substr(2).strip_edges(), "where": where})
		elif line.begins_with("~"):
			var c := _condition(line.substr(1).strip_edges())
			node.steps.append({"type": "effect", "text": c[0], "if": c[1], "where": where})
		elif line.begins_with("*"):
			var i := line.rfind("->")
			if i < 0:
				errors.append(where + " 選項少了 -> 段落")
				continue
			var c := _condition(line.substr(1, i - 1).strip_edges())
			var opt := {"text": c[0], "if": c[1], "to": line.substr(i + 2).strip_edges(), "where": where}
			if node.steps and node.steps[-1].type == "choices":
				node.steps[-1].options.append(opt)
			else:
				node.steps.append({"type": "choices", "options": [opt], "where": where})
		else:
			var c := _condition(line)
			var step := {"type": "line", "speaker": "", "text": c[0], "if": c[1], "where": where}
			for colon in ["：", ":"]:
				var i: int = c[0].find(colon)
				if i > 0 and speakers.has(c[0].left(i).strip_edges()):
					step.speaker = speakers[c[0].left(i).strip_edges()]
					step.text = c[0].substr(i + 1).strip_edges()
					break
			node.steps.append(step)


## 取出 {條件}，回傳 [剩下的文字, 條件]。
func _condition(t: String) -> Array:
	var a := t.find("{")
	var b := t.find("}")
	if a < 0 or b < a:
		return [t, ""]
	return [(t.left(a) + t.substr(b + 1)).strip_edges(), t.substr(a + 1, b - a - 1).strip_edges()]


## 腳本裡指定的場景圖，[圖片名稱, 位置]。
func backgrounds() -> Array:
	var out := []
	for n in nodes.values():
		for step in n.steps:
			if step.type == "bg":
				out.append([step.bg, step.where])
	return out


func _validate(w: AweWorld) -> void:
	for node in nodes.values():
		for c in node.when:
			for e in AweConditions.lint(c, w, false, nodes):
				errors.append("%s %s" % [node.where, e])
		var closed := false
		for step in node.steps:
			var found := []
			if closed:
				found.append("這行永遠不會執行到")
				closed = false
			match step.type:
				"jump":
					_check_target(step.to, found)
					closed = true
				"effect": found.append_array(AweConditions.lint(step.text, w, true, nodes))
				"choices":
					closed = true
					var always := false
					for o in step.options:
						_check_target(o.to, found)
						found.append_array(AweConditions.lint(o.if, w, false, nodes))
						always = always or o.if == ""
					if not always:
						found.append("至少要有一個沒有條件的選項，否則玩家可能卡住")
			if step.get("if", "") != "" and step.type != "choices":
				found.append_array(AweConditions.lint(step.if, w, false, nodes))
			for e in found:
				errors.append("%s %s" % [step.where, e])


func _check_target(to: String, found: Array) -> void:
	if not to in ["END", "HUB"] and not nodes.has(to):
		found.append("沒有這個段落「%s」" % to)
