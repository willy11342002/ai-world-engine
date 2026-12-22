extends Control
## 通用的遊戲畫面：標題、對話、選項、自由輸入、存讀檔、設定。
## 只透過 AweEngine 的公開方法和世界互動，想換掉整套畫面時，引擎不用改。

var engine := AweEngine.new()
var _beats: Array = []
var _shown := ""
var _log: Array[String] = []
var _state := "title"  ## title / line / options / waiting / end
var _overlay: Control
var _typing: Tween

var _bg: TextureRect
var _bg_old: TextureRect
var _cast: Control
var _hud: Control
var _clock: Label
var _box: PanelContainer
var _name: Label
var _text: RichTextLabel
var _more: Label
var _options: VBoxContainer
var _scroll: ScrollContainer
var _talk: HBoxContainer
var _target: OptionButton
var _input: LineEdit
var _hint: Button
var _retry: Button
var _title: Control


func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE  # 否則滑鼠點擊會被這層吃掉，無法繼續對話
	add_child(engine)
	var errors := engine.open(ProjectSettings.get_setting("ai_world_engine/game_dir", "res://game"))
	AweStyle.setup(engine.config.get("colors", {}))
	theme = AweStyle.theme()
	_build()
	if errors:
		_popup("遊戲內容有誤", "\n".join(errors), false)
		return
	engine.new_game()
	_show_title()


# ================= 版面 =================
func _rect(node: Control, l: float, t: float, r: float, b: float, parent: Control = self) -> Control:
	node.anchor_left = l
	node.anchor_top = t
	node.anchor_right = r
	node.anchor_bottom = b
	node.offset_left = 0
	node.offset_top = 0
	node.offset_right = 0
	node.offset_bottom = 0
	parent.add_child(node)
	return node


func _picture() -> TextureRect:
	var p := TextureRect.new()
	p.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	p.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	p.mouse_filter = MOUSE_FILTER_IGNORE
	return p


func _build() -> void:
	var back := ColorRect.new()
	back.color = AweStyle.panel
	back.mouse_filter = MOUSE_FILTER_IGNORE
	_rect(back, 0, 0, 1, 1)
	_bg_old = _rect(_picture(), 0, 0, 1, 1)
	_bg = _rect(_picture(), 0, 0, 1, 1)
	_cast = _rect(Control.new(), 0, 0, 1, 1)
	_cast.mouse_filter = MOUSE_FILTER_IGNORE

	_hud = _rect(Control.new(), 0, 0, 1, 1)
	_hud.mouse_filter = MOUSE_FILTER_IGNORE
	var top := _rect(PanelContainer.new(), 0, 0, 1, 0, _hud)
	top.add_theme_stylebox_override("panel", AweStyle.box(Color(AweStyle.panel, 0.82), 16, 0))
	var row := HBoxContainer.new()
	top.add_child(row)
	_clock = AweStyle.label("", 20)
	_clock.autowrap_mode = TextServer.AUTOWRAP_OFF
	_clock.size_flags_horizontal = SIZE_EXPAND_FILL
	_clock.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_clock)
	_retry = AweStyle.button("重新連接模型", _on_retry)
	row.add_child(_retry)
	row.add_child(AweStyle.button("紀錄", _show_log))
	row.add_child(AweStyle.button("選單", _show_menu))

	_box = _rect(PanelContainer.new(), 0.04, 0.70, 0.96, 0.97, _hud)
	_box.mouse_filter = MOUSE_FILTER_IGNORE
	var col := VBoxContainer.new()
	col.mouse_filter = MOUSE_FILTER_IGNORE
	_box.add_child(col)
	_name = AweStyle.label("", 22, AweStyle.accent)
	col.add_child(_name)
	_text = RichTextLabel.new()
	_text.size_flags_vertical = SIZE_EXPAND_FILL
	_text.mouse_filter = MOUSE_FILTER_PASS
	_text.add_theme_font_size_override("normal_font_size", 25)
	_text.add_theme_color_override("default_color", AweStyle.ink)
	_text.add_theme_constant_override("line_separation", 6)
	col.add_child(_text)
	_more = AweStyle.label("▼", 18, AweStyle.accent)
	_more.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_more.mouse_filter = MOUSE_FILTER_IGNORE
	_rect(_more, 0.9, 0.925, 0.945, 0.965, _hud)

	_scroll = _rect(ScrollContainer.new(), 0.52, 0.11, 0.96, 0.675, _hud)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_options = VBoxContainer.new()
	_options.size_flags_horizontal = SIZE_EXPAND_FILL
	_options.size_flags_vertical = SIZE_EXPAND_FILL
	_options.alignment = BoxContainer.ALIGNMENT_END
	_options.add_theme_constant_override("separation", 6)
	_scroll.add_child(_options)

	_talk = HBoxContainer.new()
	_rect(_talk, 0.04, 0.615, 0.96, 0.68, _hud)
	_target = OptionButton.new()
	_talk.add_child(_target)
	_input = LineEdit.new()
	_input.size_flags_horizontal = SIZE_EXPAND_FILL
	_input.max_length = 500
	_input.text_submitted.connect(func(_t): _send())
	_talk.add_child(_input)
	_talk.add_child(AweStyle.button("送出", _send))
	_hint = AweStyle.button("提示", _ask_hint)
	_talk.add_child(_hint)
	_hud.hide()


