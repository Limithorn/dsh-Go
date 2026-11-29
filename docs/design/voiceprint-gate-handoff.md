# 声纹门控：交接（MIC-97，2026-11-29）

> 自研分支（self-dev）重建声纹门控的交接。参考实现 = `fix/mic-source-unify`
> （fix 线的 7 篇交接里最相关的是 `voiceprint-handoff.md`——那边的问题定位
> 方法论与实测数据全部仍然有效，本文不重复，只记 self-dev 线的落地差异、
> 有意偏离与留给下一任务的决策点）。
>
> 规范依据：`docs/design/fork-modularity-standard.md`（R3 通道分家、R4 直通
> 不变量、R6 离线合成信号断言、R9 资产四件套、R10 本文档）。
> 挂点登记：`docs/design/fork-seams.md` 第 03 行。

---

## 一、已确认（带证据）

### 1. 落地形态：R3 分家后的通道与挂点

- **通道**：`dsh/voiceprint`（`speech/VoiceprintPlugin.kt`，Dart 面
  `nativemedia/voiceprint_channel.dart`）。方法名与 fix 线一致（configure /
  accept / enabled / available / describe / embed / isKnown），只换通道。
  **fix 线 voiceprint* 全挤在 `dsh/speech`（SpeechPlugin 45 方法）的形态没有
  重演**：self-dev 上 `SpeechPlugin.kt` 的声纹增量 ≈10 行（createGate 包一层
  + 条件 warmUp + onCutoffsChange 回调），`dsh/speech` 只留上游原方法 +
  `callStart` 的增量键。
- **判定事件**：`speechJudge` 走 `dsh/voiceprint` 自己的 `event` 回调，
  `dsh/speech` 的事件流不带任何声纹字段（fix 线是从 SpeechPlugin 借道发的）。
- **挂点**（全部打了 `fork(...)` 标记，`git grep "fork("` 可列全）：
  `DshFlutterEngine` 注册 1 行；`SpeechPlugin` 3 处；`CallCapture` 3 处
  （currentGate / bargeOffset 属性 / gate 创建行）；`TurnGate`/`SpeechGate`/
  `NeuralGate` 各一处 `bargeOffset`；Dart `speech_audio.dart` 2 处；
  `speech_fakes.dart` +1 参数（R7 只加不改）；`build.gradle.kts` testOptions
  1 处。
- **判定链照搬**：`KaldiFbank`（Kaldi 风格 fbank + 段内静默检测）、
  `CampplusEmbedder`（fbank→ONNX→L2）、`SpeakerGate`（包 TurnGate、1.5s 滑窗
  常备结论、三不变量）、`Thresholds`（三闸分立、人数对数修正）全部原样。

### 2. R4 直通不变量：关 = 原样，有测试钉住

`SpeakerGateTest`（新文件，10 例，全部离线合成信号）钉住：

- **直通**：功能关 / 没模板 / 不播放，三种情况都逐帧原样转发 inner gate 的
  边沿，且 **embedder 零调用**（连音频都不看）；
- **不排队**：判定没落地时后续窗口全部丢弃（读麦克风的线程不被推理拖住），
  落地后恢复排程；
- **结论要对得上最近这段音频**：没结论 → UNKNOWN；过期（>1s）→ UNKNOWN；
  换一段播报 → 旧结论清空；
- **播放期收紧**：第一个 YOU 窗口要等第二个窗口确认（回声单帧飘高分过
  不去）；OTHER 分数低于 `reject × 0.5` 按回声拦（自打断真凶的修复，实测
  回声 0.08~0.12）；UNKNOWN 播放期拦、不播放时这条路径根本不存在（直通）；
  空白段直接判 OTHER，不劳模型。

Dart 面：没有原生侧（桌面/OHOS/测试）时全部调用静默回默认值 = 功能关
（`voiceprint_channel_test.dart` 钉住）。

### 3. R6 离线断言与基线

- `KaldiFbankTest` 随迁（形状/静默/底噪/短音频/可复现）；
  `SpeechGateTest` 补 2 例 bargeOffset（播放态抬线、不播放不吃偏移）。
- 本机（macOS arm64）全量 Kotlin：**2519 例、失败 7 例**——全部是 PRoot/L2s
  的 `/proc` 语义用例（`ProotTempFilesTest` 6 例 + `L2sMigrationTest` 1 例），
  **与落地前基线逐条一致**，属既有环境差异（CI 的 Linux runner 上是绿的）。
- Dart：`flutter analyze` No issues；`test/speech` + `test/state` + `test/arch`
  **1027 例全绿**。
- `testOptions.unitTests.isReturnDefaultValues = true`（build.gradle.kts，已登记）
  是判定链排查日志（`android.util.Log`）在离线单测里的前提；开前后全量失败
  集合逐条一致，无回归。

### 4. R9 资产四件套

