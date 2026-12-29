# WVD 实时字幕 · iOS / iPadOS 27 版（v0.1 测试版）

《巫术变体：达芙妮》（Wizardry Variants Daphne）游戏内语音实时字幕的 **iOS 版**（v0.1，测试用）。

- 捕获：iOS 27 的 **ScreenCaptureKit**（通过系统内容共享选择器选「整个屏幕」，`capturesAudio = true`，`sampleRate = 48000`，`channelCount = 1`，只注册 `.audio` 输出，**不用麦克风**）。
- 识别：与 PC / 安卓版相同的音频指纹（STFT → 峰值 → 哈希 → 投票）和 19,302 条语音索引（`WVDSubtitle/WVDData/Index/`，与安卓 APK 同一份）。阈值 / 去重 / 停留时间与 PC 版一致（2.2 s 窗口、0.25 s 步长、VAD 0.004、FAST_VOTES 22、ACC_TOTAL 25、停留 = 语音时长 + 3.5 s）。
- 显示：**画中画（PiP）卡片**（`AVPictureInPictureController` + `AVSampleBufferDisplayLayer`，自绘「名字 / 日文 / 中文」），可浮在游戏之上；App 内也有预览。iOS 系统不允许跨 App 透明悬浮窗。
- 资源目录叫 `WVDData/`（**不能叫 `Resources`**：Apple 的 Bundle Structures 规定 iOS app bundle 不能含自定义的 `Resources` 文件夹，否则安装时报 `IXErrorDomain Code=13 / Missing bundle ID`）。
- 已知限制：iOS 的 ScreenCaptureKit 只能拿到**系统混音**（没有按 App 过滤），别的 App 也在放声音时会混进来；需要 **iOS/iPadOS 27+** 真机（模拟器没有 ScreenCaptureKit）。

## 下载

- **`ios/wvd_subtitle_ios_v0.1_unsigned.ipa`**（约 52 MB，**未签名**）——需要用自己的 Apple ID 签名安装（见下）。
- 也可以用 GitHub Actions 自行重新构建（见「构建」）。

## 安装到 iPad / iPhone（iLoader，Windows 电脑 + 数据线）

需要：Windows 电脑、数据线、一个 Apple ID（免费个人账号即可；**7 天后过期**，到期重新装一遍）。系统需 **iOS / iPadOS 27 及以上**。

**第 1 步：打开开发者模式**（在 iPad 上）
1. 打开「设置」→「隐私与安全性」。
2. 找到「开发者模式（Developer Mode）」。
3. 开启开关。
4. 按提示重启 iPad。
5. 重启后选择 Enable，并输入密码确认。

**第 2 步：用 iLoader 安装**
1. 电脑上安装 **iLoader**（开源侧载工具，https://iloader.app），登录自己的 Apple ID。
2. 用数据线连着 iPad（首次连接时在 iPad 上点「信任此电脑」）。
3. iLoader 的 **iDevice** 处选择连接的设备。
4. 选 **import ipa**，选中 `ios/wvd_subtitle_ios_v0.1_unsigned.ipa`，安装。

**第 3 步：信任开发者证书**（在 iPad 上）
- 打开「设置」→「通用」→「VPN 与 Device Management」，在里面找到这个 App 对应的开发者证书，点进去选**信任**。

**第 4 步：使用**
1. 打开「WVD 实时字幕」，等「索引」显示「已加载 19302 条台词…」。
2. 点 **开始捕获（全屏）** → 系统弹窗里选「整个屏幕」→ 允许。
3. 点 **显示画中画**（或直接切到游戏，系统会自动浮出 PiP 小窗）→ 打开游戏正常玩，角色说话时 PiP 卡片显示「名字 / 日文 / 中文」。

> 其他工具（Sideloadly / SideStore / AltStore 等）安装同一个 IPA 也可以；若用 Sideloadly/iLoader 遇到安装报错，先看 IPA 里是否含 `Resources/` 文件夹（本包已改名为 `WVDData`，不应再有此问题）。

## 关于「全屏录制」授权的隐私说明

- Apple 的 ScreenCaptureKit 文档分别提供**音频捕获设置**（`SCStreamConfiguration.capturesAudio`、`sampleRate`、`channelCount` 等）和**音频输出接口**（`SCStreamOutputType.audio`）；系统也明确要求必须通过**内容共享选择器**（`SCContentSharingPicker`）取得用户授权。
- 也就是说，用 ScreenCaptureKit 就必须在系统弹出的选择器里选「整个屏幕」——这看起来像是要「全屏录制」，**可能会让用户对隐私感到冒犯**。
- 实际行为：本 App 只注册音频输出（不注册 `.screen` 画面输出），不保存画面、不联网上传；音频只在本机内存中做指纹比对。Info.plist 只有 `NSScreenCaptureUsageDescription` 说明，不申请麦克风权限。

