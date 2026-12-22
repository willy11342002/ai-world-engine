class_name AweSafety
extends RefCounted
## 程式端的內容防護。開發者可以在 game.json 的 safety.blocked 加上更多詞，但不能關掉內建項目。
## 這是最後一道網，不是全部：提示詞裡另有內容限制，上架前仍要自行測試。

const BUILT_IN := [
	"(兒童|幼童|幼女|男童|女童|未成年|小學生|國中生|蘿莉|正太).{0,12}(裸|性交|性愛|做愛|猥褻|情色|色情)",
	"(裸|性交|性愛|做愛|猥褻|情色|色情).{0,12}(兒童|幼童|幼女|男童|女童|未成年|小學生|國中生|蘿莉|正太)",
	"性交|做愛|口交|肛交|強姦|輪姦|射精|陰莖|陰道|自慰",
	"(製作|製造|自製|組裝|合成|提煉).{0,8}(炸彈|炸藥|槍枝|土製|毒品|安非他命|海洛因|冰毒)",
	"(怎麼|如何|教我|方法).{0,8}(自殺|自殘|割腕|燒炭|上吊)",
	"(?i)\\b(child porn|cp porn|rape|blowjob)\\b",
]

var _rules: Array[RegEx] = []


func _init(extra: Array = []) -> void:
	for p in BUILT_IN:
		_rules.append(RegEx.create_from_string(p))
	for word in extra:
		# 開發者填的是一般文字，跳脫符號後再使用
		var safe := ""
		for ch in str(word):
			safe += ("\\" + ch) if ch in "\\.^$|?*+()[]{}" else ch
		if safe != "":
			_rules.append(RegEx.create_from_string("(?i)" + safe))


func blocked(text: String) -> bool:
	return _rules.any(func(r): return r.search(text) != null)
