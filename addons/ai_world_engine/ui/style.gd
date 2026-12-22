class_name AweStyle
extends RefCounted
## 介面配色與主題。遊戲可以在 game.json 的 colors 換色。

static var ink := Color("f4ecdc")
static var panel := Color("1d2420")
static var accent := Color("e2a33b")
static var muted := Color("b9b3a2")


static func setup(colors: Dictionary) -> void:
	ink = Color(colors.get("ink", "f4ecdc"))
	panel = Color(colors.get("panel", "1d2420"))
	accent = Color(colors.get("accent", "e2a33b"))
	muted = Color(colors.get("muted", "b9b3a2"))


static func box(color: Color, pad := 16, radius := 4) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = color
	b.set_corner_radius_all(radius)
	b.content_margin_left = pad
	b.content_margin_right = pad
	b.content_margin_top = pad * 0.6
	b.content_margin_bottom = pad * 0.6
	return b


static func theme() -> Theme:
	var t := Theme.new()
	t.default_font = load("res://addons/ai_world_engine/fonts/NotoSansTC-Subset.otf")
	t.default_font_size = 22
	var focus := box(Color.TRANSPARENT)
	focus.border_color = accent
	focus.set_border_width_all(3)
	for type in ["Button", "OptionButton"]:
		t.set_stylebox("normal", type, box(Color(panel.lightened(0.09), 0.95)))
		t.set_stylebox("hover", type, box(Color(accent.darkened(0.35), 0.98)))
		t.set_stylebox("pressed", type, box(accent.darkened(0.5)))
		t.set_stylebox("disabled", type, box(Color(panel.lightened(0.04), 0.6)))
		t.set_stylebox("focus", type, focus)
		t.set_color("font_color", type, ink)
		t.set_color("font_hover_color", type, Color.WHITE)
		t.set_color("font_focus_color", type, ink)
		t.set_color("font_disabled_color", type, Color(muted, 0.5))
	t.set_stylebox("normal", "LineEdit", box(panel.darkened(0.35), 14))
	t.set_stylebox("focus", "LineEdit", focus)
	t.set_color("font_color", "LineEdit", ink)
	t.set_color("font_placeholder_color", "LineEdit", Color(muted, 0.75))
	t.set_color("font_color", "Label", ink)
	t.set_stylebox("panel", "PanelContainer", box(Color(panel, 0.94), 24))
	t.set_stylebox("panel", "PopupMenu", box(panel.lightened(0.05), 12))
	t.set_color("font_color", "PopupMenu", ink)
	t.set_constant("separation", "VBoxContainer", 10)
	t.set_constant("separation", "HBoxContainer", 10)
	return t


static func button(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 48
	b.pressed.connect(action)
	return b


static func label(text: String, size := 22, color := ink) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l
