# 自建回声消除与抑制（AEC + AES）：先拿到 AI 自己的声音

> MIC-107 调研，2026-11-29。基线 self-dev `aefa48510`。
> 参考实现：`fix/mic-source-unify` 线的 `AecSupport.kt` / `AecReference.kt` / `SoftwareAec.kt` /
> `EchoTone.kt` / `MicSource.kt`，真机清单 `fix/mic-source-unify:docs/testing/voice-aec-field-probe.md`。
> 设备：Xperia `XQ-CQ72`（序列号 `QV770CNME9`，Android 14 / SDK 34，build `64.2.A.2.224`，2026-11-29
> 无线 adb 复核）、Pixel 4（Android 13，USB）。
> 本件回答"要怎么做"，不改代码；落地拆给 MIC-99（AEC 双路）和一个新的**播放侧**任务。
> 规范依据：`docs/design/fork-modularity-standard.md`（R1–R10）、`docs/design/fork-seams.md` 第 05 行。

## 0. 结论

> 术语：你写的 AES 按声学回声抑制（Acoustic Echo Suppression）理解——用增益/掩蔽压掉回声，
> 和 AEC（自适应滤波减掉回声）是两件事。本方案两层都做，AEC 在前、AES 在后。

1. **"自带的 AEC 不起作用"不是开关没打开，而是它拿不到 AI 的声音。** Android 的
   `AcousticEchoCanceler` 是挂在**采集端**（`AudioRecord` 的 audio session/音源）上的效果器，
   它把哪一路播放当参考由厂商 HAL 决定，Android 层没有保证"应用自己的媒体播放"也算进去。
   本 App 的 AI 声音正好全是媒体用法：Edge/自定义音源走 `ClipPlayer`（`MediaPlayer`，
   `USAGE_MEDIA`），系统 TTS 在引擎里合成，DeepSeek 走 `PcmStream` 也已被 MIC-101 改成
   `USAGE_MEDIA`。你在 Xperia 上的反馈（"自带的"开了也自打断）与 fix 线的诊断一致：
   effect 报"已启用"不等于它真在消，更不等于它消的是我们的媒体播放。
2. **self-dev 现在这段时间没有软件 AEC 兜底。** MIC-101 为音量键把 `PcmStream` 的呼叫流从
   `USAGE_VOICE_COMMUNICATION` 改成 `USAGE_MEDIA`（这一改动本身是对的，Pixel 4 上通话音量
   才推得动），但接管回声的软件 AEC（MIC-99）还在 backlog、未移植。于是 DeepSeek 声音连
   "可能被 HAL 参考到"的机会也没了；Edge/系统声音则从来没有过。
3. 自建模块分三段，**顺序不能反**：① 拿到播放参考（必须；没有参考，滤波器再好在日志里也是
   `frames:0 / alignedFrames:0`）；② 线性 AEC 消掉可预测的那部分；③ AES（残余抑制/门控保底）
   压住扬声器非线性与混响尾巴，让"自己打断"不再由残余能量触发。
4. 拿参考的唯一稳法：**通话里所有 AI 声音都变成"先解码成 PCM → 喂参考 → 再写 `PcmStream`"**。
   Edge/自定义（mp3/wav）用 `MediaExtractor` + `MediaCodec`；系统 TTS 用
   `TextToSpeech.synthesizeToFile()` 落文件再走同一条解码路；DeepSeek 本来就是 PCM。
5. 建议验收：外放 15–30 秒长句连续 3 次，`speechStart.over=true` 计 **0 次**；本人插话仍能在
   600 ms 内打断；关掉软件 AEC 后问题能复现（证明根因是参考，不是声纹/门槛）。

## 已确认（带证据）

**播放路径（self-dev 实测代码）**

