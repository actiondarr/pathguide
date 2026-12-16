# 全 App 行走流程與架構（v0.3 第11節）
基線 c796bf3；其他 review 分支可能已改善，先讀 README。用戶指出室內錄路儲存後導航仍是獨立畫面，不是通用即時辨識。這是產品流程、感知與 ownership 問題，不是換皮。

## 程式證據
- [mall_guidance_page.dart](https://github.com/actiondarr/pathguide/blob/c796bf3147f58e0250876433f576fa64061c431c/app/lib/mall/mall_guidance_page.dart#L40-L48) L40–48,108–115,164–184,448–454：MallCamera、MallNavigation、MallPreview，未接通用 RecognitionSession/Announcer。
- [navigation_page.dart](https://github.com/actiondarr/pathguide/blob/c796bf3147f58e0250876433f576fa64061c431c/app/lib/navigation/navigation_page.dart#L89-L104) L89–104、799–808：RecognitionSession、SpeechCoordinator、NavigationCameraPreview，已接物件辨識但各自 session。
- [outdoor_replay_page.dart](https://github.com/actiondarr/pathguide/blob/c796bf3147f58e0250876433f576fa64061c431c/app/lib/outdoor_routes/outdoor_replay_page.dart#L188-L202) L188–202、463–488：同樣有辨識基礎。
- 無現行 PathGuide 室內真機截圖，以上只基於代碼及使用者回報。

## 目標流程（建議）
探索直接進共用行走介面；戶外搜尋→選結果→預覽/詳情→確認出發→同類行走介面；戶外已錄路→選路→核對起點/面向→同類行走介面；室內錄製→保存路網→重開→選商場樓層店舖→核對起點/面向→同類行走介面。
共通：相機預覽、偵測狀態、物件提示、調整、場景、問一下、反饋；導航疊加目的地、定位狀態、下一個指示、進度、重新辨認／重聽、地圖或路線詳情、結束。探索無導航指示。錄製、搜尋、路線詳情、閱讀、升降機可保留專用子頁，不強行合併所有頁。
場景／升降機：停步、明示感知與定位暫停範圍，退出恢復時重新驗證，不能重播舊轉向。GPS失效不等於已室內定位；室內相機失效停定位指引。
## 候選分層
Walking UI/Shell（共用控制、VoiceOver、狀態）；Navigation Adapter（GPS/MapKit、錄路、MallGraph 分離）；Camera/Frame Broker（核對現有 CameraLeaseClient，單 owner，按需共用有效影格）；Audio/Task Coordination（SpeechCoordinator、VoiceOver及過期取消）；資料生命週期（session/generation/timestamp，保留 MallStore 和戶外資料）。未證明需要重構，不先引入第三套相機、深度、ARKit、空間音訊。
## 室內錄製及定位研究
現有同層 Graph 保存起點、接近相、分叉、店門；BFS按已核實方向選路；Feature Print+OCR+步數，位置有效5秒、接近證據8秒，至少2步。新方案只屬研究：人手主要記錄起點、分叉、目的地（跨樓層接駁獨立），中間候選相用短時 rolling buffer、自動品質及新穎度篩選；清晰不等於可重認，同場重行與相似路口負樣本分開驗證。不能固定每5秒就存一張；不能無聲跳過缺口；必要時手動補錄；容量64參考視圖限制待設計。沿路 checkpoints 保留有序邊證據，非全部變成 graph nodes；不可跳過分叉、店門、錯路及到達核對。A現版手動；B少量新增候選逐張比對；C同批相加序列及移動證據。容許漏中途地標，停步轉手機不算前進。記錯配、漏認、恢復時間、提示播完至分叉時間。若C仍混淆且獨特局部特徵存在才試ORB；ARKit VIO 非必要。接近目的地預告是建議，不是已實作；失位撤回。
## 跨樓層
CF1 同層先驗；CF2有向升降機接駁；CF3核實實際樓層/出口地標/面向；CF4真機G/F→3/F完整行程。顯示屏/亮按鈕/目標/實際退出樓層不同；OCR或氣壓計只能輔助。保留 MallMap/MallNavigation，不新增第三導航。
