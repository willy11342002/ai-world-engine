extends SceneTree
## 檢查遊戲內容，並自動試玩很多次，確認不接模型也一定玩得完。
## godot --headless --path . -s addons/ai_world_engine/editor/check.gd -- [次數]


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var runs := int(args[0]) if args else 300
	var engine := AweEngine.new()
	var errors := engine.open(ProjectSettings.get_setting("ai_world_engine/game_dir", "res://game"))
	if errors:
		print("內容有 %d 個問題：\n%s" % [errors.size(), "\n".join(errors)])
		engine.free()
		quit(1)
		return
	var seen := {}
	var stuck := 0
	var steps_total := 0
	for run in runs:
		seed(run)
		engine.new_game()
		var ended := false
		for i in 3000:
			var b := engine.next()
			if b.type == "end":
				ended = true
				break
			elif b.type == "choices":
				engine.choose(randi() % b.options.size())
				steps_total += 1
			elif b.type == "hub":
				# 偏好還沒看過的段落，比較像真人
				var fresh: Array = range(b.options.size()).filter(func(k): return b.options[k].kind == "node" and not engine.world.s.story.seen.has(b.options[k].id))
				engine.act(fresh.pick_random() if fresh and randf() < 0.6 else randi() % b.options.size())
				steps_total += 1
		if not ended:
			stuck += 1
		seen.merge(engine.world.s.story.seen)
	var unseen := engine.script_data.order.filter(func(id): return not seen.has(id))
	print("試玩 %d 次，平均 %d 次選擇，沒玩完 %d 次" % [runs, steps_total / runs, stuck])
	print("走過 %d/%d 個段落%s" % [seen.size(), engine.script_data.order.size(), "，沒走到：" + "、".join(unseen) if unseen else ""])
	engine.free()
	quit(1 if stuck or unseen else 0)