# ================= 畫面更新 =================
func _art(kind: String, id: String) -> Texture2D:
	var p := engine.art(kind, id)
	return load(p) if p != "" else null


func _refresh(speaker := "") -> void:
	var w := engine.world
	var here: Dictionary = w.s.locations[w.player().location]
	_clock.text = "%s　%s　現金 %d 元" % [w.clock(), here.name, w.player().money]
	_retry.visible = engine.suspended
	var tex := _art("bg", engine.background())
	if tex != _bg.texture:
		_bg_old.texture = _bg.texture
		_bg.texture = tex
		_bg.modulate.a = 0
		create_tween().tween_property(_bg, "modulate:a", 1.0, 0.35)
	# 深夜與傍晚的光線
	var h := int(w.s.time) / 60 % 24
	var tint := Color.WHITE
	if h >= 19 or h < 6:
		tint = Color(0.62, 0.66, 0.82)
	elif h >= 17:
		tint = Color(1.0, 0.86, 0.74)
	_bg.self_modulate = tint
	for c in _cast.get_children():
		c.queue_free()
	var people: Array = w.present(here.id, w.s.player).filter(func(c): return _art("chars", c.id) != null)
	if speaker != "" and speaker != w.s.player and not people.any(func(c): return c.id == speaker) \
			and w.s.characters[speaker].location == here.id and _art("chars", speaker):
		people.append(w.s.characters[speaker])
	people = people.slice(0, 3)
	for i in people.size():
		var p := _picture()
		p.texture = _art("chars", people[i].id)
		p.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		var x := 0.05 + i * 0.24
		_rect(p, x, 0.12, x + 0.34, 0.74, _cast)
		p.modulate = tint.lerp(Color.WHITE, 0.6)
		if speaker != "" and speaker != people[i].id:
			p.modulate = p.modulate.darkened(0.4)


func _show_line(b: Dictionary) -> void:
	_state = "line"
	_clear_options()
	_refresh(b.speaker)
	_name.text = b.name
	_name.visible = b.name != ""
	_text.text = b.text if b.speaker == "" else "「%s」" % b.text
	_shown = (b.name + "：" if b.name != "" else "") + _text.text
	_log.append(_shown)
	if _log.size() > 300:
		_log.pop_front()
	_more.hide()
	if _typing:
		_typing.kill()
	_text.visible_ratio = 0
	_text.scroll_to_line(0)
	_typing = create_tween()
	_typing.tween_property(_text, "visible_ratio", 1.0, _text.text.length() / maxf(engine.settings.text_speed, 1.0))
	_typing.tween_callback(_more.show)


func _clear_options() -> void:
	for c in _options.get_children():
		_options.remove_child(c)
		c.queue_free()
	_scroll.hide()
	_talk.hide()


