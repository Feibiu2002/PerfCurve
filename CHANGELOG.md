# 更新日志

本文件记录每个版本的重要变化。格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循[语义化版本](https://semver.org/lang/zh-CN/)。

## [2.0.0] - 2026-12-08

### 新增

- 支持 iPhone：App 现在同时适配 iPhone 和 iPad。iPhone 支持竖屏和横屏，窄屏下边距更紧凑。
- 自动识别机型：界面和测试记录会显示型号名称、芯片、CPU 核心数（性能核 + 能效核）和内存；模拟器会显示所模拟的机型。
- 温度状态：测试中实时显示系统温度状态，`samples.csv` 新增 `thermal_state` 列，报告中显示本次测试的最高温度状态。
- 测试环境：记录开始时是否开启低电量模式、是否连接电源、电量和温度状态。报告中会标出可能影响结果的条件。
- 报告中显示测试所用的设备和 App 版本，页面底部显示当前 App 版本和负载版本。
- 自定义时长输入框旁新增“完成”按钮，因为 iPhone 的数字键盘没有收起键。
- `scripts/update-device-models.sh`：从 Xcode 的设备数据库生成型号对照表。
- `scripts/bump-version.sh`：设置版本号并让构建号加 1。
- `README.md` 和本更新日志。

### 变更

- CPU 负载线程数改为设备的核心数，以前固定为 6。负载版本因此升为 v3，v3 的结果不要直接和 v2 比较。
- 主屏幕上的 App 名称由“iPad 压测”改为“设备压测”。
- 版本号移到 `Config/Version.xcconfig` 统一管理。
- 签名用的 Team ID 改为放在被 git 忽略的 `Config/Local.xcconfig` 中，不再写进项目文件。

### 修复

- 测试结束后，图表末端会骤降到接近 0。原因有两个：最后一次采样包含了等待 GPU 收尾的空闲时间，而且它可能只覆盖几毫秒、来不及完成一个批次。现在在发出停止请求时就完成最后一次采样，记录的时长也以这一刻为准；不足 0.5 秒的采样仍写入 CSV，但不再计算吞吐量，也不参与中位数。
- 报告图表的横轴会多留出一大段空白（例如 1 分钟的测试显示到 100 秒）。现在横轴从第一个采样画到最后一个采样。
- Release 构建在模拟器上失败。原因是同时编译了 x86_64 架构，而它不支持 NEON 代码；现在模拟器只编译 arm64。

## [1.2.0] - 2026-12-07

- 首次公开发布：仅支持 iPad，包含 6 线程 CPU 负载、Metal GPU 负载、实时图表和 CSV 导出。

[2.0.0]: https://github.com/Feibiu2002/iPadStressTest/compare/v1.2.0...v2.0.0
[1.2.0]: https://github.com/Feibiu2002/iPadStressTest/releases/tag/v1.2.0
