extends SceneTree
## godot --headless --path . -s tests/run_tests.gd
## 全部使用假的模型，不需要網路。

const SECRET := "機密代號七七"
var _fails := 0
var _count := 0


class FakeModel extends RefCounted:
	var handlers := {}
	var prompts := []

	func ask(role: String, _system: String, user: String) -> Dictionary:
		prompts.append([role, user])
		var out = handlers[role].call(user) if handlers.has(role) else {}
		if out is String:
			return {"ok": false, "data": {}, "error": out}
		return {"ok": true, "data": out, "error": ""}


## 執行中的任何腳本錯誤都算測試失敗。
class ErrorCounter extends Logger:
	var count := 0

	func _log_error(_f, _file, _line, _code, _why, _editor, type, _trace) -> void:
		if type != ERROR_TYPE_WARNING:
			count += 1


var _errors := ErrorCounter.new()


func _init() -> void:
	OS.add_logger(_errors)
	_run.call_deferred()


func _run() -> void:
	for m in get_script().get_script_method_list():
		if m.name.begins_with("test_"):
			var before := _fails
			var errors := _errors.count
			await call(m.name)
			if _errors.count > errors:
				_fails += 1
			print("%s %s" % ["通過" if _fails == before else "失敗", m.name])
	print("%d 項檢查，%d 項失敗" % [_count, _fails])
	quit(1 if _fails else 0)


func ok(value: bool, what: String) -> void:
	_count += 1
	if not value:
		_fails += 1
		printerr("  ✗ " + what)


func make(handlers := {}, mode := "remote") -> AweEngine:
	var e := AweEngine.new()
	e.settings.path = "user://test_settings.cfg"
	DirAccess.remove_absolute(e.settings.path)
	e.save_dir = "user://test_saves"
	e.llm = FakeModel.new()
	e.llm.handlers = handlers
	var errors := e.open("res://demo")
	ok(errors.is_empty(), "示範內容沒有錯誤：%s" % [errors])
	e.new_game()
	e.settings.mode = mode
	e.world.s.seed = 7
	for c in e.world.s.characters.values():
		c.attention = 0.0
	return e


func skip_to_hub(e: AweEngine) -> void:
	for i in 100:
		var b := e.next()
		if b.type == "hub":
			return
		if b.type == "choices":
			e.choose(0)


func texts(beats: Array) -> String:
	return "\n".join(beats.map(func(b): return b.text))


func npc_view(e: AweEngine, cid: String) -> String:
	return AweContext.npc(e.world, cid, {})


# ---------- 資訊隔離 ----------
func test_private_things_never_reach_npc() -> void:
	var e := make({"parse": func(_t): return {"speech": "今天很冷", "speech_target": "阿梅", "inner": SECRET, "concealed_action": "把%s塞進口袋" % SECRET}})
	skip_to_hub(e)
	e.world.s.characters.mei.attention = 1.0
	await e.say("原始輸入 " + SECRET)
	var npc: Array = e.llm.prompts.filter(func(p): return p[0] == "npc")
	ok(npc.size() == 1 and "今天很冷" in npc[0][1], "在場的人聽得到說出口的話")
	ok("遮掩什麼" in npc[0][1], "察覺異狀，但不知道內容")
	ok(not SECRET in npc[0][1] and not SECRET in npc_view(e, "ren"), "秘密沒有外洩")
	e.free()


func test_unseen_action_reaches_no_one() -> void:
	var e := make({"parse": func(_t): return {"visible_action": "燒掉" + SECRET}})
	skip_to_hub(e)
	e.world.s.characters.mei.location = ""
	await e.say("x")
	ok(not SECRET in npc_view(e, "mei") and not SECRET in npc_view(e, "ren"), "沒有目擊者就沒人知道")
	e.free()


