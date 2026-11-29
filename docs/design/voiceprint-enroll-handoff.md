# 声纹录入、存储与诊断：交接（语音重构 04，MIC-98）

> 2026-11-29 落地 self-dev。参考实现：`fix/mic-source-unify` 的录入域
> （`speech/VoiceprintRecorder.kt`、`lib/speech/voiceprint_store.dart`、
> `voiceprint_log.dart`、enroll/list/diagnostics 三页与 `voiceprint_test.dart`），
> 规范依据 `docs/design/fork-modularity-standard.md`。
> 上游那份历史交接在 fix 线的 `docs/design/voiceprint-handoff.md`——**P0 的
> 定量过程与勘误都在里面，接手排查先读它**。

---

## 一、已确认（带证据）

### 本轮落了什么

| 件 | 落点 |
|---|---|
| 原生录音 | `speech/VoiceprintRecorder.kt`（照搬 fix；唯一改动见「增益统一」） |
| 通道 | `dsh/voiceprint`（R3 新开，handler `speech/VoiceprintPlugin.kt`，注册在 `DshFlutterEngine` 一行） |
| Dart 桥 | `nativemedia/speaker_gate_bridge.dart`（录入域方法 + `GateProfile`/`RecordedAudio`/门槛曲线静态） |
| 存储 | `lib/speech/voiceprint_store.dart`（`flutter_secure_storage`，键 `speech_voiceprint_v1`，上限 5 条，去重线 0.85） |
| 日志 | `lib/speech/voiceprint_log.dart`（含 `VoiceprintKind`，见下） |
| 嵌入器 | `lib/speech/sherpa_speaker_embedder.dart`（03 注册表里的共享件，98 先落，97 复用） |
| 页面 | `voiceprint_enroll_page` / `voiceprint_list_page` / `voiceprint_diagnostics_page` + `voice_level_meter`（09 复用） |
| 设置入口 | `voice_settings_page.dart` 一行（`fork(voiceprint)` 打标） |
| l10n | `parts/speech_{zh,en}.arb` +63 键，走 `l10n_merge.py` |
| 测试 | `test/speech/voiceprint_test.dart` 19 条（余弦/取最大/去重/序列化/曲线） |

### 验证（本机 macOS，命令与结果照 AGENTS 要求）

- `flutter analyze`：**No issues found**。
- `flutter test test/speech test/settings/voice_settings_test.dart test/arch/import_direction_test.dart`：**180 全绿**（含本模块 19 条）；`test/l10n` 15 条全绿。
- `python3 app/tool/l10n_merge.py --check`：通过（79 parts，9079 keys）。
- `:app:compileArm64DebugKotlin`：**BUILD SUCCESSFUL**（本模块两个 Kotlin 文件 + 注册行编译过）。
- `:app:testArm64DebugUnitTest --tests speech.* --tests nativemedia.*`：全绿。全量 2500 条里 7 条失败，全部是 `runtime/ProotTempFilesTest`、`runtime/L2sMigrationTest`——它们直接读 `/proc/self`，macOS 上不存在该路径，属**本机环境性失败**，与 speech 域无关（改动前后两组都不 import 本模块文件）。
- **真机：未做**（本 run 无设备）。清单见 §四。

### 关键行为为什么是这样（照搬 + 有据）

- **起音瞬态丢弃 250ms、AEC/降噪只在通话档开**：fix 线实测起手 -35.6dB 的宽带瞬态会把第一个窗口的余弦拉到 0.76；录入要和推理同分布，这一条比多录几秒重要。
- **质量判据不止 loudness**：`VoiceprintRecorder.stop()` 每次打
  `chunks/samples/src/loudness/unique/peak` 日志（实测 -62.9dB 的「小声」实为 82 个唯一值的废录音）。**P0 排查就靠这行日志**，别删。
- **`await provider.future` 三处在位**：enroll 去重、list 加载、诊断试录——加密存储解密没完时 `.value` 是 null，推空模板的教训已用代码钉住。
- **重录清 `_last` + 满三段替换当前步**：`_toggleRecord` 里 `_hint`/`_last` 一起清，「一个按钮都没有」的死状态不再出现；`_takes` 满三段时重录是替换不是追加。
- **自检一致性 0.40**（fix 后期从 0.55 放宽）：同人不同句常在 0.6–0.8，短句+环境起伏会掉到 0.5 上下；0.55 会把人挡回去且旧代码不让重录。无论过不过都把三段两两分数写进 `voiceprint-diagnosis.json`（外部存储，覆盖式）。

---

## 二、对 fix 线的**有意偏离**（每条一个理由）

1. **通道**：fix 全在 `dsh/speech`（SpeechPlugin 45 方法）；本线按 R3 落成
   `dsh/voiceprint` 独立通道，`SpeechPlugin.kt` **零改动**。先落地者建通道：
   **门控域（MIC-97）把 configure/enabled/accept/embed/isKnown/describe/gain
   加进同一个 `VoiceprintPlugin.kt` 的 when 分支**——一条 MethodChannel 只有
   一个 handler，别另起同名通道。
2. **增益统一**：fix 的录入乘 `Voiceprint.fixedGain`（自带一套增益状态）；
   本线录入乘 `CallAudioSettings.micGain`——**判定链的帧在 `CallCapture` 里
   已乘这一份**（AEC 之后、电平/判定之前），两处取同一来源才保证「模板是
   放大后算的向量、判定也是放大后的帧」。fix 那套 fixedGain 与本线已落地的
   micGain（设置侧「量一下」）重复，统一掉。97 落地时**不要再引入
   fixedGain**。
