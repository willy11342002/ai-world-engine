class_name AweConditions
extends RefCounted
## 劇情腳本用的條件與效果。語法刻意簡單：and、or、not，不支援括號。

const COMPARE := [">=", "<=", "==", "!=", ">", "<"]


static func check(text: String, w: AweWorld) -> bool:
	if text.strip_edges() == "":
		return true
	for part in text.split(" or "):
		var ok := true
		for atom in part.split(" and "):
			ok = ok and _atom(atom.strip_edges(), w)
		if ok:
			return true
	return false


static func _atom(a: String, w: AweWorld) -> bool:
	if a.begins_with("not "):
		return not _atom(a.substr(4).strip_edges(), w)
	for c in COMPARE:
		if c in a:
			var p := a.split(c, true, 1)
			var x := value(p[0].strip_edges(), w)
			var y := _number(p[1].strip_edges())
			match c:
				">=": return x >= y
				"<=": return x <= y
				"==": return x == y
				"!=": return x != y
				">": return x > y
				"<": return x < y
	var i := a.find(" ")
	var word := a.substr(0, i) if i > 0 else a
	var arg := a.substr(i + 1).strip_edges() if i > 0 else ""
	match word:
		"flag": return w.s.flags.get(arg, false)
		"has": return w.s.items[arg].holder == w.s.player
		"at": return w.player().location == arg
		"here": return w.s.characters[arg].location == w.player().location
		"home": return w.s.characters[arg].location in w.s.locations.keys().filter(func(l): return arg in w.s.locations[l].residents)
		"asleep": return w.s.characters[arg].asleep
		"seen": return w.s.story.seen.has(arg)
		"fact":
			var f := _split(arg)
			return w.has_fact(f[0], f[1], f[2] if f.size() > 2 else "")
	push_error("看不懂的條件：" + a)
	return false


static func value(key: String, w: AweWorld) -> int:
	match key:
		"money": return int(w.player().money)
		"day": return w.day()
		"time": return int(w.s.time) % 1440
	var p := key.split(".")
	return int(w.rel(p[1], w.s.player)[p[0]])


static func _number(t: String) -> int:
	if ":" in t:  # 12:30 換算成當天分鐘數
		return int(t.get_slice(":", 0)) * 60 + int(t.get_slice(":", 1))
	return int(t)


static func _split(t: String) -> Array:
	return Array(t.replace("｜", "|").split("|")).map(func(x): return x.strip_edges())


## 執行一行效果。advance 由外部傳入，因為經過時間會牽動整個世界。
static func apply(text: String, rules: AweRules) -> void:
	var w := rules.world
	for op in ["+=", "-=", "="]:
		if op in text:
			var p := text.split(op, true, 1)
			var key := p[0].strip_edges()
			var n := _number(p[1].strip_edges())
			if op != "=":
				n = value(key, w) + (n if op == "+=" else -n)
			if key == "money":
				w.player().money = maxi(0, n)
			else:
				var q := key.split(".")
				w.rel(q[1], w.s.player)[q[0]] = clampi(n, -100 if q[0] == "trust" else 0, 100)
			return
	var word := text.get_slice(" ", 0)
	var arg := text.substr(word.length()).strip_edges()
	match word:
		"flag": w.s.flags[arg] = true
		"unflag": w.s.flags.erase(arg)
		"get":
			w.s.items[arg].merge({"holder": w.s.player, "location": "", "hidden": false}, true)
		"lose": w.s.items[arg].merge({"holder": "", "location": w.player().location}, true)
		"give":
			var g := arg.split(" ", false)
			w.s.items[g[0]].holder = g[1]
		"fact":
			var f := _split(arg)
			var error := w.add_fact(f[0], f[1], f[2], "劇情")
			if error != "" and error != "重複的事實":
				push_error("劇情想改動事實，但被拒絕：" + error)
		"believe":
			var b := _split(arg)
			w.s.characters[b[0]].beliefs.append(b[1])
		"remember":
			var m := _split(arg)
			w.remember(m[0], m[1], 8)
		"go": rules.go(w.s.player, arg, true)
		"bring":
			var c: Dictionary = w.s.characters[arg]
			c.location = w.player().location
			c.asleep = false
			c.stay_until = w.s.time + AweRules.STAY
		"wake": w.s.characters[arg].asleep = false
		"wait": rules.advance(int(arg))
		_: push_error("看不懂的效果：" + text)


## 在編輯階段檢查語法與引用，回傳錯誤清單。
static func lint(text: String, w: AweWorld, is_effect: bool, nodes: Dictionary) -> Array:
	var errors := []
	var parts: Array = [text]
	if not is_effect:
		parts = []
		for x in text.split(" or "):
			parts.append_array(Array(x.split(" and ")))
	for raw in parts:
		var a: String = raw.strip_edges()
		while not is_effect and a.begins_with("not "):
			a = a.substr(4).strip_edges()
		if a == "":
			continue
		var op := ""
		for c in (["+=", "-=", "="] if is_effect else COMPARE):
			if c in a and op == "":
				op = c
		if op != "":
			var key := a.split(op, true, 1)[0].strip_edges()
			var q := key.split(".")
			var known: bool = key == "money" or (not is_effect and key in ["day", "time"]) or (
				q.size() == 2 and q[0] in ["trust", "fear"] and w.s.characters.has(q[1]))
			if not known:
				errors.append("不認得的數值「%s」" % key)
			continue
		var word := a.get_slice(" ", 0)
		var arg := a.substr(word.length()).strip_edges()
		var table := ""
		match word:
			"flag", "unflag", "wait": pass
			"has", "get", "lose": table = "items"
			"give":
				table = "items"
				if not w.s.characters.has(arg.get_slice(" ", 1)):
					errors.append("沒有這個角色「%s」" % arg.get_slice(" ", 1))
				arg = arg.get_slice(" ", 0)
			"at", "go": table = "locations"
			"here", "home", "asleep", "bring", "wake": table = "characters"
			"seen":
				if not nodes.has(arg):
					errors.append("沒有這個段落「%s」" % arg)
			"fact":
				if _split(arg).size() < (3 if is_effect else 2):
					errors.append("fact 的欄位不夠：" + a)
			"believe", "remember":
				table = "characters"
				arg = _split(arg)[0]
			_: errors.append("看不懂「%s」" % a)
		if arg == "":
			errors.append("「%s」少了內容" % a)
		elif table != "" and not w.s[table].has(arg):
			errors.append("%s 裡沒有「%s」" % [table, arg])
	return errors