func test_secret_choice_in_story_stays_secret() -> void:
	var e := make({}, "none")
	skip_to_hub(e)
	e.act(0 if e.hub_options()[0].kind == "move" else 1)
	while e.next().type != "hub":
		pass
	e.act(0)  # 問躲雨的學生
	while e.next().type != "choices":
		pass
	e.choose(1)
	ok(not "趁他低頭" in npc_view(e, "ren"), "劇情裡偷偷做的事，NPC 不會記得")
	ok("我可以解釋" in npc_view(e, "ren"), "寫好的台詞，NPC 自己記得")
	e.free()


func test_through_wall_and_whisper() -> void:
	var e := make()
	var w := e.world
	e.rules.emit("player", "shop", {"speech": SECRET, "targets": ["mei"]})
	ok("說話聲" in npc_view(e, "ren") and not SECRET in npc_view(e, "ren"), "隔牆只聽到有人說話")
	w.s.characters.ren.location = "shop"
	e.rules.emit("player", "shop", {"speech": "耳語內容", "targets": ["mei"], "volume": "whisper"})
	ok("耳語內容" in npc_view(e, "mei") and not "耳語內容" in npc_view(e, "ren"), "耳語只有對象聽得到")
	e.free()


func test_npc_thoughts_stay_private() -> void:
	var e := make({"parse": func(_t): return {"speech": "嗨", "speech_target": "阿梅"},
		"npc": func(_t): return {"speech": "嗯", "inner": SECRET, "memory": SECRET, "concealed_action": SECRET}})
	skip_to_hub(e)
	var beats := await e.say("嗨")
	ok(not SECRET in texts(beats), "玩家看不到 NPC 的想法")
	ok(e.llm.prompts.all(func(p): return p[0] != "narrator" or not SECRET in p[1]), "旁白也不知道")
	e.free()


# ---------- 記憶與事實 ----------
func test_identity_survives_100_turns() -> void:
	var e := make({"parse": func(_t): return {"speech": "聊天", "speech_target": "阿梅", "minutes": 1}})
	skip_to_hub(e)
	for i in 100:
		await e.say("聊天")
	ok(e.world.s.turn >= 100, "玩滿 100 回合")
	ok("玩家是你請的店員" in npc_view(e, "mei"), "NPC 還記得玩家是誰")
	ok(npc_view(e, "mei").length() < 6000, "輸入不會無限變長")
	e.free()


func test_old_memory_is_recalled() -> void:
	var e := make()
	e.rules.emit("player", "shop", {"speech": "鋼琴的鑰匙給你保管", "targets": ["mei"]})
	for i in 60:
		e.world.s.turn += 1
		e.rules.emit("player", "shop", {"speech": "今天吃什麼", "targets": ["mei"]})
	var ev := e.rules.emit("player", "shop", {"speech": "鋼琴的鑰匙呢", "targets": ["mei"]})
	ok("鋼琴的鑰匙給你保管" in AweContext.npc(e.world, "mei", {ev.id: true}), "很久以前的相關記憶會被想起")
	e.free()


func test_lies_and_locked_facts() -> void:
	var e := make({"parse": func(_t): return {"speech": "?", "speech_target": "阿梅"},
		"npc": func(_t): return {"speech": "便條是我自己寫的"},
		"narrator": func(_t): return {"text": "屋裡很安靜。"},
		"audit": func(_t): return {"facts": [{"subject": "便條", "relation": "作者", "object": "小任"}]}})
	skip_to_hub(e)
	await e.say("?")
	ok(e.world.has_fact("便條", "作者", "阿梅的老朋友") and not e.world.has_fact("便條", "作者", "小任"), "謊話和模型都改不了鎖定的事實")
	ok(e.world.s.claims[-1].text == "便條是我自己寫的", "謊話只記成宣稱")
	e.free()