3. **通话中拒录的守卫**：fix 在原生看 `SpeechPlugin.capture`（私有状态）；
   本线在 Dart 页读 `callSurfaceProvider`（MIC-101 的全局通话面），通道不引
   `dsh/speech` 内部。行为一致：通话进行中录入/试录给出「先挂断再录」。
4. **`VoiceprintKind` 挪进 `voiceprint_log.dart`**：fix 定义在 `speech_audio.dart`
   （上游热点，08 的 C 区）。三值枚举 + parse 等价；97 落事件链时从这里
   import，若它已按 fix 放在 speech_audio，合并时二选一即可。
5. **`voiceprint_entry_page.dart` 未迁**：fix 上它是「录入/测试」菜单，其中
   「链路自测」「实景测试」指向诊断取证域（MIC-103）尚未迁的页面；先迁它
   就是两行死链。设置入口直达列表页（列表页里有添加/回放/诊断），103 落地
   时如需菜单页再补。
6. **诊断页门槛档位钉在 `normal`**：语音设置页的档位参数体系（MIC-102）未
   迁，`CallSettings` 无 fork 字段（也不该由本域加，R5）。页面注释里留了
   改线位置：102 落地后 `_cutoffs` 改读设置值。
7. **`available()` 目前 = 模型资产在不在**：CAM++ 四件套由 97 负责（R9）。
   模型没随包带上时：录音、量表、回放、增删都正常，**算不出向量**，录入页
   顶部一条横幅明说（`speechVoiceprintModelMissing`），不让人白录三段后猜。
   97 落地后可把 `voiceprintAvailable` 换成「原生 embedder 真的就绪」。
8. **fix 的硬编码中文全部进 l10n**（音源段标题/副标题、回放 tooltip、
   「可回放」、诊断行副标题、设置入口两行），中英同步走 `l10n_merge.py`。

未落但已留位的：`voiceprintDescribe` / `voiceprintProbe` / `voiceprintGainMeasure`
（消费者分别是 09 的自测页、09 的链路诊断、设置页——后者 MIC-107 已有
micGain「量一下」，不重复挂）。`speech_fakes.dart` 不动：fix 对它的 +10/−1
是 08 的 callStart 签名扩展，随 08 走。

---

## 三、已排除（别再走一遍）

- **`chunks.add(buffer)` 引用残影**：不成立。fix 从初版（`9d84ad42`）起就是
  `buffer.copyOf(n)`，勘误在 fix 线 handoff 顶部——看到的「残影」是当事人自己
  的中间态，不在任何提交里。
- **只看 loudness 判录音好坏**：实测会被整段 0 骗过。判据用
  **唯一采样值 + 峰值**（>1500 / >1200 正常；<300 / <1200 异常）。
- **绝对音量门限**：安静房间底噪 -65、说话 -48 很好；嘈杂房间同样 -48 是没听清。
  判「够不够响」一律用 **SNR = loudness − floor**（下限 8dB，fix 后期从 12 放宽）。
- **归一化代替固定增益**：AI 说话时段内最大是回声，归一化会把回声拉满、
  底噪一起抬上去。只整体乘一个固定倍数（现在统一是 `CallAudioSettings.micGain`）。

---

## 四、未解决 / 决策点

- **P0（继承自 voiceprint-handoff，未定位）**：某 2 分钟内连续 12 段录音要么
  全 0、要么增益≈0（麦克风没给数据）。怀疑 MicArbiter 交接或 HAL 状态，尚未
  用 `dumpsys media.audio_flinger` 验证。**录入路径的 unique/peak 日志与
  `voiceprint-clips/vp-*.wav` 就是为继续追它保留的**；下次真机排查先读 fix 线
  handoff §2.1b 的验证步骤。
- **两套音源枚举**（`CallMicSource` vs `VoiceProfileSource`）分布不一致：录模板
  选 wake(VR)、判定走 VC 时余弦会掉——录入页文案已明示「通话档用来打断」；
  **代码侧对齐**留给 97/102（改动点：`MicSource` 与 `VoiceprintRecorder.Source`
  的映射）。
- **门控闭环待 97**：「删除模板后判定立即回落直通」需要 97 的 configure 下发
  （通话侧读同一 `voiceprintProfilesProvider`）。本域已把 R4 语义钉在 provider
  一侧：模板清空 → 下一次 configure 送空表 → 直通。
- **模型资产待 97**：`assets/speech/3dspeaker_campplus_sv_zh-cn_16k-common.onnx`
  四件套（URL/SHA-256/大小/LICENSE）由门控域落；它进来之前 sherpa 与原生
  embed 都拿不到模型，横幅如实提示。
- **真机清单（未做，下次有设备时按这个验）**：
  1. 三种音源（通话/唤醒/未处理）各录一条并回放确认非空白（对 P0 尤其重要）；
  2. 连续两次录入（验 `_last` 清理：按钮不消失、重录替换不追加）；
  3. 删除全部模板 → 判定立即回落直通（需 97 的 configure 在位）；
  4. 录入页加载中不再误报「没模板」（await future 行为）；
  5. 通话进行中点录入 → 「先挂断再录」，麦克风不被抢。