## 使用步骤 / 验证项

1. 打开 App，等「索引」显示「已加载 19302 条台词…」（日志里会打出 `数据目录: …/WVDData (存在: true)`、`加载索引: …/WVDData/Index`、`索引就绪: …`）。
2. 先点 **自检（离线，不需要捕获）**：用内置的 2.2 s 测试音频跑匹配，应显示 `PASS ✓`（query hashes 与安卓/PC 逐位一致、`700901011 votes=743`、engine 命中 凛音）。这一步不需要录屏授权。
3. 点 **开始捕获（全屏）** → 系统弹窗里选「整个屏幕」→ 允许（之后看第 2 节「音频流」是否有 缓冲数/采样率 48000/RMS 变化；切到游戏前不要离开本页）。
4. 点 **显示画中画**（或直接切到游戏）→ 角色说话时 PiP 卡片显示「名字 / 日文 / 中文」。
5. 验证项：缓冲数是否持续增长、采样率 48000、声道 1、最大间隔；分析步数 / 命中次数 / 匹配耗时（约 100–300 ms 一步）；WAV 录制（开始录制前 3 秒也录入，可分享导出）；切到别的 App/桌面后缓冲数是否继续涨；回到游戏是否恢复；PiP 启动时游戏声音是否正常。
6. 第 5 节可切「横幅样式（3:1）」（PiP 会先关再开以应用尺寸）。

## 构建（GitHub Actions，无需 Mac）

仓库根目录的 `.github/workflows/build-ios-ipa.yml`（工作目录 `ios/`）在 GitHub 的 `xcode-27` 运行器上用 XcodeGen + xcodebuild 编译**未签名** IPA，并作为 artifact 上传。推送 main 或手动 Run workflow 触发。

本地（有 Mac + Xcode 27）：
```sh
brew install xcodegen
cd ios
xcodegen generate --spec project.yml
open WVDSubtitle.xcodeproj   # 选自己的 Team 运行到 iOS 27 真机
```

## 目录（`ios/`）

| 路径 | 说明 |
|---|---|
| `wvd_subtitle_ios_v0.1_unsigned.ipa` | 未签名安装包（用 iLoader / Sideloadly / SideStore 等自签安装） |
| `WVDSubtitle/Sources/Matcher.swift` | 指纹匹配（Java `Matcher.java` 的 Swift 移植，逐位一致） |
| `WVDSubtitle/Sources/Engine.swift` | 实时匹配状态机（`SubtitleService.analyzeLoop` 的移植：环形缓冲、VAD、fast/accumulated 判定、按出现时刻去重） |
| `WVDSubtitle/Sources/CaptureManager.swift` | ScreenCaptureKit 全屏捕获（`.audio` 输出、无麦克风） |
| `WVDSubtitle/Sources/AudioIO.swift` | CMSampleBuffer → 单声道 Float32、RMS/峰值；16-bit WAV 录制 |
| `WVDSubtitle/Sources/Models.swift` | 字幕卡片绘制（CoreGraphics → CVPixelBuffer）、PiP 管理器 |
| `WVDSubtitle/Sources/AppModel.swift` | 状态、指标、日志、自检、WAV 录制、调试钩子、WVDData 路径定位 |
| `WVDSubtitle/Sources/WVDSubtitleApp.swift` | SwiftUI 界面（捕获/指标/识别/录制/画中画/预览/日志） |
| `WVDSubtitle/WVDData/Index/` | fp_hashes / fp_offsets / fp_cids / fp_frames / lines.tsv（与安卓 APK 相同） |
| `WVDSubtitle/WVDData/SelfTest/` | 自检用 2.2 s 音频 + 安卓/PC 生成的参考 query hashes |
| `WVDSubtitle/Info.plist`、`WVDSubtitle.entitlements` | Bundle ID `com.wvd.subtitle.ios`，version 0.1 (2)，`UIBackgroundModes = [screen-capture, audio]` |
| `project.yml` | XcodeGen 工程描述（iOS 27.0，bundle id `com.wvd.subtitle.ios`） |

## 调试

- 启动参数/环境变量：`WVD_SELFTEST=1`（启动后自动跑自检）、`WVD_DEBUG_CUE=700901011`（启动 3 秒后显示该 cue 的字幕，验证 PiP 卡片）。
- 代码只用公开 API；未申请麦克风权限，Info.plist 只有 `NSScreenCaptureUsageDescription`，`UIBackgroundModes = [screen-capture, audio]`（`audio` 是画中画所需；`screen-capture` 让全屏捕获在后台继续）。

## 说明

- 语音与文本来自游戏内资源，仅供学习交流，版权归原作者 / 发行方所有。