func _show_options(options: Array, pick: Callable) -> void:
	_state = "options"
	_clear_options()
	_refresh()
	if _typing:
		_typing.kill()  # 不然打字動畫結束時，又會把 ▼ 叫出來
	_text.visible_ratio = 1.0
	_more.hide()
	for i in options.size():
		var b := AweStyle.button("%d　%s" % [i + 1, options[i].label.replace("(略)", "").strip_edges()], func(): pick.call(i))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size.y = 40 if options.size() > 5 else 48
		b.add_theme_font_size_override("font_size", 20 if options.size() > 5 else 22)
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_options.add_child(b)
	_scroll.show()
	var talk := engine.can_talk()
	var people := engine.world.present(engine.world.player().location, engine.world.s.player).filter(func(c): return not c.asleep)
	if engine.mode() == "local" and people.is_empty():
		talk = false
	_talk.visible = talk
	_scroll.anchor_bottom = 0.60 if talk else 0.675
	if talk:
		_hint.visible = engine.mode() == "remote"
		_target.visible = engine.mode() == "local"
		_target.clear()
		for c in people:
			_target.add_item("對" + c.name)
			_target.set_item_metadata(_target.item_count - 1, c.id)
		_input.placeholder_text = "直接打字，想做什麼都可以" if engine.mode() == "remote" else "說點什麼"
	elif options:
		_options.get_child(0).grab_focus.call_deferred()


# ================= 流程 =================
func _advance() -> void:
	if _beats:
		_show_line(_beats.pop_front())
		return
	var b := engine.next()
	match b.type:
		"line": _show_line(b)
		"choices": _show_options(b.options, func(i):
			engine.choose(i)
			_advance())
		"hub":
			engine.save_game("auto")
			_show_options(b.options, func(i):
				_beats = engine.act(i)
				_advance())
		"end": _show_end()


func _unhandled_input(e: InputEvent) -> void:
	if _overlay:
		if e.is_action_pressed("ui_cancel"):
			_close()
		return
	if _state == "title":
		return
	if e.is_action_pressed("ui_cancel"):
		_show_menu()
	elif _state == "line" and (e.is_action_pressed("ui_accept") or (e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT)):
		get_viewport().set_input_as_handled()
		if _text.visible_ratio < 1.0:
			_typing.kill()
			_text.visible_ratio = 1.0
			_more.show()
		else:
			_advance()
	elif _state == "options" and e is InputEventKey and e.pressed and not e.echo:
		var n: int = e.keycode - KEY_1
		if n >= 0 and n < mini(9, _options.get_child_count()):
			get_viewport().set_input_as_handled()
			_options.get_child(n).pressed.emit()


func _wait_model(action: Callable) -> void:
	_state = "waiting"
	_clear_options()
	_name.hide()
	_text.text = "……"
	_text.visible_ratio = 1.0
	var session: int = engine._session
	var beats: Array = await action.call()
	if session != engine._session:
		return
	_beats = beats
	_advance()


func _send() -> void:
	var t := _input.text.strip_edges()
	if t == "" or _state != "options":
		return
	_input.clear()
	var who: String = _target.get_selected_metadata() if _target.visible and _target.selected >= 0 else ""
	_wait_model(func(): return await engine.say(t, who))


func _ask_hint() -> void:
	if _state == "options":
		_wait_model(engine.hint)


func _on_retry() -> void:
	engine.retry_model()
	_after_settings()


## 設定改變後，重新顯示目前的選項。
func _after_settings() -> void:
	if _state == "options":
		_advance()
	elif _state != "title":
		_retry.visible = engine.suspended


# ================= 標題、選單、結束 =================
func _show_title() -> void:
	_state = "title"
	_beats = []
	_hud.hide()
	for c in _cast.get_children():
		c.queue_free()
	_bg.self_modulate = Color.WHITE
	_bg.texture = _art("bg", engine.config.get("title_bg", ""))
	if _title:
		_title.queue_free()
	_title = _rect(PanelContainer.new(), 0, 0, 0.42, 1)
	_title.add_theme_stylebox_override("panel", AweStyle.box(Color(AweStyle.panel, 0.9), 48, 0))
	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	_title.add_child(col)
	col.add_child(AweStyle.label(engine.config.get("title", "未命名"), 60))
	var sub := AweStyle.label(engine.config.get("subtitle", ""), 22, AweStyle.muted)
	sub.custom_minimum_size.y = 90
	col.add_child(sub)
	if not engine.read_save("auto").is_empty():
		col.add_child(AweStyle.button("繼續", _load_slot.bind("auto")))
	col.add_child(AweStyle.button("新遊戲", _ask_name))
	col.add_child(AweStyle.button("讀取存檔", _show_slots.bind(false)))
	col.add_child(AweStyle.button("設定", _show_settings))
	col.add_child(AweStyle.button("授權聲明", _show_licenses))
	if not OS.has_feature("web"):
		col.add_child(AweStyle.button("離開", get_tree().quit))
	(col.get_child(2) as Button).grab_focus.call_deferred()


