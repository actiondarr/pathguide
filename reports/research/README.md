# PathGuide 研究交接入口｜2026-12-16
供另一個 ChatGPT Window、Dot、Codex 共用。這是研究資料及唯讀審計入口，不是正式合併／部署指令。

## 先讀
1. [競品研究 v0.3（去識別化文字及操作證據）](COMPETITOR_ANALYSIS.md)
2. [全 App 行走流程與架構缺口](APP_WORKFLOW.md)
3. [三輪技術研究及審閱修正](TECHNICAL_RESEARCH.md)
4. [分階段交接及驗收](VALIDATION_PLAN.md)
5. [逐屏證據索引](SCREEN_EVIDENCE.md)
6. [既有 HTML 技術匯報](../PathGuide_report_index_detailed.html)
7. 現行主文件：[功能](../../docs/APP-FEATURES.zh-HK.md)、[前端](../../docs/FRONTEND-DESIGN.zh-HK.md)、[後端](../../docs/BACKEND-DESIGN.zh-HK.md)、[資料集](../../docs/DATASET-REVIEW.zh-HK.md)。正式功能狀態及 S0–S7 以四份主文件與當前實證為準，不另造進度真相。

## 版本及限制
- 試驗基線：[c796bf3](https://github.com/actiondarr/pathguide/commit/c796bf3147f58e0250876433f576fa64061c431c)。本次僅上傳文件，不修改 App、主文件或合併分支。
- 2026-12-16 核對另有 review/blind-first-walking-u1-20261216（63865a544be081bed83500de538e717a23183f8a，較基線前進11 commits）、review/a0-a2-a8-controller-20261216（1a3ca0b6e9e18d3f3689617a5e97472395286b91，11 commits）、review/a3-a7-foundation-20261216（0453d547d5f0d85d62c6a550bda105b329089122，9 commits）。比較顯示它們已有室內環境辨識試驗、相機／操作等改動；未審查實際效果、未合併，切勿把基線缺口當作這些分支仍然存在的結論。先核對本機工作樹、分支差異及既有測試，避免重做。
- 本版以實際重新讀取的《PathGuide — EchoScape 競品研究總結 v0.3》30頁及本對話研究修正整理成 Markdown。I＝實際畫面／使用者確認；H＝教學說明；R＝建議；未確認不作完成。
- Repo 為公開；不發布私人房間、GPS、路線地圖、錄音、原始錄影或未去識別化 Word。34 張圖的文字證據按原編號保存，原始 Word（含截圖）由使用者私下交給另一 Window。公開版不是完整圖像附件。
- 研究排序不取代 CF1、R1–R4、CF2–CF4 FYP 交付。先做唯讀比對，提供最小方案和證據，再由使用者決定實作；不可直接重構或部署。