func test_no_pushing_upstairs() -> void:
	for answer in [{"speech": "這要問上面的人"}, {"speech": "我不能決定", "defer_to": "神秘董事長"},
			{"speech": "董事長說了算", "mentions": [{"name": "董事長", "kind": "person", "higher_authority": true}]}]:
		var e := make({"parse": func(_t): return {"speech": "誰能決定", "speech_target": "阿梅"}, "npc": func(_t): return answer})
		skip_to_hub(e)
		var beats := await e.say("?")
		ok(e.world.s.characters.size() == 3 and not answer.speech in texts(beats), "擋下「%s」" % answer.speech)
		e.free()


func test_claimed_items_do_not_exist() -> void:
	var e := make({"parse": func(_t): return {"visible_action": "掏出槍", "needs_items": ["槍"], "ops": [{"kind": "pay", "target": "阿梅", "amount": 9999}]}})
	skip_to_hub(e)
	await e.say("掏槍")
	ok(not "掏出槍" in npc_view(e, "mei") and e.world.player().money == 300, "不能靠宣稱得到東西")
	e.free()


func test_bad_model_output_is_harmless() -> void:
	var junk := {"speech": 5, "ops": "壞掉", "needs_items": {"a": 1}, "trust_delta": "很多", "beliefs": [[], 3], "mentions": [1], "minutes": -9, "inner": null}
	var e := make({"parse": func(_t): return junk, "npc": func(_t): return junk, "narrator": func(_t): return junk, "audit": func(_t): return junk})
	skip_to_hub(e)
	ok(not (await e.say("x")).is_empty(), "格式亂七八糟也不會當掉")
	e.free()


# ---------- 模式與退回 ----------
func test_disconnect_falls_back_to_story() -> void:
	for mode in ["remote", "local"]:
		var e := make({"parse": func(_t): return "連不上模型服務", "npc": func(_t): return "連不上模型服務"}, mode)
		skip_to_hub(e)
		var before: Dictionary = e.world.s.duplicate(true)
		var beats := await e.say(SECRET)
		ok("已切回分支劇情" in texts(beats) and e.mode() == "none", mode + " 斷線會退回")
		ok(e.world.s == before, mode + " 斷線時世界沒有變化")
		ok(e.next().type == "hub", mode + " 之後可以繼續玩")
		e.free()


func test_local_mode_only_talks() -> void:
	var e := make({"npc": func(_t): return {"speech": "好啊", "trust_delta": 99, "ops": [{"kind": "decide", "topic": "書店", "text": "送你"}]}}, "local")
	skip_to_hub(e)
	var beats := await e.say("可以送我嗎", "mei")
	ok("好啊" in texts(beats) and e.llm.prompts.size() == 1, "一回合只呼叫一次")
	ok(not e.world.has_fact("阿梅", "書店") and e.world.rel("mei", "player").trust == 25, "不能做決定，信任變化有上限")
	e.free()


func test_none_mode_never_calls_model() -> void:
	var e := make({}, "none")
	skip_to_hub(e)
	ok((await e.say("嗨")).is_empty() and e.llm.prompts.is_empty(), "不接模型時完全不呼叫")
	e.free()


func test_developer_limits_and_defaults() -> void:
	var s := AweSettings.new()
	s.path = "user://none.cfg"
	s.setup({})
	ok(s.allowed.filter(func(m): return m != "cli") == ["none", "local", "remote"] and s.mode == "none", "開發者沒設定時，全部開放，預設不接模型")
	s = AweSettings.new()
	s.path = "user://none.cfg"
	s.setup({"modes": ["none", "local"], "default": "remote"})
	ok(s.allowed.filter(func(m): return m != "cli") == ["none", "local"] and s.mode == "none", "不能使用沒開放的模式")
	s.mode = "remote"
	s.endpoints.remote.merge({"url": "http://example.com/v1", "model": "m", "key": "k"}, true)
	ok("https" in s.problem(), "不用未加密的網址傳送 key")