`3dspeaker-campplus-LICENSE.txt` 钉死全部四件：URL
（k2-fsa/sherpa-onnx release `speaker-recongition-models`）、SHA-256
（`f682b514…fd11`，落地时本地复核一致）、大小（28,281,138 B）、许可
（Apache-2.0，上游 3D-Speaker / ModelScope）。与上游 `silero`/`smart-turn`
同放 `app/android/app/src/main/assets/speech/`（原生 AssetManager 直读）。

---

## 二、已排除（别再走一遍）

- **双倍增益**：fix 线在 `CallCapture` 采集环里挂 `Voiceprint.applyGain`
  （fixedGain）。self-dev 上这个位置已被 05 行的 `CallAudioSettings.applyGain`
  （`callStart` 的 `micGain` 键，AEC 后、电平/判定前）占住——同一位置挂第二个
  增益就是双倍放大。**已从 `Voiceprint.kt` 删掉 fixedGain/applyGain**，原理
  注释保留在文件头（见 §三 D2 的录入侧衔接）。
- **NeuralGate 的播放期电平下限不许动**：fix 线的 NeuralGate 改动里夹着删除
  MIC-107 的 `playbackLevelDb` 下限——那是 Xperia 实测（−60 dBFS 自回声误触发）
  换来的。本次只叠加 `bargeOffset` 偏移，下限原样保留。
- **sherpa Dart 提取器在 fix 线实际从不生效**：`sherpa_speaker_embedder.dart`
  读 `rootBundle.load('assets/speech/…onnx')`，但该资产只存在于
  `app/android/app/src/main/assets/speech/`（原生 AssetManager 路径），没进
  pubspec——`load` 必失败 → 恒回退原生 `voiceprintEmbed`。04 落地时要么把模型
  也声明进 pubspec（多占一份打包体积），要么录入直接走原生 embed，别把
  「sherpa 优先」当成在 fix 线上验证过的行为。
- **`configure` 里 Dart 算的 accept/reject 是死键**：fix 线的 Dart 侧把算好的
  `accept`/`reject` 一起送，原生 handler 根本不读（按 level+bias+人数自算）。
  本次 Dart 镜像不再送，测试钉住「不含这两个键」。
- **KaldiFbankTest 的整段正弦用例**：fix 线两例用连续正弦当「有人声」——
  而 fbank 自己的段内静默检测按「比段内分位底高 6dB」判有声，恒定声没有起伏，
  必然返回 null（那两例在 fix 线就是红的）。已改成「先静后说」的语音形信号，
  并新增一例钉住「恒定声 → null」这个**设计内**行为（防机器声/测试音被当
  人声比对）。

---

## 三、未解决 / 决策点

### D1：CVN（除标准差）补不补 —— 未补，待拍板

fix 线实测：只减均值 range ≈ [-96, 65]，补除标准差后 ≈ [-16, 4]。fix 线的
P1 待办仍然有效，本次**没有**补，理由：改 fbank 分布 = 模型输入分布变化，
现有阈值曲线与真机标定全部要重来，而阈值本身还没标定（见 D2）。**若补**：
`KaldiFbank.compute` 与 `applyMean` 两条路径（录入/推理）签名必须同步，std
用段内、近 0 跳过——不同步比不做还糟（分布不一致）。

### D2：阈值曲线无实测支撑 —— 沿用反推值，标定前结论不可信

`Thresholds` 三档（0.40/0.50/0.60/0.70）是真机反推的：通话中本人 ≈0.45
（AEC 削过）、旁人 0.2–0.4、唤醒时本人可到 0.75+。文献值 0.65/0.72/0.80
全员打断失败的教训已写进代码注释。**但** fix 线的 37 段模板来自同一次录入
会话，留一法 0.998 不能当准确率。重建评估集（本人多场景 ≥5 段、旁人 ≥3 人
×2 段、TTS 回声片段标 playingBoost）仍是标定的前置——在此之前所有阈值微调
只当占位。真机验收（见 §四）顺带采这批数据最划算。

### D3：录入侧增益怎么跟通话同分布 —— **已解（2026-11-29 合并时闭环）**

模板要和通话判定同分布：通话链路的增益是 `CallAudioSettings.micGain`
（05 行，`callStart` 可选键）。`VoiceprintRecorder`（04 的 A 区）在 fix 线乘
的是 `Voiceprint.fixedGain`——本次已删（§二）。**MIC-98 的录入链独立做了
同一决策**：`VoiceprintRecorder` 直接乘 `CallAudioSettings.applyGain`
（见其 handoff §二「增益统一」），模板与判定同放大来源，此决策点关闭。

### D4：warmUp 的时机语义 —— 已改，注意行为差异

fix 线 `startCall` **无条件**预热模型（功能关也加载 28MB）。self-dev 改为
`if (Voiceprint.enabled) warmUp`（callStart）+ configure 时预热：默认关 =
零开销（R4 的完整语义）。代价：首次开启后第一通电话的最初几秒模型可能还在
加载 → `gateFor` 返回 null → 那几秒直通（优雅降级，日志有
`voiceprint model unavailable`）。**唤醒闸**（06，MIC-100）注意：
`voiceprintIsKnown` 没有 warmUp（照 fix 线）——若 06 先于 04 落地、没人
configure 过，isKnown 恒返回 true（宁可答应）。这是有意的 fail-open，06 接
入时把「配置推送」补上即可闭环。

