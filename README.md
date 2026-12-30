# WVD 游戏内语音实时字幕（Wizardry Variants Daphne）

《巫术变体：达芙妮》（Wizardry Variants Daphne）的**游戏内语音实时字幕**：游戏里角色说话时，屏幕下方自动弹出「角色名 + 日文原文 + 中文译文」。

**不读游戏内存、不用语音识别**：直接采集**游戏进程**的音频输出，与 79 张角色语音表 + 露露娜蒂（9 张剧情语音表）共 19,650 条语音的**音频指纹**比对，实时认出是哪一句。

> 本仓库只放这份说明；程序本体在 [Releases](../../releases) 里下载。

## 下载与使用

1. 到 **Releases** 页面下载 **`wvd_voice_subtitle.zip`**（约 148 MB），解压得到 `wvd_voice_subtitle\` 文件夹。
2. 双击 **`wvd_subtitle.exe`**（Windows，**不需要装 Python**）。
3. 打开游戏，正常玩即可：角色语音出现时浮窗会显示角色名、日文原文和中文译文；没有台词时显示「——」，表示程序仍在运行（不会自动隐藏）。
4. 浮窗置顶、可拖动；**拖动窗口的边或角可以调整大小**（位置和大小会被记住，下次启动沿用）。按 `Esc` 或点右上角 `✕` 退出。

- **只监听游戏进程** `WizardryVariantsDaphne.exe`（按 exe 名匹配，不写死路径/地址）：浏览器、音乐等其它程序的声音不受影响。游戏没开或重启会自动等待 / 重新绑定。
- 识别延迟约 0.5 秒；字幕停留时长 = 语音时长 + 3.5 秒（说完后约再停 3 秒，最短 3.5 秒）。同一句台词再次出现会再次显示。
- 需要 **Windows 11 或 Windows 10 2004 及以上**（进程级 WASAPI 回环）；更低版本会退回整机回环（无法隔离其它程序的声音）。
- 首次启动会稍微慢一点（单文件 exe 要解压到临时目录，约几秒）。

### 安卓版（测试版）
- 安装包在仓库的 [`android/`](android/) 目录：**`android/wvd_subtitle_android_v1.4.apk`**（约 64 MB，Android 10 及以上，免 Python；用系统的音频回放捕获只抓游戏 `jp.co.drecom.wizardry.daphne` 的声音，浮窗显示字幕）。
- 安装、用法、限制见 [`android/README.md`](android/README.md)。
- v1.1：应用内可调**字幕框大小（50%–100%）与不透明度（20%–100%）**，实时生效并自动保存；浮窗带圆角描边。
- v1.2：台词修正（重打包）——与 PC 版 v1.2.0 同源，主要更新了**柚奈壬姬**与**雅蓓妮斯**的日文原文与中文译文。
- v1.3：新增 NPC **露露娜蒂**在游戏里没有文本的 348 条语音（9 张剧情语音表；与语音查看器 / PC 版 v1.3.0 同步），指纹索引 19,302 → 19,650 条。
- v1.4：台词修正 64 条（7 张表）——与 PC 版 v1.3.1 同源：**菲利希娅**（4_0846）、**银莲**（4_0842）、**凛音**（4_0820）、**莉娜莉亚**（4_0841）、**夏莉莉妮雅**（4_0830）、**尤尔萨**（4_0835）、**影狼**（4_0843）的日文原文与中文译文。

### iOS 版（测试版，iOS / iPadOS 27 及以上）
- 安装包在仓库的 [`ios/`](ios/) 目录：**`ios/wvd_subtitle_ios_v0.1_unsigned.ipa`**（约 52 MB，**未签名**；iOS/iPadOS 27.0 及以上真机，免 Python）。
- 用 **ScreenCaptureKit** 捕获系统音频（只注册 `.audio` 输出、**不用麦克风**），识别与 PC / 安卓版相同的指纹库，字幕以**画中画（PiP）小窗卡片**显示在游戏上方（iOS 不允许跨 App 透明悬浮窗）。
- 源码、构建方式、详细说明见 [`ios/README.md`](ios/README.md)。

**安装（Windows 上用 iLoader，需自备 Apple ID）**
1. 先打开 iPad / iPhone 的「开发者模式」：打开「设置」→「隐私与安全性」→ 找到「开发者模式（Developer Mode）」→ 开启开关 → 按提示重启 → 重启后选择 Enable，并输入密码确认。
2. 电脑安装 [iLoader](https://iloader.app)，登录自己的 Apple ID，用数据线连着 iPad。
3. iLoader 的 iDevice 处选中连接的设备，选择 **import ipa**，选 `ios/wvd_subtitle_ios_v0.1_unsigned.ipa` 安装。
4. 装完在 iPad 的「设置 → 通用 → VPN 与 Device Management」里找到对应的开发者证书，选**信任**。
5. 打开「WVD 实时字幕」：点「开始捕获（全屏）」→ 在系统弹窗里选「整个屏幕」→ 点「显示画中画」→ 切回游戏即可。
   （注意：免费 Apple ID 签名的 App 7 天过期，到期需重新用 iLoader 安装；其他工具如 Sideloadly / SideStore / AltStore 装同一 IPA 也可以。）

**关于全屏录制权限（隐私说明）**
- Apple 的 ScreenCaptureKit 文档分别提供**音频捕获设置**（`SCStreamConfiguration.capturesAudio` 等）和**音频输出接口**（`SCStreamOutputType.audio`）；系统也明确要求必须通过**内容共享选择器**（`SCContentSharingPicker`）取得用户授权。
- 换句话说，用 ScreenCaptureKit 就必须在弹出的系统选择器里选择「整个屏幕」——这看起来像是要「全屏录制」，可能会让人担心隐私问题。实际上本 App 只读取音频流（不注册屏幕画面输出）、不保存画面、不联网上传；音频只在本机内存里做指纹比对。

### 更新
- 双击 `wvd_updater.exe`：会到 GitHub Release 检查最新版本，有新版本时自动下载并覆盖 `wvd_voice_subtitle\`（浮窗位置/大小等本地设置保留）。
- 更新前先关闭正在运行的字幕程序（浮窗上按 `Esc` 或点右上角 `✕`）。

## 文件（zip 内）

| 文件 | 说明 |
|---|---|
| `wvd_subtitle.exe` | 独立版启动器（PyInstaller 单文件，免 Python）；要放在 `wvd_voice_subtitle` 文件夹里双击 |
| `wvd_updater.exe` | 更新器：检查 GitHub Release 并自动下载覆盖（PyInstaller 单文件，免 Python） |
| `version.txt` | 当前版本号 |
| `overlay.py` | 置顶半透明字幕浮窗（tkinter，单 Canvas 自绘；窗口位置/大小存 `overlay_geom.json`） |
| `live_match.py` | 实时匹配：每 0.25 秒查最近 2.2 秒音频 → 出 cue |
| `match_engine.py` | 音频指纹查询匹配 |
| `proc_loopback.py` | 进程级 WASAPI 回环采集（`ActivateAudioInterfaceAsync` + `VAD\Process_Loopback`） |
| `fp_index.npz` / `fp_meta.json` | 19,650 条语音的音频指纹索引（约 116 MB） |
| `subs/` | 字幕文本：`<表号>.json`（每条的日文原文 + 中文译文），与语音查看器项目同源 |
| `README.md` | 本说明 |

源码（`.py`）一并放在 zip 里，方便查看 / 自行运行（需要 Python 3 + `pip install numpy pyaudiowpatch comtypes`，然后 `pythonw overlay.py`）。

## 原理（简述）

1. 用 Windows 的进程级 WASAPI 回环（`ActivateAudioInterfaceAsync("VAD\\Process_Loopback")`）只录 `WizardryVariantsDaphne.exe` 的音频输出。
2. 每 0.25 秒取最近约 2.2 秒的 48 kHz 单声道音频做 STFT，取时频峰值，按「频率 bin + 频率差 + 时间差」生成哈希，到 19,650 条语音预先建好的指纹索引里投票。
3. 票数集中到某条语音（且明显超过第二名）就显示它的角色名 + 日文原文 + 中文译文；按「这一句出现的起始时刻」去重，同一句再次说起会再显示。

## 说明

- 识别 79 张**角色语音表**（战斗、城镇、待机等 4_0xxx 语音，19,302 条）+ NPC **露露娜蒂**在 9 张剧情语音表里没有文本的 348 条语音；其余剧情语音（4_5xxx 中有台词、复用「ワンボイス」池等）不在库中，不会出现字幕。
- 日文原文与中文译文由本地模型完成（faster-whisper 本地听写 + 人工意译），与 [wvd-voice-viewer](https://github.com/jl77saka/wvd-voice-viewer) 同源；欢迎提 Issue 纠错（写明角色名、条目编号、问题）。
- 语音与文本均来自游戏内资源，仅供学习交流；版权归原作者 / 发行方所有，请勿用于商业用途。如有侵权请联系删除。