| 音源 | 播放实现 | usage | 能否在 App 内拿到 PCM |
|---|---|---|---|
| DeepSeek 语音 | `speech/speech_out.dart` → `dsh/speech` `PcmStream`（`call=true`） | `USAGE_MEDIA`（MIC-101 改；上游原本 call 流为 `USAGE_VOICE_COMMUNICATION`） | **能**：`PcmStream.write()` 的入参就是 PCM |
| Edge / OpenAI 兼容 / 自定义 HTTP | 每句取成文件 → `dsh/companion_voice` → `CompanionVoicePlugin.play()` → `ClipPlayer`（`MediaPlayer`，`CONTENT_TYPE_SPEECH`） | `USAGE_MEDIA` | 不能，只拿到已编码文件 |
| 手机自带 TTS | `CompanionVoicePlugin.speak()` → `TextToSpeech` | 由 TTS 引擎决定 | 不能，PCM 在引擎进程里 |
| 提示音 | `SpeechPlugin` 的 `PcmStream` | `USAGE_MEDIA` | 能 |

**采集与判决**

- `speech/CallCapture.kt`：`VOICE_COMMUNICATION` 采集，能开就开
  `AcousticEchoCanceler` + `NoiseSuppressor`；`echoCancelled` 只表示 effect 读回成功
  （fix 线的 `AecSupport` 证明这不够，还有 HAL 层与 13/14 差异）。
- `nativemedia/SpeechGate.kt`：播放期门槛 = `max(噪声底 + 24 dB（无 AEC 时 30 dB）, -40 dBFS)`，
  连续 200 ms 才判开口，播放前 400 ms 不判。外放满音量时回声很容易越过 `-40 dBFS`，
  这个保底挡不住（源码注释里原话："loud speaker without a working echo canceller can still
  trip it"）。
- 判开口后 `SpeechPlugin.captureListener.onSpeechStart(overPlayback=true)` → 先 `duck`/停播，
  再 `speechStart` 给 Dart 走两段式打断——这就是"自己把自己打断"的链路。
- `companion_voice` 在通话中已经会通过 `SpeakerOut(onPlaying:)` → `callPlaying{on}` 把
  "别人在放音"告诉原生，所以门槛切到播放期分支是通的；问题在回声本身没被消掉。

**Xperia 上的实测（fix 线，2026-11-24/25 + 2026-11-29 设备复核）**

- 设备本身（2026-11-29 无线 adb 复核）：`XQ-CQ72`，**Android 14（SDK 34）**，build `64.2.A.2.224`；
  早期交接写的 "Android 13" 已过时。系统效果库里有 Qualcomm Fluence 的 AEC/NS
  （`dumpsys media.audio_flinger` 的 `audio_pre_processing`）；未通话时没有活动 effect chain。
- **一次真实通话的抓取（2026-11-29 12:25–12:27，无线 adb）**：AI 声音是 `MediaPlayer`，
  `usage=USAGE_MEDIA / content=CONTENT_TYPE_SPEECH / 24000 Hz mono`（`dumpsys audio`），
  `VqeService` 记录对应输出 AudioTrack session `1137 / 1145 / 1153`；采集是 16 kHz mono 的
  `audio-record-voip`，session `1113`，uid/pid `10497/12588`（本 App）。`dumpsys
  media.audio_flinger` 的 `Input thread … type 3 (RECORD)` 上挂着 `1 Effect Chains /
  2 effects for session 1113：Acoustic Echo Canceler + Noise Suppression`（12:26:38、12:26:54、
  12:27:10 三次快照都在）；路由 `setCommunicationRouteForClient … type:speaker`（外放）。
  **所以这台 Android 14 上系统 AEC/NS 确实挂进了录音线程，不是"没开"**——问题只能出在
  "它消的是不是这条媒体播放"或残余/门限。拆链时 HAL 还报了 `pal_add_remove_effect … status
  -22` 与 `EffectHAL … SET_CONFIG Invalid argument`，说明 HAL 侧效果链路并不完全干净，
  不能把"链上有 AEC"当成"消得掉"。
- 手机上装的是 1.4.1（versionCode `11290141` = 2026-11-29 01:41 构建，早于 02:21 的 MIC-101 音量
  修复，也没有软件 AEC）。这次通话是否仍"自己打断"需听感确认（D5）；若仍复现，"AEC 在链上
  也不够用"就成了下一步做软件 AEC 的直接依据。
- `VOICE_COMMUNICATION` 人声峰值曾只有 **−74.1 dBFS**，同一麦克风走 `VOICE_RECOGNITION`
  是 **−20.8 dBFS**（差 53 dB）；`MIC` 又在两者之间。所以 fix 线在软件 AEC 模式下固定用
  `VOICE_RECOGNITION` + 自建消除，不挂系统 effect，避免两套消除器打架。
