# 三輪技術研究及審閱修正
研究提案，不是已驗證實作。v0.3 第12節修正優先於早期表格。
## 1 即時感知與深度
保留 YOLO/TFLite 與 AVFoundation 相機；現有 ARKit Scene Depth 為獨立靜態測距試驗。DepthSampling.swift L3–4、L40–59 只量表面小區域、拒絕混合深度，不能當物件大小、通行空間或細橫桿偵測。DepthPlugin.swift L155–192 ARWorldTrackingConfiguration+sceneDepth、CameraLeaseClient；現有實作依賴ARKit。
- [Depth Anything V2](https://github.com/DepthAnything/Depth-Anything-V2)：普通 Small 相對遠近及效能；Metric Indoor/Outdoor Small 分別與量尺真值比。普通相對輸出不得直接播米數或厘米高度差。Apple Core ML 轉換差異非真值誤差。Depth Pro 可作額外比較，非必需。
- [Apple Core ML Small](https://huggingface.co/apple/coreml-depth-anything-v2-small)、[AVFoundation LiDAR](https://developer.apple.com/documentation/avfoundation/capturing-depth-using-the-lidar-camera)。後者候選，驗 RGB-depth 時空同步、內參及旋轉、同一相機 ownership、導航不被搶、暫停恢復與清舊影格；未通過不替換 ARKit。
- 實測固定佩戴、距離0.5/1/2/3/4m為候選測點，分校準與獨立驗證；報誤差、P95、未知率、延遲、熱、耗電。相同影格或經驗證時間對齊，追蹤ID、深度ROI、手機姿態補償；移動物件不得用過期距離。單目 Metric 仍是估計，不保證真值。TTC 僅在相對速度可靠時研究。
## 2 語音與空間音訊
現有 SpeechCoordinator 四通道 navigation > sceneStatus > environment > scene；Announcer 0.70舊門檻、5秒冷卻、最多3類，不是已校準準確度；RouteSpeech VoiceOver獨立途徑。參考 [AVAudioEnvironmentNode](https://developer.apple.com/documentation/avfaudio/avaudioenvironmentnode)、[CMHeadphoneMotionManager](https://developer.apple.com/documentation/coremotion/cmheadphonemotionmanager)。先普通TTS/預警搶播，後VoiceOver開啟時搶播及實際可聽結果；預警後重新計算導航，不補過期指令；必要導航不可永久遮蓋。再同一句話、同音量等控制變因比較普通語音與 Stereo Panning，HRTF、頭部追蹤延後。相機、身體、頭部方向不同，需校準，音量非米數。環境聲不可遮蓋。Head tracking/gestures 獨立研究，不需要ARKit。
## 3 懸空、地面、梯級
語意+幾何+時序證據；Ground Plane、相機內參、重力方向、可信metric深度、人體高度/寬度，獨立掃描前方監測區而非只在YOLO框取樣。單平面在斜坡或不平地不可靠；未知、看不見下行梯級、玻璃積水失效均不可當無障礙。路面分割（DeepLabV3、Fast-SCNN、SegFormer-B0等候選）先測現成模型；Cityscapes標準類別不包含所有積水坑洞梯級，不以辨認行人路作安全判斷。梯級YOLO候選+幾何與邊緣/連續證據辨上下，方向未知明示。幼細橫桿/樹枝不得被原表面中位數直接消除。
### 修正 A–E（固定深度來源、同批資料）
A YOLO；B 純深度幾何（完全不依賴YOLO框）；C 融合；D 加語意分割；E 加時序。用已知實體、未知類別橫桿、凸起凹陷、上/下樓梯、斜坡、陰影、投影、倒影、玻璃、積水、遮擋及動態物件作對照；記漏報、誤報、未知、有效預警時間、運算延遲與恢復。B回答未知類別能否獨立發現。不同深度模型另做對照，不同時變更多因素。相對深度不進metric幾何實驗。
## 狀態
僅文獻／原始碼核對及實驗設計，未實際轉換新模型或在iPhone運行，數值門檻待驗。FYP交付先CF1/R1–R4/CF2–CF4；研究並行，不能成為前置條件。無視障使用者依賴未驗證預警；初期受控環境 Shadow Mode。
