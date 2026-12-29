# WVD 游戏内语音实时字幕（Wizardry Variants Daphne）

《巫术变体：达芙妮》（Wizardry Variants Daphne）的**游戏内语音实时字幕**：游戏里角色说话时，屏幕下方自动弹出「角色名 + 日文原文 + 中文译文」。

**不读游戏内存、不用语音识别**：直接采集**游戏进程**的音频输出，与 79 张语音表共 19,302 条角色语音的**音频指纹**比对，实时认出是哪一句。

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
- 安装包在仓库的 [`android/`](android/) 目录：**`android/wvd_subtitle_android_v1.1.apk`**（约 66 MB，Android 10 及以上，免 Python；用系统的音频回放捕获只抓游戏 `jp.co.drecom.wizardry.daphne` 的声音，浮窗显示字幕）。
- 安装、用法、限制见 [`android/README.md`](android/README.md)。
- v1.1：应用内可调**字幕框大小（50%–100%）与不透明度（20%–100%）**，实时生效并自动保存；浮窗带圆角描边。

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
| `fp_index.npz` / `fp_meta.json` | 19,302 条语音的音频指纹索引（约 110 MB） |
| `subs/` | 字幕文本：`<表号>.json`（每条的日文原文 + 中文译文），与语音查看器项目同源 |
| `README.md` | 本说明 |

源码（`.py`）一并放在 zip 里，方便查看 / 自行运行（需要 Python 3 + `pip install numpy pyaudiowpatch comtypes`，然后 `pythonw overlay.py`）。

## 原理（简述）

1. 用 Windows 的进程级 WASAPI 回环（`ActivateAudioInterfaceAsync("VAD\\Process_Loopback")`）只录 `WizardryVariantsDaphne.exe` 的音频输出。
2. 每 0.25 秒取最近约 2.2 秒的 48 kHz 单声道音频做 STFT，取时频峰值，按「频率 bin + 频率差 + 时间差」生成哈希，到 19,302 条语音（3.4 GB WAV）预先建好的指纹索引里投票。
3. 票数集中到某条语音（且明显超过第二名）就显示它的角色名 + 日文原文 + 中文译文；按「这一句出现的起始时刻」去重，同一句再次说起会再显示。

## 说明

- 只识别 79 张**角色语音表**（战斗、城镇、待机等 4_0xxx 语音，19,302 条）；剧情语音（4_5xxx）不在库中，不会出现字幕。
- 日文原文与中文译文由本地模型完成（faster-whisper 本地听写 + 人工意译），与 [wvd-voice-viewer](https://github.com/jl77saka/wvd-voice-viewer) 同源；欢迎提 Issue 纠错（写明角色名、条目编号、问题）。
- 语音与文本均来自游戏内资源，仅供学习交流；版权归原作者 / 发行方所有，请勿用于商业用途。如有侵权请联系删除。