- 软件 AEC 已经在 `PcmStream.write()` 前喂参考、`CallCapture` 里消除；`SoftwareAecTest`
  （100 ms 人造回声、削减 >10 dB、对齐 ±5 ms、无播放时逐字节不变）**离线全绿**。
- 但 AI 一说话，日志就是 `softwareAec frames:0 / alignedFrames:0`：**AI 语音不经过
  `PcmStream.write()`**。这是 MIC-99 里的 D4，也是本方案要解的核心。
- 同一轮还发现另一条自打断路径：`SpeakerGate` 把播放期的回声残差判成 `OTHER`、
  分数 ≈0.09，低于 `reject` 但 `allowOthers=true` 时直接放行 → `speechStart over:true`。
  fix 线已加"播放期低分 OTHER 当回声拦掉"。它说明**声纹不能替代 AEC**，只能做补强。
- 系统 AEC 开着时的通话 A/B（同机型、同音量、软件 AEC 关）fix 线**没有做完**（11-24 晚的
  双包对比因 TTS 没出声作废），所以"系统 AEC 在本机到底消了多少"仍是未取证项；
  M2 的 A/B 要把它补齐，别把机制推断当结论。

**为什么换 usage 之后更依赖自建**

- 上游 `PcmStream`：`if (call) USAGE_VOICE_COMMUNICATION else USAGE_MEDIA`。
  MIC-101 改成一律 `USAGE_MEDIA` 换来了音量键正确（Pixel 4：`voice_communication` 在 HAL 里
  固定增益，音量 7 与 1 输出都 −33 dB），代价是这条流更难被 HAL 的 AEC 参考到。
  代码注释已经写明："软件 AEC 直接从写入前的 PCM 取参考，不依赖 usage 或 HAL remap"——
  也就是说这份依赖是有意为之，但软件 AEC 还没落地。

## 已排除（别重走）

- **只把系统 AEC/NS 打开**：本机实测它们确实挂在录音线程的 effect chain 上（session 1113，
  AEC + NS），不是你"没开"；13/14 还有 effect 空壳、HAL 内建两种路径，挂在链上 ≠ 消得干净。
  `AecSupport` 的四层诊断可以继续用来"说明状态"，不能当解决方案。
- **只提高播放期门槛**：已经从 15 dB 提到 24/30 dB、−40 dBFS 绝对下限、200 ms 持续、
  400 ms 静默期；再抬就会把真人插话一起挡掉，而满音量回声仍可能越线。门槛是保底，不是消除。
