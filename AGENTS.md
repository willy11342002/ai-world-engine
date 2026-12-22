# 協作說明

寫劇情或改遊戲內容前，先讀 `addons/ai_world_engine/AI_GUIDE.md`。

改引擎時：`core/` 不能依賴畫面或特定遊戲；所有模型輸入都要在 `core/context.gd` 組裝；改完執行 README 的測試指令。`python/` 是早期原型，不再開發。
