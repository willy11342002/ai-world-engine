@tool
extends EditorPlugin
## 編輯器工具：檢查內容、打包獨立遊戲。這個資料夾不會進到玩家的遊戲裡。

const CHECK := "AI World Engine：檢查遊戲內容"
const PACK := "AI World Engine：打包獨立遊戲"


func _enter_tree() -> void:
	add_tool_menu_item(CHECK, _check)
	add_tool_menu_item(PACK, _pack)


func _exit_tree() -> void:
	remove_tool_menu_item(CHECK)
	remove_tool_menu_item(PACK)


func _check() -> bool:
	var engine := AweEngine.new()
	var errors := engine.open(ProjectSettings.get_setting("ai_world_engine/game_dir", "res://game"))
	engine.free()
	_show("內容沒有問題。" if errors.is_empty() else "找到 %d 個問題：\n\n%s" % [errors.size(), "\n".join(errors)])
	return errors.is_empty()


func _pack() -> void:
	if not _check():
		return
	var presets := ConfigFile.new()
	if presets.load("res://export_presets.cfg") != OK:
		_show("還沒有匯出設定。請先到「專案 > 匯出」新增平台。")
		return
	var done := []
	for section in presets.get_sections():
		if section.count(".") != 1:
			continue
		var name: String = presets.get_value(section, "name")
		var out: String = presets.get_value(section, "export_path", "")
		if out == "":
			continue
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://" + out).get_base_dir())
		var log := []
		var code := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--export-release", name], log, true)
		done.append("%s：%s" % [name, "完成，在 " + out if code == 0 else "失敗，請看「專案 > 匯出」的錯誤訊息"])
	_show("\n".join(done))


func _show(text: String) -> void:
	var d := AcceptDialog.new()
	d.title = "AI World Engine"
	d.dialog_text = text
	d.visibility_changed.connect(func(): if not d.visible: d.queue_free())
	EditorInterface.popup_dialog_centered(d)
