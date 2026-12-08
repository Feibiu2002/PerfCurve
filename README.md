# 性能曲線（PerfCurve）

原生 iOS / iPadOS 效能測試 App。CPU（NEON 矩陣運算）和 GPU（Metal 離屏算繪）持續滿載，逐秒畫出吞吐量、使用率、溫度、電量和記憶體等曲線，並把每次測試儲存為可匯出的 CSV。

## 功能

- **iPhone 和 iPad 通用**：
  - 直向是單欄：設定在上，報告在下。
  - 橫向，或寬度大於高度的 iPad 視窗，改成左右兩欄：左側是設定或測試中的即時數據，「開始測試」和「停止測試」固定在底部；右側是報告或即時圖表。
  - iPad 分割畫面和幕前調度視窗依視窗形狀選擇版面。
- **自動辨識機型**：顯示型號名稱、晶片、CPU 核心數（效能核心 + 節能核心）和記憶體。
- **依裝置調整負載**：
  - CPU 執行緒數等於裝置的核心數。
  - GPU 以螢幕的原生解析度算繪（長邊在前，與方向無關），例如 iPhone 18 Pro Max 是 2868 × 1320，13 吋 iPad Pro 是 2752 × 2064。
  - 報告會把 GPU 吞吐量換算成每秒百萬像素，方便比較螢幕大小不同的裝置。
- **三種語言**：預設繁體中文，可用右上角的選單即時切換成简体中文或 English。選擇會被記住，不受系統語言影響。
- **逐秒記錄**：
  - 負載本身：CPU 批次、GPU 影格與每影格耗時、整機 CPU 使用率、本次 GPU 活躍率、溫度狀態。
  - 下方「裝置資料」列出的各項公開數據。
- **記錄測試環境**：開始時的低耗電模式、電源、電量、溫度狀態，以及螢幕規格。
- **過熱保護**：
  - 系統回報「嚴重過熱」時自動停止測試，報告的結束原因會顯示「過熱停止」。
  - 「過熱」時仍會繼續，因為長時間測試要觀察的正是這個階段的降頻。
  - 預設開啟，可以在設定畫面關閉，選擇會被記住；關閉時，報告會標出「過熱保護關閉」。
  - 保護開啟、而裝置已經「嚴重過熱」時，不能開始測試。
  - 無法用 Xcode 測試這個功能：在 Xcode 27 和 iOS 27.2.1 上，「Debug › Induce Device Conditions › Thermal State › Critical」只會讓裝置降頻，App 讀到的溫度狀態仍是「正常」，所以過熱保護不會觸發。
- **測試期間**：
  - 螢幕不會自動鎖定。
  - 控制中心只是蓋在 App 上，不影響測試。
  - 回到主畫面、切換到其他 App、鎖定螢幕、拉下通知中心時，App 會進入背景；在 iPadOS 27 上，AirPods 連線卡片也會。
  - iOS 不允許 App 在背景使用 GPU，所以 GPU 負載會暫停。CPU 負載繼續，但 iOS 會調降背景 App 的 CPU 優先順序，這段時間的曲線會下陷。
  - 20 秒內回到 App，測試就接著跑。超過 20 秒，測試會停止，結束原因是「離開前景」，已記錄的資料會保存下來。
- **報告與匯出**：
  - 給出全程中位數；測試滿 6 分鐘時，另給出末段保持率。
  - 曲線圖可以切換顯示各項數據。
  - `run.json` 和 `samples.csv` 可以直接分享。
- **歷史紀錄與比較**：
  - 報告右上角的「歷史紀錄」列出所有儲存的測試，可以開啟任何一次的報告，也可以刪除。
  - 選一次測試當作比較對象後，報告會用虛線疊上它的曲線，並列出 CPU、GPU 吞吐量的差異百分比。
  - 比較對象會保留到手動移除，適合當作基準，例如比較升級系統前後、接不接電源或不同溫度下的結果。
  - 負載版本不同時不比較吞吐量；GPU 解析度不同時，GPU 改用每秒百萬像素比較。

## 裝置資料

iOS 只開放部分系統數據給一般 App。性能曲線記錄以下可以公開取得的數據：

