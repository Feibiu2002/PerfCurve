# 设备压测（iPadStressTest）

原生 iOS / iPadOS 压力测试 App。CPU（NEON 矩阵运算）和 GPU（Metal 离屏渲染）持续满载，实时显示吞吐量、占用率和温度状态，并把每次测试保存为可导出的 CSV。

## 功能

- **iPhone 和 iPad 通用**：竖屏、横屏和 iPad 分屏都能自适应布局。
- **自动识别机型**：显示型号名称、芯片、CPU 核心数（性能核 + 能效核）和内存。
- **按设备调整负载**：CPU 线程数等于设备的核心数。GPU 固定渲染 2560×1440 的两遍画面，便于不同设备之间比较。
- **逐秒记录**：CPU 批次、GPU 帧数和每帧耗时、整机 CPU 占用率、本次 GPU 活跃率、系统温度状态。
- **记录测试环境**：开始时是否开启低电量模式、是否连接电源、电量和温度状态。
- **报告与导出**：给出全程中位数，测试满 6 分钟时还会给出末段保持率；`run.json` 和 `samples.csv` 可以直接分享。

## 环境要求

- Xcode 27 或更高版本
- iOS / iPadOS 27.0 或更高版本的 iPhone、iPad，或者模拟器

## 构建

```bash
git clone https://github.com/Feibiu2002/iPadStressTest.git
cd iPadStressTest
cp Config/Local.xcconfig.example Config/Local.xcconfig   # 然后填入你的 Team ID
open iPadStressTest.xcodeproj
```

在 Xcode 中选择设备后运行即可。只在模拟器上运行时可以不建 `Local.xcconfig`。

`Config/Local.xcconfig` 已被 git 忽略，个人签名信息不会进入仓库。不要在 Xcode 的 Signing 页面直接选择 Team，否则 Team ID 会被写进 `project.pbxproj`。

使用免费 Apple 账号时需要注意：

- 每台设备最多安装 3 个自签名 App。
- 描述文件 7 天后过期，过期后需要重新运行安装。
- 第一次安装后，要在设备的“设置 › 通用 › VPN 与设备管理”中信任开发者。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `App/StressTestApp.swift` | 界面和测试流程状态 |
| `App/BenchmarkRun.swift` | CPU、GPU 负载调度和逐秒采样 |
| `App/RunFiles.swift` | 测试配置、记录格式、CSV 读写和报告统计 |
| `App/DeviceInfo.swift` | 机型、芯片、核心数识别，以及测试环境和温度状态 |
| `App/DeviceModels.swift` | 型号标识到名称的对照表（由脚本生成） |
| `App/StressMatrix.c` | NEON 矩阵乘法负载 |
| `App/StressShader.metal` | GPU 着色器 |
| `App/Utilization.swift` | 整机 CPU 占用率和 GPU 活跃率 |
| `Config/` | 版本号、共享构建设置和本地签名模板 |
| `scripts/` | 版本号和机型表的维护脚本 |

## 测试记录

每次测试保存在 App 沙盒的 `Application Support/StressTestRuns/<UUID>/` 下。

`run.json` 记录测试配置、设备信息（`device`）、测试环境（`environment`）、App 版本、开始和结束时间、结束原因，以及 CPU 校验和。

`samples.csv` 每秒一行：

| 列 | 含义 |
| --- | --- |
| `elapsed_s` | 从开始到本行的秒数 |
| `interval_s` | 本行覆盖的时长 |
| `cpu_batches` | 本区间完成的 CPU 批次 |
| `gpu_frames` | 本区间完成的 GPU 帧 |
| `gpu_mean_ms` | 本区间每帧的平均 GPU 时间 |
| `cpu_system_pct` | 整机 CPU 占用率 |
| `gpu_test_active_pct` | 本次压测的 GPU 活跃率（延迟 1 秒计算） |
| `gpu_active_window_end_s` | 上一列对应时间窗的结束时刻 |
| `thermal_state` | 系统温度状态：0 正常，1 偏热，2 过热，3 严重过热（2.0 起新增） |

新版 App 仍能读取 1.x 版本留下的 5 列和 8 列记录。

## 版本管理

- **App 版本**遵循[语义化版本](https://semver.org/lang/zh-CN/)，写在 `Config/Version.xcconfig`：`MARKETING_VERSION` 是对外的版本号，`CURRENT_PROJECT_VERSION` 是只增不减的构建号。
- **负载版本**（`RunConfiguration.currentWorkloadVersion`）只在每批次或每帧的工作量改变时提升。负载版本不同的结果不能直接比较。
- **分支**：`main` 始终保持可发布状态；新功能在 `feature/*` 分支上开发，合并后在 `main` 上打 `vX.Y.Z` 标签。
- **发布流程**：
  1. 运行 `scripts/bump-version.sh X.Y.Z`，设置版本号并让构建号加 1。
  2. 在 `CHANGELOG.md` 中补上这个版本的说明。
  3. 提交并合并到 `main`，然后运行 `git tag -a vX.Y.Z -m "X.Y.Z"` 并推送标签。
- **新机型**：安装新版 Xcode 后运行 `scripts/update-device-models.sh`，从 Xcode 自带的设备数据库重新生成型号表。还没收录的机型会显示型号标识（如 `iPhone19,7`）。
