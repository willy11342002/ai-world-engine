class_name AweSettings
extends RefCounted
## 模型設定分兩層：開發者決定開放什麼（game.json），玩家在範圍內自己選。
## 開發者沒設定時，三種模式都開放，預設不接模型。

const PATH := "user://awe_settings.cfg"
const MODES := ["none", "local", "remote"]
const CLI := "res://addons/ai_world_engine/editor/claude_cli.gd"  ## 只在編輯器裡存在
const MODE_NAMES := {"cli": "開發用：Claude Code 月費方案（完整自由行動）", "none": "不接模型（分支劇情）", "local": "本地小模型（加上自由對話）", "remote": "遠端大模型（完整自由行動）"}

var allowed: Array = MODES.duplicate()
var locked := false
var mode := "none"
var text_speed := 40.0
var endpoints := {
	"local": {"url": "http://localhost:11434/v1", "model": "", "key": ""},
	"remote": {"url": "", "model": "", "key": ""},
	"cli": {"url": "", "model": "sonnet", "key": "", "account": ""},
}
var path := PATH


func setup(dev: Dictionary) -> void:
	allowed = MODES.filter(func(m): return m in dev.get("modes", MODES))
	if allowed.is_empty():
		allowed = ["none"]
	if OS.has_feature("editor") and ResourceLoader.exists(CLI):
		allowed.append("cli")  # 開發者自己試玩用，不受遊戲設定限制，也不會出現在打包後的遊戲
	locked = dev.get("locked", false)
	mode = dev.get("default", "none")
	for m in endpoints:
		for k in ["url", "model"]:
			if dev.get(m, {}).get(k, "") != "":
				endpoints[m][k] = dev[m][k]
	_load()
	if not mode in allowed:
		mode = allowed[0]


## 存在玩家自己的電腦。加密只能避免被隨手看到，不能防有心人，所以介面上也要提醒。
static func _secret() -> String:
	var id := OS.get_unique_id() if not OS.has_feature("web") else ""
	return "awe:" + (id if id != "" else "local")


func _load() -> void:
	var f := ConfigFile.new()
	if f.load_encrypted_pass(path, _secret()) != OK:
		return
	text_speed = f.get_value("ui", "text_speed", text_speed)
	if not locked:
		mode = f.get_value("llm", "mode", mode)
	for m in endpoints:
		endpoints[m].key = f.get_value(m, "key", "")
		if endpoints[m].has("account"):
			endpoints[m].account = f.get_value(m, "account", "")
		if not locked:
			for k in ["url", "model"]:
				var v: String = f.get_value(m, k, "")
				if v != "":
					endpoints[m][k] = v


func save() -> Error:
	var f := ConfigFile.new()
	f.set_value("ui", "text_speed", text_speed)
	f.set_value("llm", "mode", mode)
	for m in endpoints:
		for k in endpoints[m]:
			f.set_value(m, k, endpoints[m][k])
	return f.save_encrypted_pass(path, _secret())


func endpoint() -> Dictionary:
	return endpoints.get(mode, {})


## 回傳空字串代表可以使用。
func problem() -> String:
	if mode == "none" or mode == "cli":
		return ""
	var e := endpoint()
	if e.url == "" or e.model == "":
		return "請填寫模型網址和模型名稱"
	if e.url.begins_with("https://"):
		return ""
	if not e.url.begins_with("http://"):
		return "網址要以 http:// 或 https:// 開頭"
	var host: String = e.url.trim_prefix("http://").get_slice("/", 0).get_slice(":", 0)
	if host in ["localhost", "127.0.0.1"]:
		return ""
	return "" if e.key == "" else "這個網址沒有加密，不能用來傳送 API key，請改用 https"