| 數據 | 來源 | 說明 |
| --- | --- | --- |
| 整機 CPU 使用率 | `host_statistics`（`HOST_CPU_LOAD_INFO`） | 所有核心的平均使用率 |
| 本 App CPU 使用率 | `getrusage` | 本 App 用掉的 CPU 時間，以全部核心為 100% |
| 本次 GPU 活躍率 | Metal 指令緩衝區的 GPU 時間 | 只計入本次測試送出的工作 |
| 溫度狀態 | `ProcessInfo.thermalState` | 四級：正常、偏熱、過熱、嚴重過熱 |
| App 記憶體 | `task_info` 的 `phys_footprint` | 和 Xcode 記憶體量表相同的數字 |
| 可用記憶體 | `os_proc_available_memory` | 本 App 被系統終止前還能使用多少記憶體；模擬器不提供 |
| 電量和充電狀態 | `UIDevice` | 模擬器不提供 |
| 低耗電模式 | `ProcessInfo.isLowPowerModeEnabled` | 測試中途切換也會被記錄 |
| 螢幕亮度 | `UIScreen.brightness` | 開啟自動亮度時，可能在測試中變動 |
| 介面影格率 | `CADisplayLink` | 主執行緒每秒實際畫出的影格數，上限是螢幕的最高更新率（ProMotion 為 120）。CPU 滿載時，這個數字會下降 |

報告的「裝置資料」區塊會列出：

- 介面影格率中位數和本 App CPU 使用率中位數。
- App 記憶體峰值和可用記憶體最低值。
- 電量變化和螢幕亮度。
- 未接電源且測試滿 10 分鐘時，另外算出每小時耗電。
- 測試中途接上或拔除電源、切換低耗電模式時，也會特別標出。

**無法記錄的數據**：電池溫度、電流和功耗、CPU 與 GPU 時脈、晶片溫度，以及整機（包含其他 App）的 GPU 使用率。這些數據只能透過私有介面取得，App Store 的 App 不能使用。把裝置連接 Mac 時，可以用 Xcode Instruments 觀察其中一部分。

## 環境需求

- Xcode 27 或更新版本
- iOS / iPadOS 27.0 或更新版本的 iPhone、iPad，或者模擬器

## 建置

```bash
git clone https://github.com/Feibiu2002/PerfCurve.git
cd PerfCurve
cp Config/Local.xcconfig.example Config/Local.xcconfig   # 然後填入你的 Team ID
open PerfCurve.xcodeproj
```

在 Xcode 中選擇裝置後執行即可。只在模擬器上執行時，可以不建立 `Local.xcconfig`。

簽署設定：

- `Config/Local.xcconfig` 已被 git 忽略，個人簽署資訊不會進入儲存庫。
- 不要在 Xcode 的 Signing 頁面直接選擇 Team，否則 Team ID 會被寫進 `project.pbxproj`。
- Bundle ID 仍是 `com.fei.ipadstresstest`。從舊版「設備壓測」升級時會直接覆蓋安裝，原有的測試紀錄都會保留。

使用免費 Apple 帳號時要注意：

- 每台裝置最多安裝 3 個自行簽署的 App。
- 描述檔 7 天後過期，過期後需要重新執行安裝。
- 第一次安裝後，要在裝置的「設定 › 一般 › VPN 與裝置管理」中信任開發者。

## 專案結構

| 路徑 | 內容 |
| --- | --- |
| `App/PerfCurveApp.swift` | App 進入點和測試流程狀態 |
| `App/BenchmarkScreen.swift` | 全部介面：直向和橫向版面、設定、測試中、報告、曲線圖、歷史紀錄和比較 |
| `App/Localization.swift` | App 內的語言選擇和字串查詢 |
| `App/Localizable.xcstrings` | 介面字串（繁中、簡中、英文） |
| `App/InfoPlist.xcstrings` | 主畫面上的 App 名稱 |
| `App/Info.plist` | 建置設定無法產生的 Info.plist 鍵：讓 iPhone 的 ProMotion 螢幕以 120 Hz 更新 |
| `App/BenchmarkRun.swift` | CPU、GPU 負載排程和逐秒取樣 |
| `App/Telemetry.swift` | 裝置資料：本 App CPU 與記憶體、可用記憶體、電量、亮度、介面影格率 |
| `App/RunFiles.swift` | 測試設定、紀錄格式、CSV 讀寫、報告統計，以及歷史紀錄的列出和刪除 |
| `App/DeviceInfo.swift` | 機型、晶片、核心數和螢幕辨識，以及測試環境和溫度狀態 |
| `App/DeviceModels.swift` | 型號識別碼與名稱的對照表（由指令碼產生） |
| `App/StressMatrix.c` | NEON 矩陣乘法負載 |
| `App/StressShader.metal` | GPU 著色器 |
| `App/Utilization.swift` | 整機 CPU 使用率和 GPU 活躍率 |
| `Config/` | 版本號、共用建置設定和本機簽署範本 |
| `scripts/` | 版本號和機型表的維護指令碼 |