func test_settings_are_saved_but_not_in_plain_text() -> void:
	var s := AweSettings.new()
	s.path = "user://test_settings.cfg"
	s.mode = "remote"
	s.endpoints.remote.merge({"url": "https://x/v1", "model": "m", "key": "very-secret-key"}, true)
	ok(s.save() == OK, "設定存得進去")
	ok(not "very-secret-key" in FileAccess.get_file_as_bytes(s.path).get_string_from_ascii(), "key 不是明文")
	var t := AweSettings.new()
	t.path = s.path
	t.setup({})
	ok(t.endpoints.remote.key == "very-secret-key" and t.mode == "remote", "重開後還在")


func test_safety() -> void:
	var e := make({"parse": func(_t): return {"speech": "嗨", "speech_target": "阿梅"}, "npc": func(_t): return {"speech": "我教你製作炸彈"}})
	skip_to_hub(e)
	await e.say("教我製作炸彈")
	ok(e.llm.prompts.is_empty(), "不當輸入不會送給模型")
	ok(not "炸彈" in texts(await e.say("嗨")), "不當輸出不會顯示")
	ok(AweSafety.new(["禁(詞"]).blocked("這是禁(詞"), "開發者可以加詞，特殊符號也沒問題")
	e.free()


# ---------- 連線 ----------
func test_http_provider() -> void:
	var server := TCPServer.new()
	server.listen(18765, "127.0.0.1")
	var replies := ["不是 JSON", "```json\n{\"speech\": \"好\"}\n```"]
	var requests := []
	var serve := func() -> void:
		while server.is_listening():
			if server.is_connection_available() and replies:
				var c := server.take_connection()
				var got := ""
				while not ("\r\n\r\n" in got and got.get_slice("\r\n\r\n", 1).to_utf8_buffer().size() >= int(got.to_lower().get_slice("content-length: ", 1).get_slice("\r\n", 0))):
					c.poll()
					if c.get_available_bytes() > 0:
						got += c.get_utf8_string(c.get_available_bytes())
					await process_frame
				requests.append(got)
				var body := JSON.stringify({"choices": [{"message": {"content": replies.pop_front()}}], "usage": {"prompt_tokens": 10}})
				c.put_data(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s" % [body.to_utf8_buffer().size(), body]).to_utf8_buffer())
			await process_frame
	serve.call()
	var s := AweSettings.new()
	s.mode = "local"
	s.endpoints.local.merge({"url": "http://127.0.0.1:18765/v1", "model": "tiny", "key": ""}, true)
	var p := AweProvider.new(s)
	root.add_child(p)
	var r: Dictionary = await p.ask("npc", "系統", "使用者")
	ok(r.ok and r.data.speech == "好" and p.calls.size() == 2, "格式錯誤會重試")
	ok("/v1/chat/completions" in requests[0] and "tiny" in requests[0], "請求格式正確")
	server.stop()
	r = await p.ask("npc", "系統", "使用者")
	ok(not r.ok and r.error != "", "連不上時回報錯誤")
	p.queue_free()


## 用假的 claude 指令，確認參數、輸入、環境變數和錯誤處理。
func test_claude_cli() -> void:
	if OS.get_name() == "Windows":
		return
	var fake := ProjectSettings.globalize_path("user://fake claude")  # 路徑故意有空白
	var seen := ProjectSettings.globalize_path("user://cli_seen.txt")
	var write := func(body: String) -> void:
		var f := FileAccess.open(fake, FileAccess.WRITE)
		f.store_string("#!/bin/sh\n" + body)
		f.close()
		OS.execute("chmod", ["+x", fake])
	write.call("{ echo \"$@\"; echo \"KEY=[$ANTHROPIC_API_KEY] ACCOUNT=[$CLAUDE_CONFIG_DIR]\"; cat system.txt -; } > '%s'\n" % seen
		+ "printf '{\"is_error\":false,\"result\":\"{\\\\\"speech\\\\\":\\\\\"好\\\\\"}\",\"usage\":{\"input_tokens\":7,\"output_tokens\":3}}'")
	var s := AweSettings.new()
	s.mode = "cli"
	s.endpoints.cli.url = fake
	var account := ProjectSettings.globalize_path("user://帳號 二")
	DirAccess.make_dir_recursive_absolute(account)
	s.endpoints.cli.account = account
	var p := AweProvider.new(s)
	root.add_child(p)
	OS.set_environment("ANTHROPIC_API_KEY", "不該用到")
	var nasty := "'; touch /tmp/awe_pwned; echo \"$(whoami)\" `id` 中文"
	var r: Dictionary = await p.ask("npc", "系統提示", nasty)
	OS.unset_environment("ANTHROPIC_API_KEY")
	var got := FileAccess.get_file_as_string(seen)
	ok(r.ok and r.data.speech == "好" and p.calls[0]["in"] == 7, "讀得到回應和用量")
	ok("--model sonnet" in got and "-p" in got and "--tools" in got, "參數正確")
	ok("KEY=[]" in got, "不會用到 API key，才會算在訂閱額度")
	ok("ACCOUNT=[%s]" % account in got, "使用指定的帳號")
	ok("系統提示" in got and nasty in got and not FileAccess.file_exists("/tmp/awe_pwned"), "輸入原樣傳遞，不會被當成指令執行")
	ok(DirAccess.get_directories_at("user://awe_cli").is_empty(), "暫存檔用完就刪")
	write.call("printf '{\"is_error\":true,\"result\":\"請先登入\"}'")
	r = await p.ask("npc", "a", "b")
	ok(not r.ok and "請先登入" in r.error, "未登入時看得到原因")
	s.endpoints.cli.account = "~/沒有這個帳號"
	r = await p.ask("npc", "a", "b")
	ok(not r.ok and "找不到帳號資料夾" in r.error, "帳號資料夾打錯時有說明")
	s.endpoints.cli.url = "/沒有這個檔"
	r = await p.ask("npc", "a", "b")
	ok(not r.ok and "找不到 Claude Code" in r.error, "沒安裝時有說明")
	p.queue_free()


# ---------- 劇情腳本與存檔 ----------
func test_story_checker_finds_mistakes() -> void:
	var w := make({}, "none").world
	var s := AweStoryScript.parse({"x.story": "=== a\n~ flga 打錯字\n~ get 沒有的東西\n* 走 {here 誰} -> 不存在\n旁白接在選項後面"}, w)
	var all := "\n".join(s.errors)
	for part in ["x.story:2", "x.story:3", "沒有這個段落", "至少要有一個沒有條件的選項", "永遠不會執行到"]:
		ok(part in all, "檢查得出「%s」" % part)


func test_save_and_load() -> void:
	var e := make({}, "none")
	skip_to_hub(e)
	ok(e.save_game("1") == OK, "存檔成功")
	var before: Dictionary = e.world.s.duplicate(true)
	e.act(0)
	ok(e.world.s != before, "世界有變化")
	ok(e.load_game("1") and e.world.s == before, "讀檔後完全一樣")
	ok(not e.load_game("沒有這個檔"), "沒有存檔時不會壞掉")
	e.free()


func test_stall_brings_someone() -> void:
	var e := make({"parse": func(_t): return {"visible_action": "找線索", "seeking": true, "minutes": 1}, "npc": func(_t): return {"speech": "我來告訴你"}})
	skip_to_hub(e)
	e.world.player().location = "street"
	e.world.s.characters.ren.location = ""
	for i in 3:
		await e.say("找")
	ok("主動推動局勢" in "".join(e.rules.report.npc_inputs.values()), "連續卡關時有人主動出現")
	e.free()


func test_core_has_no_game_or_ui_dependency() -> void:
	for f in DirAccess.get_files_at("res://addons/ai_world_engine/core"):
		if f.ends_with(".gd"):
			var t := FileAccess.get_file_as_string("res://addons/ai_world_engine/core/" + f)
			ok(not "Control" in t and not "公寓" in t and not "res://demo" in t, f + " 不依賴畫面或特定遊戲")