func _ask_name() -> void:
	var col := _open("怎麼稱呼你？")
	var edit := LineEdit.new()
	edit.placeholder_text = engine.world.player().name
	edit.max_length = 12
	col.add_child(edit)
	var go := func(_t = ""):
		engine.new_game(edit.text)
		_log.clear()
		_close()
		_enter_game()
	edit.text_submitted.connect(go)
	col.add_child(AweStyle.button("開始", go))
	edit.grab_focus.call_deferred()


func _enter_game() -> void:
	if _title:
		_title.queue_free()
		_title = null
	_beats = []
	_input.clear()
	_hud.show()
	_advance()


func _load_slot(slot: String) -> void:
	if engine.load_game(slot):
		_close()
		_enter_game()


func _show_end() -> void:
	_state = "end"
	_clear_options()
	_refresh()
	var col := _open(engine.config.get("end_title", "本章結束"), false)
	col.add_child(AweStyle.label(engine.config.get("end_text", "")))
	if engine.mode() != "none":
		col.add_child(AweStyle.button("繼續自由遊玩", func():
			engine.world.s.story.ended = false
			_close()
			_advance()))
	col.add_child(AweStyle.button("回到標題", func():
		_close()
		_show_title()))


func _open(title: String, closable := true) -> VBoxContainer:
	_close()
	_overlay = _rect(ColorRect.new(), 0, 0, 1, 1)
	_overlay.color = Color(0, 0, 0, 0.6)
	var p := _rect(PanelContainer.new(), 0.2, 0.08, 0.8, 0.92, _overlay)
	p.add_theme_stylebox_override("panel", AweStyle.box(AweStyle.panel, 32))
	var outer := VBoxContainer.new()
	p.add_child(outer)
	outer.add_child(AweStyle.label(title, 30, AweStyle.accent))
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	outer.add_child(scroll)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(col)
	if closable:
		outer.add_child(AweStyle.button("關閉", _close))
	return col


func _close() -> void:
	if _overlay:
		_overlay.queue_free()
		_overlay = null


func _popup(title: String, text: String, closable := true) -> void:
	_open(title, closable).add_child(AweStyle.label(text))


func _show_menu() -> void:
	if _state == "end":
		return
	var col := _open("選單")
	if _state != "waiting":
		col.add_child(AweStyle.button("存檔", _show_slots.bind(true)))
	col.add_child(AweStyle.button("讀取存檔", _show_slots.bind(false)))
	col.add_child(AweStyle.button("設定", _show_settings))
	if engine.settings.mode != "none":
		col.add_child(AweStyle.button("回報不當內容", _show_report))
	col.add_child(AweStyle.button("回到標題", func():
		engine.new_game()
		_close()
		_show_title()))


func _show_log() -> void:
	var col := _open("對話紀錄")
	for t in _log.slice(-80):
		col.add_child(AweStyle.label(t, 20))
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(col):
		(col.get_parent() as ScrollContainer).scroll_vertical = 1000000


func _show_slots(saving: bool) -> void:
	var col := _open("存檔" if saving else "讀取存檔")
	for slot in (["1", "2", "3"] if saving else ["auto", "1", "2", "3"]):
		var d := engine.read_save(slot)
		var text := "%s　%s" % ["自動存檔" if slot == "auto" else "欄位 " + slot, d.get("label", "空的")]
		var b := AweStyle.button(text, func():
			if saving:
				var code := engine.save_game(slot)
				_popup("存檔", "已存到欄位 %s。" % slot if code == OK else "存檔失敗（%s）。" % error_string(code))
			else:
				_log.clear()
				_load_slot(slot))
		b.disabled = not saving and d.is_empty()
		col.add_child(b)