## 翻譯

介面字串放在 `App/Localizable.xcstrings`，可以用 Xcode 的 String Catalog 編輯器修改。

- 每個字串都用固定的語意化鍵值（例如 `setup.start`），來源語言是繁體中文。
- 新增字串時，三種語言都要填上，程式碼中用 `t("鍵值")` 取用。
- 有多個參數的格式請標出位置，例如 `%1$@`、`%2$ld`，各語言才能調整語序。
- 主畫面上的 App 名稱在 `App/InfoPlist.xcstrings`。

## 測試紀錄

每次測試儲存在 App 沙盒的 `Application Support/StressTestRuns/<UUID>/` 下。資料夾沿用舊名，升級前的紀錄因此可以繼續讀取。在「歷史紀錄」中刪除測試時，整個資料夾會被移除。

`run.json` 記錄以下內容：

- 測試設定，包含 GPU 算繪解析度，以及是否開啟過熱保護（`thermalProtection`，3.2 起新增）。
- 裝置資訊（`device`）。
- 測試環境（`environment`），包含螢幕規格（`display`）。
- App 版本、開始和結束時間、結束原因，以及 CPU 校驗和。

`samples.csv` 每秒一行，共 17 欄；沒有資料的欄位留空：

| 欄 | 意義 |
| --- | --- |
| `elapsed_s` | 從開始到這一行的秒數 |
| `interval_s` | 這一行涵蓋的時長 |
| `cpu_batches` | 這段時間完成的 CPU 批次 |
| `gpu_frames` | 這段時間完成的 GPU 影格 |
| `gpu_mean_ms` | 這段時間每影格的平均 GPU 時間 |
| `cpu_system_pct` | 整機 CPU 使用率 |
| `gpu_test_active_pct` | 本次測試的 GPU 活躍率（延遲 1 秒計算） |
| `gpu_active_window_end_s` | 上一欄對應時間窗的結束時刻 |
| `thermal_state` | 溫度狀態：0 正常、1 偏熱、2 過熱、3 嚴重過熱（2.0 起新增） |
| `app_cpu_pct` | 本 App CPU 使用率，以全部核心為 100%（3.0 起新增，以下同） |
| `app_memory_mb` | App 記憶體，單位 MiB |
| `available_memory_mb` | 可用記憶體，單位 MiB |
| `battery_pct` | 電量百分比 |
| `battery_state` | `charging`（充電中）、`full`（已充滿）、`unplugged`（未接電源）或 `unknown` |
| `low_power_mode` | 低耗電模式：1 開啟、0 關閉 |
| `brightness_pct` | 螢幕亮度百分比 |
| `ui_fps` | 介面影格率 |

新版 App 仍能讀取舊版留下的 5 欄、8 欄和 9 欄紀錄。

## 版本管理

**App 版本**

- 遵循[語意化版本](https://semver.org/lang/zh-TW/)，寫在 `Config/Version.xcconfig`。
- `MARKETING_VERSION` 是對外的版本號。
- `CURRENT_PROJECT_VERSION` 是只增不減的建置號。

**負載版本**（`RunConfiguration.currentWorkloadVersion`）

- 只在每批次或每影格的工作量改變時提升。
- 負載版本不同的結果不能直接比較。
- 從 v4 起，GPU 工作量隨螢幕解析度而變：解析度相同的裝置可以直接比較影格數；解析度不同時，請比較每秒百萬像素。

**分支**：`main` 一直保持可發布的狀態。新功能在 `feature/*` 分支上開發，合併後在 `main` 上打 `vX.Y.Z` 標籤。

**發布流程**

1. 執行 `scripts/bump-version.sh X.Y.Z`，設定版本號並讓建置號加 1。
2. 在 `CHANGELOG.md` 中補上這個版本的說明。
3. 提交並合併到 `main`，然後執行 `git tag -a vX.Y.Z -m "X.Y.Z"`，再推送標籤。

**新機型**：安裝新版 Xcode 後，執行 `scripts/update-device-models.sh`，從 Xcode 內建的裝置資料庫重新產生型號表。還沒收錄的機型會顯示型號識別碼（例如 `iPhone19,7`）。

## 授權條款

本專案以 [MIT 授權條款](LICENSE)發布：

- 可以自由使用、修改和再發布，包括商業用途。
- 再發布時，要附上原本的版權聲明和授權條款全文。
- 軟體按「現狀」提供，不附任何保證。