- **用 `AudioPlaybackCapture` 抓自己 App 的播放当参考**：需要 `MediaProjection` 用户授权
  （通话中弹授权不可接受）、API 29+ 而 App `minSdk = 26`，且它抓的是系统混音、含别的 App，
  参考不干净、还多一层延迟。见[官方文档](https://developer.android.com/media/platform/av-capture)。
- **从 `MediaPlayer` 的时间戳/缓冲推算参考波形**：只能知道"放到哪一毫秒"，拿不到样点，
  自适应滤波器无法工作。
- **直接搬 WebRTC AEC3 原生库**：仓库现在没有 native 构建链（fix 线选 NLMS 的理由就是
  这个）；先修参考，再评估滤波器，否则是给 0 帧的输入换更高阶的算法。
- **只靠声纹挡回声**：TTS 的声音不是本人，看起来能过滤；但 fix 线实测 `OTHER score≈0.09`
  被放行就是反例，且 MIC-97/98 还没落地、模板缺失时是直通。声纹只能在 AEC 之后加一道。

## 方案

### 1. 播放侧统一：`CallVoicePcmPlayer`（新，A 区）

通话里"AI 的所有声音"只走一条路：**解码 → 喂参考 → 写 `PcmStream`**。

```
文件/文本 ──► 解码到 PCM ──► AecReference.feed(rate, pcm) ──► PcmStream.write(pcm)
                   │                                              │
                   └── 采样率：Edge 24k / 系统 TTS 视引擎 / DeepSeek 24k     └── 现有 AudioTrack（USAGE_MEDIA）
```

- **Edge/OpenAI/自定义文件**：`MediaExtractor` 选音轨 → `MediaCodec` 解码（mp3/wav/ogg 都能）
  → 按原采样率写 `PcmStream`；参考用同一份 PCM（`AecReference` 内部 24k→16k 带低通重采样，
  已有实现）。不要再用 `ClipPlayer` 播"通话中的回答"。
- **系统 TTS**：`TextToSpeech.synthesizeToFile()` 先落 wav，再走同一条解码/播放路。
  首句会多一次合成落盘延迟（预计 200–600 ms，需真机量）；引擎不支持落文件时回退到
  "无参考模式"（见 §4）。
- **DeepSeek**：已在 `PcmStream.write()` 前喂参考，不动。
- **非通话**（朗读、伙伴小屋）：继续用 `MediaPlayer`/系统 TTS，零改动——没有麦克风，不需要参考。
- 生命周期与现有 `SpeechPlugin` 对齐：一条流、`open/write/end/stop`、`callPlaying` 同步；
  播放开始 `SoftwareAec.begin()`、结束 `end()`；被打断/静音时立刻清参考，避免拿旧参考减新采集。

### 2. 对齐：用 `AudioTrack` 的播放头，不用盲搜 20–400 ms

- `PcmStream` 已经有 400 ms 缓冲 + 硬件时延。参考环按"写入时刻"存 PCM，取参考时用
  `AudioTrack.getTimestamp()`（帧位置 + 单调时钟）算"当前真正从扬声器出来的那一帧"，
  再回退一个固定的声学传播量（0–5 ms）就是采集帧该对齐的位置。
- 现有 `AecReference` 的归一化互相关（20–400 ms）保留作**兜底与在线校验**：timestamp 可信时
  只需在 ±20 ms 内微调，锁定更快、误锁更少；timestamp 不可用（老设备/异常）再退回全窗搜索。
- 采样率与帧长统一到 16 kHz / 20 ms（`SpeechGate.FRAME_MS`），参考按 20 ms 块取，避免每帧
  重新对齐。Xperia 上必须用 `EchoTone`（200 Hz→3.5 kHz 扫频、满媒体音量）实测校准一次，
  结果记进诊断页（`delayMs`）。

### 3. 线性 AEC：先搬 fix 线，再决定要不要升级

- 基线：1024 阶 NLMS（64 ms），双讲时降步长（相关系数 <0.35 时步长 ×0.15），逐采样推进。
  对手机外放→麦克风的直达路径 + 早期反射够用，CPU 是几百次乘加/采样（可接受）。
- 若 Xperia 上稳定态 `gainDb` 只有 3–6 dB：先加阶数到 2048–4096（128–256 ms）并做分块
  （PBFDAF）再看；仍不够再评估 SpeexDSP（`speex_echo_state_init`，BSD，纯 C、约几十 KB）
  或 WebRTC AEC3 的 native 引入。**不要一步跳到 native**：先证明参考与对齐是对的。
- 双讲保护沿用：相关系数低时降步长，不在近端说话时学回声；AES 只处理与参考相干的部分。

### 4. AES（残余抑制）与兜底

"自建 AES"这一半建议分三层，先保证不误判、再压残余：

1. **相干残余抑制（主路）**：对每帧做 STFT，用参考谱估计残余回声功率，乘 Wiener/谱减增益
   `g = clamp(1 - α·|Ŷ|² / |E|², gMin, 1)`；只在"有参考且在播放"时启用，平滑 + 下限
   （避免吞字）。近端相干度低（双讲）时把 α 调小或旁路。
2. **播放期门限保底（已有）**：`SpeechGate` 的 24/30 dB 分支、200 ms 持续、400 ms 静默期；
   软件 AEC 生效时把 `echoCancelled=true` 传给 gate，走 24 dB 分支。
3. **无参考时的半双工（必须有的诚实回退）**：系统 TTS 落文件失败、参考为空、或用户把
   软件 AEC 关掉时，播放期间直接锁住 `START`（代价是外放时不能插话），或在通话设置里
   明说"外放时暂不支持插话"。宁可少一个插话，不要"说到一半自己停"。

**关闭时行为（R4）**：`software_aec=false` → 不喂参考、不跑滤波器，回到系统 AEC + 现有
播放期门槛；与上游相比只多一个开关，默认值建议：有参考（Edge/DeepSeek/系统 TTS 落文件成功）
时默认开，参考不可用时自动进入半双工，不假装在工作。

### 5. 代码落点（按 R1–R3）

| 区 | 文件 | 说明 |
|---|---|---|
| A 自有 | `speech/AecReference.kt`、`SoftwareAec.kt`、`AecSupport.kt`、`EchoTone.kt`、`VoiceProbe.kt`、`AesSuppressor.kt`（新） | 滤波器、参考环、残余抑制、诊断、测试音、取证 |
| A 自有 | `nativemedia/CallVoicePcmPlayer.kt`（新） | 文件解码 → PcmStream；`TextToSpeech.synthesizeToFile` 的落盘与清理 |
| A 自有 | `ui/settings/aec_diagnostics_page.dart`、`test/.../SoftwareAecTest.kt`、`AesSuppressorTest.kt` | 开关、`delayMs/gainDb/correlation/frames` 读数；离线合成信号断言 |
| B 挂点 | `PcmStream.write()` 一处 `fork(aec)` 喂参考；`CallCapture.kt` 在 `micGain`/电平/判决**之前**过 AEC（时序敏感，登记表已列） | |
| B 挂点 | `CompanionVoicePlugin`：通话中把 `play`/`speak` 交给 `CallVoicePcmPlayer`（由 Dart 传 `call` 标志，不靠猜） | 不改非通话行为 |
| 通道 | 新 `dsh/aec`：`status` / `set {enabled}` / `probe`；不往 `dsh/speech` 加方法（R3） | 开关状态存 fork 自己的键 `software_aec`，不进 `CallSettings`（R5） |
| Dart | `speech/speech_out.dart` / `companion_voice.dart` 只加"通话中走 PCM 路"的分支，不改上游队列 | |

## 落地顺序与验收

- **M1 参考打通（不动 DSP）**：Edge 文件解码 → `PcmStream`；诊断页看到 `frames>0`，
  `play.pcm` 有数据。验收：一次 Edge 长句，中段不出现 `frames:0`。
- **M2 软件 AEC 上线**：搬 `AecReference` + `SoftwareAec`，按上面的 timestamp 对齐；
  `SoftwareAecTest` 全绿 + Xperia `gainDb > 6 dB`、`correlation > 0.5`。
- **M3 AES + 门控策略**：3 次 15–30 秒长句外放，`speechStart.over=true` 计 **0**；本人插话
  仍能打断（延迟 <600 ms）；他人插话按现有开关。
- **M4 系统 TTS 落文件 + 兜底**：`synthesizeToFile` 路径可用；引擎不支持时进入半双工；
  关掉软件 AEC 后问题复现（A/B）。
- 真机记录按 `fix/mic-source-unify:docs/testing/voice-aec-field-probe.md` §4 的表填：机型 / Android 版本 /
  音量档 / `delayMs` / `gainDb` / 相关 / 自打断次数 / 插话延迟 / 取证目录。

## 未解决 / 决策点

- **D1（播放侧改造范围）**：是否接受"通话中 Edge/系统 TTS 不再走 `ClipPlayer`"？代价是首句
  多一次解码/落盘与少量 CPU；收益是参考可用。建议接受。
- **D2（系统 TTS）**：`synthesizeToFile` 在 Xperia 自带引擎上是否稳定、首句延迟多少，未测；
  不稳定就只对 Edge/DeepSeek 做 AEC，系统 TTS 走半双工。
- **D3（算法）**：1024 阶 NLMS 是否够；不够时先加阶数还是直接引 SpeexDSP，等 Xperia 的
  `gainDb` 数据再定（现有数据只有离线合成信号）。
- **D4（与 MIC-97/98 的顺序）**：建议 AEC 先落地，声纹作为补强；顺序反了会重复踩"低分 OTHER
  被放行"的坑。
- **D5（待确认）**：已抓到一次通话的 AEC 链、路由与播放/采集 session，但还缺两件事：
  ① 这通里 AI 是否仍"自己打断"（听感确认，决定是"AEC 不够用"还是"这次没复现，要按音量/距离
  复测 3 次"）；② `gainDb`/ERLE 这类量化读数——当前装的 1.4.1 没有 AEC 诊断页，要等 MIC-99
  构建。M2/M3 的读数仍必须在 Xperia 上做，不能用 Pixel 4 代替。

## 参考

- [AcousticEchoCanceler](https://developer.android.com/reference/android/media/audiofx/AcousticEchoCanceler)
- [AudioPlaybackCapture 指南](https://developer.android.com/media/platform/av-capture) /
  [AudioPlaybackCaptureConfiguration](https://developer.android.com/reference/android/media/AudioPlaybackCaptureConfiguration)
- [AudioTrack.getTimestamp](https://developer.android.com/reference/android/media/AudioTrack#getTimestamp(android.media.AudioTimestamp))
- [TextToSpeech.synthesizeToFile](https://developer.android.com/reference/android/speech/tts/TextToSpeech#synthesizeToFile(java.lang.CharSequence,%20android.os.Bundle,%20java.io.File,%20java.lang.String))
- [SpeexDSP（BSD，echo canceller）](https://www.speex.org/docs/manual/speexdsp-manual/)
- 本仓库：`fix/mic-source-unify:docs/testing/voice-aec-field-probe.md`（fix 线）、`docs/design/fork-seams.md` 第 05 行、
  `docs/design/voice-speech.md` §6

## 2026-11-29 第一版落地（MIC-107）

用户拍板（当天通话实测确认仍自打断）：系统 AEC/NS 在链上也不够用，做软件 AEC。

**已落地（self-dev）**

| 文件 | 作用 |
|---|---|
| `speech/AecReference.kt` | 播放 PCM 环形缓冲、任意采样率→16 kHz、互相关对齐 20–400 ms |
| `speech/SoftwareAec.kt` | 1024 阶 NLMS + 双讲降步长；`callActive` 决定通话内文件播放走哪条路 |
| `nativemedia/CallClipPlayer.kt` | 通话中的外语音频用 `MediaExtractor`+`MediaCodec` 解成 PCM，**写 AudioTrack 前**喂参考；事件与 `ClipPlayer` 相同 |
| `speech/CallCapture.kt` | 采集帧在电平/判决之前过 `SoftwareAec.processCapture`；每 2 s 打一条 `SoftwareAec` 状态日志 |
| `speech/PcmStream.kt` | DeepSeek 流的 `write()` 前喂参考（与旧线一致） |
| `speech/SpeechPlugin.kt` | 通话开始 `begin()`、结束 `end()` 并打最终 `report()` |
| `companion/CompanionVoicePlugin.kt` | `callActive` 时通话内改走 `CallClipPlayer`，非通话仍是 `ClipPlayer`（R4） |
| `app/android/app/src/test/.../SoftwareAecTest.kt` | 100 ms 合成回声：削减 >10 dB、对齐 ±5 ms、无播放逐字节不变 |

**验证**：`testArm64DebugUnitTest --tests "*SoftwareAecTest"` **2/2 通过**；debug APK 构建成功并已无线安装到 Xperia（versionCode `11291242`）。**运行时效果待真机通话复测**，读数看 `logcat -s SoftwareAec`。

**真机根因（2026-11-29 14:39 日志，第三轮）**：自打断不是能量门，是 **Silero VAD（`nativemedia/NeuralGate.kt`）**
把 TTS 残余当人声。`SpeechGate` 日志：`speechStart over=true` 时 `micDb=-60 dBFS`、`refDb=-14 dBFS`、
`correlation=0`、`frames=0`——系统 AEC 已把媒体回声压到 −60，软件 AEC 没有相干参考可减，只能直通；
VAD 只看概率、不看电平，于是 −60 的残余也能开话。修复：播放期 VAD 判开口再加 `PLAY_LEVEL_DB=-42 dBFS`
下限（非播放期不变），并记录 `start level=`。**这台机器上真正治自打断的是这道电平门**；软件 AEC
在拿到相干参考前不参与，保留给系统 AEC 压不干净的其他机型。

**构建注意（2026-11-29 踩到）**：`flutter build apk` 不会生成 `runtime/out`；缺
`assets/runtime/manifest.json` 时 App 启动即报「App 内的运行环境包不完整」（`manifest:` 错误，
见 `app/lib/ui/engine/engine_status.dart`）。验证包必须先把 `runtime/out/arm64-v8a/{assets,jniLibs}`
准备好（release 构建由 `tooling/build-apk.sh` 校验，debug 不校验；本次是对照官方 1.4.1 release
包里同版本 runtime `r15-dsh0.2.2-rc.1` 补齐、`check_runtime_bundle.py arm64` 通过后，
用 `flutter build apk --debug --flavor arm64` 重建）。

**已知边界**：系统 TTS（`TextToSpeech`）拿不到 PCM，通话选系统音源时软件 AEC 自动直通；系统 AEC/NS 仍挂着（双层消除，待对比）；还没做 `AudioTrack.getTimestamp` 精确对齐与 AES 残余抑制，先看 NLMS 够不够；无声纹/UI 开关，默认通话即启用。

## 语音增强设置模块（2026-11-29，MIC-107）

这几个自研开关作为 **设置 › 语音** 一级页面里的独立分区「**通话增强**」，与朗读、识别方式、语音模型、实时字幕、语音通话并列，**不新增二级页面**：

| 控件 | 值 | 说明 |
|---|---|---|
| 语音增强（总开关） | 默认开 | 关掉 = 上游行为：系统 AEC、无播放电平门限、麦克风增益 1×、通话文件仍走 `ClipPlayer` |
| 软件回声消除 | 默认开 | 关掉只留系统 AEC（文件播放仍走 `CallClipPlayer`，保留压低/打断） |
| 回声门限 | −80…−20 dBFS，默认 −42 | 播放期 VAD 的开口下限；范围按用户要求放大 |
| 麦克风增益 | 1–8×，默认 1 | AEC 之后、电平/识别之前 |
| 测量人声范围 | 只测量 | 听 2.4 s，报 10/50/90 分位（如 −41…−23 dBFS，中位 −30）；**不改任何设置** |

**可插拔性**：A 区 `ui/settings/voice_enhance_section.dart`（整个分区）、`speech/voice_enhance_settings.dart`（自有存储键
`speech_enhance_v1`）、`speech/MicGainProbe.kt`、`nativemedia/CallAudioSettings.kt`；B 区只有
`voice_settings_page.dart` 里 `const VoiceEnhanceSection()` 一行、`SpeechPlugin.callStart` 的四个可选键
（`enhance`/`softwareAec`/`aecLevelDb`/`micGain`）、以及既有的 `CallCapture`/`NeuralGate`/`PcmStream`/
`CompanionVoicePlugin` 挂点。`CallSettings` 不再新增字段（上一版加过的三个已移出，遵守 R5）；
原生缺省值就是上游行为（`enhance=false`、无门限、增益 1），老调用方不传键也不变。

## MIC-99 是否还需要（2026-11-29 评估）

**按原计划不必再做。** MIC-99 的核心（D4 参考信号、软件 AEC 骨架、CallCapture 挂点、Xperia
自打断/插话验收）已由 MIC-107 在 self-dev 落地：参考来自 `CallClipPlayer` 的解码 PCM 和
`PcmStream.write`；`AecReference`/`SoftwareAec` 已移植并修正首帧发散；`CallCapture` 在电平/判决前
过 AEC；设置里有「通话增强」开关/门限/增益。真机结论：这台 Xperia 的系统 AEC 已把媒体回声压到
约 −60 dBFS，软件 AEC 没有相干参考（`frames` 0~1），自打断的根因是 Silero VAD 把 −60 当人声，
已用播放期电平门修好——AEC 并未参与。

MIC-99 里仍可能有价值、但都不必现在做的部分：

- `MicSource`：Xperia 上 VC 比 VR 低约 53 dB，若哪天识别明显听不清再做；
- `AecSupport` 四层诊断 / `EchoTone` / `VoiceProbe` / 诊断页：属于 MIC-103 取证体系；
- AES 残余抑制：还没有"系统 AEC 之后仍漏回声"的实测机型。

建议把 MIC-99 归档为 **superseded by MIC-107**；需要输入源或诊断时另开小任务，不再搬旧线整套。
