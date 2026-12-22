class_name AweProvider
extends Node
## 相容 OpenAI chat completions 的連線。Ollama、LM Studio、多數雲端服務都能用。

var settings: AweSettings
var calls := []  ## 除錯用：每次呼叫的角色、tokens、秒數


func _init(s: AweSettings = null) -> void:
	settings = s


## 回傳 {"ok": bool, "data": Dictionary, "error": String}
func ask(role: String, system: String, user: String) -> Dictionary:
	var problem := settings.problem()
	if problem != "":
		return {"ok": false, "data": {}, "error": problem}
	var e := settings.endpoint()
	var messages := [{"role": "system", "content": system}, {"role": "user", "content": user}]
	var error := ""
	for attempt in 3:  # 第一次加上最多 2 次重試
		var began := Time.get_ticks_msec()
		var r: Dictionary
		if settings.mode == "cli":
			r = await load(AweSettings.CLI).ask(e, messages, get_tree())
		else:
			r = await _post(e, messages)
		var call := {"role": role, "seconds": (Time.get_ticks_msec() - began) / 1000.0, "ok": false,
			"in": r.get("in", 0), "out": r.get("out", 0)}
		calls.append(call)
		if r.error != "":
			error = r.error
			if r.fatal:
				break
			continue
		var data = extract_json(r.text)
		if data is Dictionary:
			call.ok = true
			return {"ok": true, "data": data, "error": ""}
		error = "模型沒有回傳正確的格式"
		messages = messages.slice(0, 2) + [{"role": "assistant", "content": r.text if r.text != "" else "（空白）"},
			{"role": "user", "content": "格式不正確，請只輸出一個 JSON 物件。"}]
	return {"ok": false, "data": {}, "error": error}


func _post(e: Dictionary, messages: Array) -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = 180.0 if settings.mode == "local" else 90.0
	add_child(http)
	var headers := ["Content-Type: application/json"]
	if e.key != "":
		headers.append("Authorization: Bearer " + e.key)
	var out := {"text": "", "error": "", "fatal": false, "in": 0, "out": 0}
	var code := http.request(e.url.trim_suffix("/") + "/chat/completions", headers, HTTPClient.METHOD_POST,
		JSON.stringify({"model": e.model, "messages": messages}))
	if code != OK:
		http.queue_free()
		return out.merged({"error": "網址無法使用", "fatal": true}, true)
	var r: Array = await http.request_completed
	http.queue_free()
	if r[0] != HTTPRequest.RESULT_SUCCESS:
		return out.merged({"error": "連不上模型服務", "fatal": r[0] == HTTPRequest.RESULT_CANT_CONNECT or r[0] == HTTPRequest.RESULT_CANT_RESOLVE}, true)
	if r[1] != 200:
		var hint: String = {401: "，API key 不正確", 403: "，沒有使用權限", 404: "，找不到網址或模型", 429: "，用量已達上限"}.get(r[1], "")
		return out.merged({"error": "模型服務回應 %d%s" % [r[1], hint], "fatal": r[1] in [400, 401, 403, 404]}, true)
	var body = JSON.parse_string(r[3].get_string_from_utf8())
	if body is Dictionary and body.get("choices") is Array and body.choices and body.choices[0] is Dictionary:
		var message = body.choices[0].get("message")
		if message is Dictionary:
			out.text = str(message.get("content", ""))
		var usage = body.get("usage")
		if usage is Dictionary:
			out["in"] = int(usage.get("prompt_tokens", 0))
			out["out"] = int(usage.get("completion_tokens", 0))
	return out


static func extract_json(text: String):
	text = RegEx.create_from_string("(?s)<think>.*?</think>").sub(text, "", true)
	var a := text.find("{")
	var b := text.rfind("}")
	if a < 0 or b < a:
		return null
	var json := JSON.new()
	return json.data if json.parse(text.substr(a, b - a + 1)) == OK else null