func _show_settings() -> void:
	var s := engine.settings
	var col := _open("設定")
	col.add_child(AweStyle.label("文字速度", 20, AweStyle.muted))
	var speed := HSlider.new()
	speed.min_value = 15
	speed.max_value = 150
	speed.value = s.text_speed
	speed.custom_minimum_size.y = 32
	speed.value_changed.connect(func(v):
		s.text_speed = v
		s.save())
	col.add_child(speed)
	if s.locked or s.allowed.size() == 1:
		col.add_child(AweStyle.label("模型模式：%s（由遊戲設定）" % AweSettings.MODE_NAMES[s.mode], 20, AweStyle.muted))
		if s.mode == "none":
			return
	else:
		col.add_child(AweStyle.label("模型模式", 20, AweStyle.muted))
		for m in s.allowed:
			var b := AweStyle.button(("● " if m == s.mode else "○ ") + AweSettings.MODE_NAMES[m], func():
				s.mode = m
				s.save()
				engine.retry_model()
				_show_settings()
				_after_settings())
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.disabled = engine.thinking
			col.add_child(b)
	if s.mode == "none":
		col.add_child(AweStyle.label("不需要網路，也不需要任何設定，就能玩完整的分支劇情。", 18, AweStyle.muted))
		return
	col.add_child(AweStyle.label({
		"local": "需要先在電腦上安裝並啟動 Ollama 或 LM Studio 之類的程式。內容不會離開你的電腦。",
		"cli": "只在 Godot 編輯器裡出現，不會進到打包後的遊戲。使用這台電腦上已登入的 Claude Code 和你的訂閱額度，不用填 API key。每回合要呼叫好幾次，會比 API 慢。",
		"remote": "你輸入的內容會傳到下面這個服務，費用依該服務計算。API key 只存在這台電腦，請不要在公用電腦上填寫。",
	}[s.mode], 18, AweStyle.muted))
	var e: Dictionary = s.endpoint()
	var status := AweStyle.label(s.problem(), 20, AweStyle.accent)
	for k in [["url", "模型網址，例如 https://…/v1"], ["model", "模型名稱"], ["key", "API key（本機模型通常不用填）"], ["account", ""]]:
		if not e.has(k[0]):
			continue
		if (s.locked and k[0] != "key") or (s.mode == "cli" and k[0] == "key"):
			continue
		var edit := LineEdit.new()
		edit.placeholder_text = k[1]
		if s.mode == "cli":
			edit.placeholder_text = {"url": "claude 的完整路徑，留空會自動尋找", "model": "sonnet、opus 或 haiku", "account": "帳號資料夾，留空用預設帳號，例如 ~/.claude-work"}[k[0]]
		edit.text = e[k[0]]
		edit.secret = k[0] == "key"
		edit.editable = not engine.thinking
		edit.text_changed.connect(func(t):
			e[k[0]] = t.strip_edges()
			s.save()
			status.text = s.problem())
		col.add_child(edit)
	col.add_child(AweStyle.button("測試連線", func():
		if engine.thinking:
			return
		status.text = "連線中……"
		var r: Dictionary = await engine.llm.ask("test", "只輸出 JSON。", "請回傳 {\"ok\": true}")
		if is_instance_valid(status):
			status.text = "連線成功，可以開始玩。" if r.ok else r.error
		if r.ok:
			engine.retry_model()
			_after_settings()))
	col.add_child(status)


func _show_report() -> void:
	var col := _open("回報不當內容")
	col.add_child(AweStyle.label("會把目前畫面上的文字和你的上一句輸入存成檔案，不會自動送出。也可以直接用 Steam 的檢舉功能。", 20))
	col.add_child(AweStyle.label(_shown, 20, AweStyle.muted))
	var why := LineEdit.new()
	why.placeholder_text = "哪裡有問題？"
	why.max_length = 300
	col.add_child(why)
	col.add_child(AweStyle.button("存成檔案", func():
		var path := engine.save_report(_shown, why.text)
		var contact: String = engine.config.get("contact", "")
		_popup("回報不當內容", "沒有存成功。" if path == "" else "已存到：\n%s%s" % [path, "\n\n請寄到：" + contact if contact != "" else ""])))


func _show_licenses() -> void:
	var t := "【%s】\n%s\n\n" % [engine.config.get("title", ""), engine.config.get("credits", "")]
	t += "【AI World Engine】\n" + FileAccess.get_file_as_string("res://addons/ai_world_engine/LICENSE.txt")
	t += "\n\n【Noto Sans CJK】\n" + FileAccess.get_file_as_string("res://addons/ai_world_engine/fonts/OFL.txt")
	t += "\n\n【Godot Engine】\n" + Engine.get_license_text()
	var col := _open("授權聲明")
	col.add_child(AweStyle.label(t, 16, AweStyle.muted))