### D5：SpeakerGate 判定音频落盘（DUMP）默认关

fix 线硬编码 `DUMP = true`（排查用，最多 30 份 wav 到外部私有目录）。本次
改默认 false：开着会在离线单测的工作目录里写文件，release 也不该开。真机
排查自打断时改回 true（`dumpDir` 已由 VoiceprintPlugin 在引擎挂上时设置）。

---

## 四、真机验证清单（本次未做，如实标注）

本任务无真机环节（跑它的机器只有 macOS 桌面）。**原生改动一律标「未真机」**，
清单如下，与 04/05 的真机项可合并跑：

- [ ] 声纹关：长句外放一轮，自打断 = 0 次（与上游行为逐帧一致——R4）。
- [ ] 声纹开 + 本人模板：外放长句，本人可插话（首个判定延迟 ≤2s 可接受：
      400ms 起音丢弃 + 1.5s 窗 + 模型加载尾）。
- [ ] 旁人开口：`allowOthers` 开 → 放行但慢一拍；关 → 拦截。
- [ ] 多人模板：加到 N 人，logcat `Voiceprint: configure` 与
      `SpeakerGate: score=… n=N` 里 accept 按 `0.045·ln N` 抬高；删人回落。
- [ ] 回声底：外放且无人的房间里 logcat 观察 `score` 落在 0.08~0.12 的段不
      产生 speechStart（`OTHER_ECHO_FLOOR` 生效）。
- [ ] `voiceprintDescribe` 诊断对照：设置页改门槛 → 原生读数同步。
- [ ] 模型加载失败路径（改名/损坏 asset）：通话正常、logcat 有 blocked 记录，
      无崩溃。

---

## 四½、设置入口与「为什么没拦」状态（2026-11-30 补）

用户反馈：「设置页里的开关呢？不知道到底生效没，也不知道没打断是分不够还是没收到。」
原先只有判定链和通道，没有入口也没有回读——功能默认关、没人把白名单推下去，
从用户视角等于不存在。本次补上**最小可用切片**（完整四卡结构/滑条/bias 微调仍归
MIC-102）：

- **入口**：`ui/settings/voiceprint_gate_section.dart`，一行挂进 `voice_settings_page.dart`。
  总闸默认关（R4）、他人打断、四档门槛、状态行、录入入口。
- **存储**：`speech/voiceprint_settings.dart`——R5 的 fork provider + 自己的键
  `speech_voiceprint_v1`，**没有往上游 `CallSettings` 加字段**。
- **推送**：`speech/voiceprint_push.dart`（configure 下发），三个时机：`VoiceCallHost.openCall`
  在 `start()` **之前 await**（模型预热看 enabled，gate 建好时读同一份状态；模板在
  加密存储里，必须 await future，读 `.value` 会把加载中当成没模板）、通话中
  `container.listen` 设置/白名单变更、设置页改完当场推。推失败只维持原状（可选增强，
  下次通话音前还会再推）。
- **状态行**（`speech/voiceprint_gate_status.dart`，纯函数 + 10 例矩阵测试）把
  「为什么没拦」分成能读懂的一句话：

  | 原生 `describe` 读数 | 结论 |
  |---|---|
  | `judged=0` 且不在通话 | **没收到人声窗口**：麦克风没给数据，或那通没放音 |
  | `judged>0`、`best<0`（全是 `silent`） | 收到了音频，但都被段内静默检测判成没人说话（太小声/太吵） |
  | `best < accept` | **分数不够**：给出最高分与门槛的具体数 |
  | `best ≥ accept` | 分数够过：没打断看「插话打断」/「他人也能打断」开关 |
  | `ready=false` | 模型加载中 / 这台机器加载不了（通话照常） |

  数据源是 `Voiceprint.CallStats`：`gateFor` 时清零（新的一通），`endCall` 只关
  `inCall` 标记，统计留着给「上次通话」；`describe()` 新增
  `inCall/judged/silent/best/lastKind/lastScore`。状态是**上次通话**的结论，点状态行刷新；
  通话中看实时数要回设置页（MIC-102 可做进通话页角标）。

- 测试：`voiceprint_gate_status_test.dart`（状态矩阵 10 例）、`voiceprint_push_test.dart`
  （configure 协议 3 例：开关/档位/模板+source 原样、关闸也推、非法档位回落）。

---

## 五、给接手的人一句话

判定链的**结构**（直通、丢段、防飘、防回声）已经有测试钉死，不用再凭手感；
但**数值**（阈值、CVN、playingBoost=0.05）全部站在「真机反推 + 未标定」的地
基上——先采评估集（D2），再动任何一个数。
