extends RefCounted
## 開發用：呼叫這台電腦上已登入的 Claude Code（claude -p），使用開發者自己的訂閱額度。
##
## 這個檔在 editor/ 裡，打包時不會進到遊戲。請不要搬出去：Anthropic 不允許第三方產品
## 用 Free、Pro、Max、Ultra 的帳號替使用者轉送請求。給玩家用的版本請接 API 或本地模型。

const TIMEOUT := 180.0
## 關掉所有工具和自訂設定，讓它只負責回答，不會讀寫檔案。
## 移除 API key 的環境變數，否則會改用 API 計費，而不是訂閱額度。
const FLAGS := "-p --output-format json --system-prompt-file system.txt --tools \"\" --strict-mcp-config --safe-mode --no-session-persistence"
const UNIX := "cd \"$1\" && unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN && if [ -n \"$4\" ]; then export CLAUDE_CONFIG_DIR=\"$4\"; fi && exec \"$2\" " + FLAGS + " --model \"$3\" < prompt.txt > out.json 2> err.txt"
const WINDOWS := "@echo off\r\ncd /d \"%AWE_DIR%\"\r\nset \"ANTHROPIC_API_KEY=\"\r\nset \"ANTHROPIC_AUTH_TOKEN=\"\r\nif defined AWE_CONFIG set \"CLAUDE_CONFIG_DIR=%AWE_CONFIG%\"\r\ncall \"%AWE_CLAUDE%\" " + FLAGS + " --model \"%AWE_MODEL%\" < prompt.txt > out.json 2> err.txt\r\n"

static var _n := 0


static func find(custom: String) -> String:
	if custom != "":
		return custom if FileAccess.file_exists(custom) else ""
	var windows := OS.get_name() == "Windows"
	var home := OS.get_environment("USERPROFILE" if windows else "HOME")
	var folders := Array(OS.get_environment("PATH").split(";" if windows else ":", false))
	# macOS 從圖示開啟的 Godot 讀不到終端機的 PATH，所以補上常見位置
	folders.append_array([home + "/.local/bin", home + "/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"])
	for folder in folders:
		for name in (["claude.exe", "claude.cmd"] if windows else ["claude"]):
			var p: String = folder.path_join(name)
			if FileAccess.file_exists(p):
				return p
	return ""


## 回傳格式和 AweProvider._post 相同。
static func ask(e: Dictionary, messages: Array, tree: SceneTree) -> Dictionary:
	var out := {"text": "", "error": "", "fatal": false, "in": 0, "out": 0}
	var exe := find(e.url)
	if exe == "":
		return out.merged({"error": "找不到 Claude Code，請先安裝並登入，或在設定填寫 claude 的完整路徑", "fatal": true}, true)
	if RegEx.create_from_string("^[A-Za-z0-9._\\[\\]-]+$").search(e.model) == null:
		return out.merged({"error": "模型名稱不正確，例如 sonnet、opus、haiku", "fatal": true}, true)
	# 有多個帳號時，每個帳號各有一個設定資料夾。留空就用預設的那個
	var account: String = e.get("account", "")
	if account.begins_with("~"):
		account = OS.get_environment("USERPROFILE" if OS.get_name() == "Windows" else "HOME") + account.substr(1)
	if account != "" and not DirAccess.dir_exists_absolute(account):
		return out.merged({"error": "找不到帳號資料夾：" + account, "fatal": true}, true)
	_n += 1
	var dir := ProjectSettings.globalize_path("user://awe_cli/%d_%d" % [OS.get_process_id(), _n])
	DirAccess.make_dir_recursive_absolute(dir)
	_write(dir + "/system.txt", messages[0].content)
	_write(dir + "/prompt.txt", "\n\n".join(messages.slice(1).map(
		func(m): return m.content if m.role == "user" else "（你上一次的回答）\n" + m.content)))
	var pid := -1
	if OS.get_name() == "Windows":
		_write(dir + "/run.cmd", WINDOWS)
		OS.set_environment("AWE_DIR", dir.replace("/", "\\"))
		OS.set_environment("AWE_CLAUDE", exe.replace("/", "\\"))
		OS.set_environment("AWE_MODEL", e.model)
		OS.set_environment("AWE_CONFIG", account.replace("/", "\\"))
		pid = OS.create_process("cmd.exe", ["/d", "/c", (dir + "/run.cmd").replace("/", "\\")])
	else:
		pid = OS.create_process("/bin/sh", ["-c", UNIX, "awe", dir, exe, e.model, account])
	var began := Time.get_ticks_msec()
	while pid > 0 and OS.is_process_running(pid):
		if Time.get_ticks_msec() - began > TIMEOUT * 1000:
			if OS.get_name() == "Windows":
				OS.execute("taskkill", ["/PID", str(pid), "/T", "/F"])
			else:
				OS.kill(pid)
			_clean(dir)
			return out.merged({"error": "Claude Code 等太久沒有回應", "fatal": true}, true)
		await tree.create_timer(0.1).timeout
	var data = JSON.parse_string(FileAccess.get_file_as_string(dir + "/out.json"))
	var problem := FileAccess.get_file_as_string(dir + "/err.txt").strip_edges().left(200)
	_clean(dir)
	if not data is Dictionary:
		return out.merged({"error": "Claude Code 沒有正常回應" + ("：" + problem if problem != "" else ""), "fatal": true}, true)
	if data.get("is_error", false):
		return out.merged({"error": "Claude Code：" + str(data.get("result", "發生錯誤")).left(200), "fatal": true}, true)
	var usage = data.get("usage")
	if usage is Dictionary:
		out["in"] = int(usage.get("input_tokens", 0)) + int(usage.get("cache_read_input_tokens", 0)) + int(usage.get("cache_creation_input_tokens", 0))
		out["out"] = int(usage.get("output_tokens", 0))
	out.text = str(data.get("result", ""))
	return out


static func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(text)


## 提示詞裡有劇情和玩家輸入，用完就刪。
static func _clean(dir: String) -> void:
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir + "/" + f)
	DirAccess.remove_absolute(dir)
