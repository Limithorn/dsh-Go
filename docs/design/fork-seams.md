# fork-seams：上游接触面登记表

> 依据 `fork-modularity-standard.md` §3，MIC-94 首版（2026-11-28）。
> 基准：`fix/mic-source-unify` 对 `main` 的全量 diff（基点 `db854f6f7`）；表中 ± 行数 = `git diff --numstat origin/main...HEAD` 实测。
> **用法**：每次 `git merge upstream/main` 后，按本表逐行核对 B / C 列文件；解冲突后 `git grep "fork("` 复核标记齐全；逐模块跑测试、分模块提交（SOP 见规范 §4）。
> **维护规则**：A 区新文件零冲突、不需登记；B / C 每一处新增或移动都必须随同一 PR 登记进本表；每次上游同步后回填实际冲突情况。

---

## 1. 九个语音功能域登记表

| # | 模块 | 自有区 A | 上游挂点 B（重构落地时打 `fork(<module>)` 标记） | 共享区热点 C（± vs main，热度） | 关闭时行为（R4） | 不做它会怎样 |
|---|---|---|---|---|---|---|
| 01 | 离线 TTS（Kokoro）·**已下架（2026-11-29，MIC-95 取消）** | 无（`app/lib/speech/local_tts.dart` 与 `app/test/speech/local_tts_test.dart` 已删除；历史见 `docs/design/local-tts-handoff.md` 顶部决策记录） | 已全部回退：`companion_voice_source.dart` 的枚举值 / `localVoice` 字段（ctor/copyWith/plain/fromPlain）/ `configured` 臂 / fetch `_local` 分支 / `warmLocalTts()`；`app.dart` 预热块与 2 个 import；`companion_voice_page.dart` 的探测与下载分区；`voice_settings_page.dart` 的 label 臂；l10n `companion_{zh,en}.arb` 6 键。回退后本行与 02 共用挂点只剩 Edge 的 `fork(tts)` 标记 | 无（已回到上游形态） | 无：声音源枚举回到上游 + Edge 一档；旧存档里 `"source": "local"` 由 `fromPlain` 的名字查找落回默认音源（测试钉住） | 少一个完全离线的音源；在线 Edge/DeepSeek/system 不受影响 |
| 02 | Edge 云端 TTS ·**2026-11-28 已落地 self-dev（MIC-96）** | `app/lib/speech/edge_tts.dart`（照搬 fix 线 416 行 + 只读离线测试缝；裸 websocket 握手、Sec-MS-GEC 钉 msedge-tts 2.1.1、音量默认 +40% 听感补偿；单测 `app/test/speech/edge_tts_test.dart` 覆盖帧解析/音频帧/响应头/签名 300 秒桶，全部离线构造） | `companion_voice_source.dart`：枚举 +1 值、`edgeVoice` 字段（ctor/copyWith/plain/fromPlain）、`configured` +1 臂、fetch `_edge` 早退分支、switch 认全枚举——全部已打 `fork(tts)`；`companion_voice_page.dart`：import + 音源列表 1 行（同 `if (!ohos)` 条件）+ Edge 音色选择分区（8 音色）；`voice_settings_page.dart`：`speechVoiceLabel` 补 1 臂；l10n `parts/companion_{zh,en}.arb` +3 键（本表代登记） | 同 01（低） | 音源选回 system/DeepSeek 等 → fetch 走上游分支，行为与上游一致；Edge 失败带原因上抛（`edge …`，行内可读不静默），不重试 | 少一个免费云端音色源；其余声音源无感 |
| 03 | 声纹门控 ·**2026-11-29 已落地 self-dev（MIC-97，与 MIC-98 并行落地后合并；11-30 补设置入口与状态行）** | 原生判定链：`nativemedia/KaldiFbank.kt`、`CampplusEmbedder.kt`、`SpeakerGate.kt`（判定核心，DUMP 默认关）、`Thresholds.kt`（三闸分立 + `accept(N)=base+0.045·ln N`）；`speech/Voiceprint.kt`（进程级模型/白名单/门槛状态 + 每通判定统计 `CallStats`：judged/silent/best，`describe()` 回读"为什么没拦"；fix 线的 fixedGain/applyGain 未搬——通话与录入增益统一归 05 行的 `CallAudioSettings.micGain`，MIC-98 的录入链同此决策）；`speech/VoiceprintPlugin.kt`（`dsh/voiceprint` 通道 handler：**98 先建录入域骨架、97 并入门控域 case**——configure/accept/enabled/describe/embed/isKnown，`voiceprintAvailable` 按 98 交接的约定从「资产在不在」升级为「原生 embedder 真的就绪」）；设置与推送：`speech/voiceprint_settings.dart`（R5：自己的 provider + 存储键 `speech_voiceprint_v1`，**总闸默认关**）、`speech/voiceprint_push.dart`（configure 下发，模板必须 await）、`speech/voiceprint_gate_status.dart`（纯函数状态判定：off/noProfiles/loading/blocked/noAudio/allSilent/scoreLow/scorePassed）、`ui/settings/voiceprint_gate_section.dart`（总闸 + 他人打断 + 档位 + 一行「为什么没拦」）；Dart 通道镜像 `nativemedia/voiceprint_channel.dart`（speechJudge 事件流 + `voiceprintVerdictTapProvider`，`VoiceprintKind` 复用 98 的 `voiceprint_log.dart`）；资产：`3dspeaker_campplus_sv_zh-cn_16k-common.onnx`（28,281,138 B，sha256 f682b514…fd11）+ `3dspeaker-campplus-LICENSE.txt`（四件套全在 LICENSE 里）；测试：`KaldiFbankTest`（修正两例整段正弦——fix 线上它们就过不了自己的段内静默检测，勘误见 handoff）、`SpeakerGateTest`（**新** 10 例：R4 直通逐帧一致、丢段不排队、过期结论作废、YOU 双窗确认、回声底 OTHER 拦、空白段不判）、`voiceprint_channel_test.dart` / `voiceprint_gate_status_test.dart` / `voiceprint_push_test.dart`（离线协议与状态矩阵钉） | `DshFlutterEngine.kt` 注册 `VoiceprintPlugin()` 1 行（fork(voiceprint)，两任务同点合并为一行）；`SpeechPlugin.kt` 4 处：`callStart` 可选键 `offset` + `callBargeOffset` case（fork(call)）、createGate 包一层 `Voiceprint.gateFor(base) ?: base` + `if (Voiceprint.enabled) warmUp`（fork(voiceprint)）、`onCutoffsChange` 回调安装（fork(voiceprint)）、`endCall` 里 `Voiceprint.endCall()` 一行（fork(voiceprint)）；`voice_settings_page.dart` 一行 `VoiceprintGateSection()`（fork(voiceprint)；原录入入口并入该分区）；`voice_call_host.dart` 两处（fork(voiceprint)）：`openCall` 在 start 前 `await` 推送（模型预热看 enabled，gate 建好读同一份状态）+ `_subs` 两个 `container.listen`（设置/白名单变更即时推，通话中也换门槛）；`CallCapture.kt` 3 处：`currentGate()`（fork(voiceprint)）、`bargeOffset` 属性 + gate 创建行（fork(call)）；`TurnGate.kt`/`SpeechGate.kt`/`NeuralGate.kt` 各 +`bargeOffset` 扩展（fork(call)——NeuralGate 保留 MIC-107 的播放期电平下限）；`speech_audio.dart` `startCall(offset)` + `setBargeOffset`（fork(call)）；`speech_fakes.dart` FakeAudio.startCall 补 `offset` 参数（R7 只加不改）；l10n `parts/speech_{zh,en}.arb` +33 键（门控分区，中英同步）；`app/build.gradle.kts` `testOptions.unitTests.isReturnDefaultValues`（fork(voiceprint)，实测全量无一回归） | **无（R3 已分家）**：`dsh/speech` 只留上游原方法 + callStart 增量键；voiceprint* 方法全部走 `dsh/voiceprint`，`SpeechPlugin.kt` vs main 的声纹增量 ≈11 行（fix 线是 +985/−332，C 区清零） | 关/无模板/模型没就绪 → `gateFor` 返回 null 完全直通（逐帧一致，SpeakerGateTest 钉住）；默认关时模型不加载（R4 零开销） | 无"只听本人"门控，唤醒/插话对所有说话人放行；04 的模板失去消费者 |
| 04 | 声纹录入、存储与诊断 ·**2026-11-29 已落地 self-dev（MIC-98）** | `speech/VoiceprintRecorder.kt`（照搬 fix；增益统一到 `CallAudioSettings.micGain`，见 handoff §二）；`speech/VoiceprintPlugin.kt`（`dsh/voiceprint` 通道 handler，先落录入域方法，门控域方法由 03 **已并入**同一 when）；`lib/speech/voiceprint_store.dart`（加密存储）、`voiceprint_log.dart`（含 `VoiceprintKind`，自 speech_audio 挪入免碰 08 热点；97 的判定事件进水口 `voiceprintVerdictTapProvider` 在 `nativemedia/voiceprint_channel.dart`，诊断页已 watch）、`sherpa_speaker_embedder.dart`（03 的共享件，随本行先落）；`nativemedia/speaker_gate_bridge.dart`（先落录入域，门控方法在 03 的 `voiceprint_channel.dart`——两文件是同一条通道的 Dart 面，互补不重复）；`ui/settings/voiceprint_enroll_page.dart`、`voiceprint_list_page.dart`、`voiceprint_diagnostics_page.dart`、`voice_level_meter.dart`（09 复用）；`docs/design/voiceprint-enroll-handoff.md` | `voice_settings_page.dart` 设置入口 1 行 + 1 import（`fork(voiceprint)` 已打标）；`DshFlutterEngine.kt` 注册 1 行（同）；l10n `parts/speech_{zh,en}.arb` +63 键（49 键照搬 fix、14 键补 fix 硬编码文案，中英同步） | `SpeechPlugin.kt` **零改动**（R3 拆通道达成：voiceprint 方法全走 `dsh/voiceprint`）；`speech_fakes.dart` 未动（fix 的 +10/−1 属 08 的 callStart 签名，随 08 落地）；通话中拒录守卫在 Dart 页读 `callSurfaceProvider`（fix 是原生看 `capture` 私有状态） | 无模板 → 判定直通（与 03 衔接：模板增删读同一 `voiceprintProfilesProvider`，03 的 configure 下发落地后闭环——**97 已提供 configure 通道方法，MIC-102 的通话前推送接线后即闭环**） | 无录入/管理界面；03 保持直通态即安全 |
| 05 | AEC 双路与音源统一（含 D4）·**已由 MIC-107 另行落地（2026-11-29，MIC-99 取消/归档；方案与实况见 §5 及 `docs/design/software-aec-plan.md`）** | `speech/AecSupport.kt`（+517）、`SoftwareAec.kt`、`AecReference.kt`、`MicSource.kt`（+194）、`EchoTone.kt`、`VoiceProbe.kt`（+209）；`ui/settings/aec_diagnostics_page.dart`（+636） | `PcmStream.write()` 喂参考（时序敏感）；`CallCapture` 过 AEC（时序敏感）——两处人工核对 | **`SpeechPlugin.kt`（高，aec 域拆 `dsh/aec`）**；`CallCapture.kt` / `PcmStream.kt`（中，时序敏感）；D4：AI 语音不走 `PcmStream`，软件 AEC 当前实际无效 | 软件开关关 → 回系统 AEC 路径；`VoiceProbe` 默认关零开销 | 回声环境插话判定变脏（03 的输入）；两路音源各选各的、分数不可比 |
| 06 | 唤醒词（KWS + FGS）·**2026-11-29 已落地 self-dev（MIC-100）** | `wake/` 整包（`WakePlugin.kt`、`WakeCapture.kt`、`WakeWordService.kt`）；`lib/speech/wake_word.dart`（含 `wakeModelFiles` SHA-256 钉死 + 首次落盘校验）、`wake_words.dart`、`wake_pinyin.dart`；`state/wake_state.dart`、`wake_binding.dart`、`wake_sensitivity.dart`（`WakeSensitivity` 枚举按 R1/R5 从 fix 线的 `speech_audio.dart` 挪入，上游文件保持零改动）；`ui/settings/wake_section.dart`（设置分区自有文件，`wakeSensitivitySegments` 一并从 `call_backdrop.dart` 尾部挪入）；`assets/wake/*` + `assets/licenses/wake-model-APACHE-2.0.txt`；`values*/wake_strings.xml`；`tool/wake_probe.dart`；测试 `wake_sensitivity_test.dart`、`wake_state_test.dart` | `DshFlutterEngine.kt`：`plugins.add(WakePlugin)` 一行——上游已把注册区重排成 `.also{}` 块，行落在新块内 `CompanionAlwaysOnPlugin` 之后，已打 `fork(wake)` 标；Manifest：`FOREGROUND_SERVICE_MICROPHONE` 权限一行 + wake service 独立条目（与 `RemoteBackgroundService` 并列，均打标）；`app.dart`：`navigatorKey: rootNavigatorKey` + initState 注入 `WakeController.openCall = openChatCall`（组合根代 state 持有 ui 入口，arch 守卫零新增边）；`voice_settings_page.dart`：`WakeSection()` 一行；`pubspec.yaml`：`lpinyin` + `assets/wake/`（打标）；l10n `parts/speech_{zh,en}.arb` 各 +17 键 | 无（**整包范例**保持：A 区 + 五处单行挂点，共享热点零触碰） | 默认关；关后 `dsh/wake` 无副作用、FGS 停止、通知撤销（`wake_state_test.dart` 钉住默认关与失败回弹） | 无后台免接触唤起；从通知/图标进入不受影响 |
| 07 | 通话形态（卡片/PiP/锁屏/通知） | `state/voice_call_host.dart`（宿主状态机，纯 state 不 import ui）、`call_surface_state.dart`、`picture_in_picture.dart`、`app_navigation.dart`；`ui/speech/call/call_card.dart`（callStatus/CallOrb/CollapsedCallCard）、`call_pip.dart`（CallPipView）、`call_card_layer.dart`（CallCardLayer 挂 RootGate）；测试 `call_card_controls_test.dart`、`collapsed_call_flow_test.dart`、`collapsed_card_hit_test.dart`、`call_surface_state_test.dart`（MIC-101 已落地，A 区全自有） | `MainActivity.kt`（+196/−3，中）：`fork(call)` 标记——4 个 channel case（enterPictureInPicture / pictureInPictureAvailable / setCallScreen / leaveCallToLock）+ `setCallActive` 只留画中画 autoEnter（通话常驻通知自 2026-12-06 起归上游 `VoiceCallService`，fork 的 `CallNotification.kt` 已删）+ 生命周期 4 处（onResume / onPause / onUserLeaveHint / onPictureInPictureModeChanged / popSystemNavigator）+ `dispatchKeyEvent` 音量键拦截（2026-11-29：MODE_IN_COMMUNICATION 下未消费的键被 AudioService 强交 STREAM_VOICE_CALL、Pixel 上推不动，通话中消费并直调 STREAM_MUSIC；原 `volumeControlStream` 建议流不生效已删）；`speech/PcmStream.kt` 1 处 `fork(call)`（usage 一律 USAGE_MEDIA——通话音轨增益走 STREAM_MUSIC 曲线，voice_communication 在 Pixel HAL 固定增益；上游同步时这一行若被上游动到，按 PcmStream 文件内注释核对）；`root_gate.dart`（+13/−7）import + CallCardLayer 包一层；Manifest 2 处（MODIFY_AUDIO_SETTINGS 撤 tools:node="remove"、supportsPictureInPicture）；`state/voice_state.dart`（+7/−0）VoicePermissionGranted extension（避免新 state→ui 边，挂点表外小挂点）；l10n `parts/speech_*.arb` +3 键。`page_frame.dart` 核查后与本模块无关（showLargeTitle 属其他 fork 页），不挂 | `ui/speech/voice_call_page.dart` +458/−199（中，MIC-101 收窄；上游骨架保留：`_shows` 去重、iOS 文案分支、liveWordsModel 字幕链、image 缓存、companionSessions watch；fork 面 = host 化入口 + 页面装配）；`speech/call/voice_call.dart` +42/−1（低，startedAt/_pendingSend/_retrySend 小增量）；`speech/call/chat_call.dart` +34/−3（PinnedSession）；`call_visuals.dart` +52/−17（strength/opaque/halo 加法参数）；`call_backdrop.dart` +67/−0（尾部追加 callCardBackdrop） | surface=none 时无全局卡片/通知，页面回上游形态 | 通话保持全屏页形态（无收起/PiP/锁屏唤起/常驻通知）；上游新功能不受影响 |
| 08 | 设置页与参数体系 | `ui/settings/graded_slider_tile.dart`、`choice_list_page.dart`、`mic_capture_section.dart`、`call_boost_section.dart`、`voiceprint_section.dart`（+201） | 设置入口 1 行；l10n `parts/speech_*.arb`（+448/−138，生成器兜底） | **`voice_settings_page.dart` +1017/−778（高）**；**`settings_widgets.dart` +693/−615（高）**；**`speech_settings.dart` +425/−261（高）**——`CallSettings` 10 个 fork 字段（`sensitivity`、`voiceprint`、`voiceprintWake`、`voiceprintLevel`、`voiceprintBias`、`voiceprintOthers`、`voiceprintAccept`、`callMicSource`、`voiceprintMic`、`micGain`）；`speech_audio.dart` +404/−201（中） | 总闸关 → 四卡置灰、下游无消费者；字段默认值 = 上游行为 | 无设置页改版，参数走上游默认；03/05 失去调参界面（通道不受影响） |
| 09 | 诊断取证与构建链 | `ui/settings/speech_diagnostics_page.dart`（+413）、`speech_self_test_page.dart`（+353）、`screen_test_page.dart`（+435）、`voice_diagnostics_page.dart`、`voice_level_meter`；`speech/SpeakerScreenTest.kt`（+310）；`lib/speech/call/scripted_conversation.dart`；`app/tool/build_apk.sh` | `dsh/speech` 的 probe/screenTest 方法（R3 拆 `dsh/probe`，与 03/05 协调先后） | **`SpeechPlugin.kt`（高）**；`app/android/gradle.properties` +39/−11（量小但每次同步必核对；CRLF 元凶已随 MIC-94 归一）；`build_apk.sh` 机器路径（低） | `VoiceProbe` 默认关 = 日常零开销 | 无分级诊断/实景测试/取证工具，排查靠日志；功能开发不受影响 |

---

## 2. 跨域共享热点（单文件冲突面排行）

| 文件 | ± vs main | 热度 | 归属与处理 |
|---|---|---|---|
| `speech/SpeechPlugin.kt` | +985/−332 | **高** | 03/04/05/09 共用 `dsh/speech`。第一优先重构：按 R3 拆 `dsh/voiceprint`、`dsh/aec`、`dsh/probe`，上游原 11 方法留 `dsh/speech`。**self-dev 实况（2026-11-29）**：03 已分家（声纹增量 ≈10 行）；05 的 AEC 走 `callStart` 增量键 + CallCapture 挂点；voiceprint* 剩余方法（04 的 record/level/probe/gainMeasure）落 `dsh/voiceprint`，本行热度将持续下降 |
| `speech_settings.dart`（`CallSettings`） | +425/−261 | **高** | 08 负责字段外移评估（新键+版本兼容迁移）；其余域新增参数一律走 fork 自己的 provider（R5），不许再加字段 |
| `ui/settings/voice_settings_page.dart` | +1017/−778 | **高** | 08：四卡结构重排，同步时逐段人工核对 |
| `ui/settings/settings_widgets.dart` | +693/−615 | **高** | 08：复核哪些可收窄回上游版 |
| `ui/speech/voice_call_page.dart` | +802/−214 | **高** | 07：压成"上游骨架 + 自有组件装配" |
| `speech/call/voice_call.dart` | +193/−61 | 高 | 07 |
| `MainActivity.kt` | +202/−3 | 中 | 07：case 集中，R2 打标后可 grep |
| `app/test/speech/speech_fakes.dart` | +10/−1 | 中 | 全域共享测试协议：**只加不改**（R7） |
| `app/android/gradle.properties` | +39/−11 | 低量·必核对 | 09；CRLF 已归一（本任务），内容冲突仍需人工看 |
| `app/lib/l10n/parts/speech_*.arb` 及 gen | +448/−138 | 低 | 生成器兜底，中英同步走 `l10n_merge.py` |

> **勘误（2026-11-28，MIC-95 落地时发现；按规范 R10 勘误保留，不删原行）**：原行 01 的 B 列两处不准——
> ① l10n 挂点实际在 `parts/companion_*.arb`（TTS 文案域），非 `parts/speech_*.arb`；② 漏登两处真实挂点：
> `companion_voice_page.dart`（下载/进度/失败行内展示）与 `voice_settings_page.dart` 的 `speechVoiceLabel`
> （穷举 switch，枚举加值必补臂）。行 01 已按落地实况改写，勘误在此留痕。

---

## 3. 已探明的下一次同步冲突面（merge-tree 实测）

`main` 自基点 `db854f6f7` 前进到 `c4b6f4810`（+80 提交，240 文件，+14020/−937）。对该 tip 做 `git merge-tree --write-tree` 预演，**内容冲突 6 处**，全部命中上表 B/C 列：

| 冲突文件 | 命中行 | 说明 |
|---|---|---|
| `AndroidManifest.xml` | 06/07 的 Manifest 行 | 上游新增 service 与 fork 的 FGS/权限块相邻 |
| `DshFlutterEngine.kt` | 06 注册行（:58-60） | 上游在该文件 +28/−2，正好动注册区周围 |
| `MainActivity.kt` | 07 的 case/生命周期 | 上游 +3 |
| `speech/CallCapture.kt` | 05 的 AEC 接入 | 上游 +6/−1 |
| `app/lib/app.dart` | 01/06 的 import、预热、`navigatorKey` | 上游重构 App 入口 |
| `app/lib/state/app_info.dart` | 09 诊断字段 | fork 侧 CRLF 已随本任务归一，剩余为纯内容冲突 |

首次同步按规范 §4 SOP 执行：先跑基线 → merge → 按本表逐文件核对 → 逐模块测试、分模块提交 → `archive/*` tag。

### 2026-11-28 同步回填（MIC-105：self-dev 线落地）

**落点变更**：用户拍板工作线 = `self-dev`（2026-11-28）。self-dev 无本地提交，直接快进到 `origin/main`（`c4b6f4810`，含上游 80 个新提交），再 cherry-pick 地基提交（规范文档、`.gitattributes`、本登记表首版），行尾按新规则 `git add --renormalize` 重导出 19 个上游残留 CRLF 文件（仅改行尾）。**self-dev 线上没有 fork 代码**，因此上表 6 处冲突在此线全部不存在——它们是 fix 线（`fix/mic-source-unify`）合 main 时的事；fix 线保持为功能移植参考实现、不动，上表对 fix 线下次合并仍然有效。

**6 处冲突文件：上游 80 提交实际动了什么**（`git diff db854f6f7..c4b6f4810` 逐文件核对）：

| 文件 | 上游改动 | self-dev 落法 | 对移植任务（MIC-95~103）的意义 |
|---|---|---|---|
| `AndroidManifest.xml` | +10：新增 `RemoteBackgroundService`（FGS `specialUse\|location`，后台保活远程连接） | 上游原样（无 fork 块可保留） | 06/07 的 Manifest 挂点（`FOREGROUND_SERVICE_MICROPHONE` + 权限）以**独立 service 条目**并列落进同一区域，不与它共用块 |
| `DshFlutterEngine.kt` | +28/−2：`plugins.add` 重构（`val runtime = RuntimePlugin()`）＋内联注册新通道 `…/remote_background`（4 方法） | 上游原样 | **上游自己开始用「引擎工厂内联通道」模式**；06 的 wake 注册行落同一 `.also{}` 块，原 :58-60 行位已变 |
| `MainActivity.kt` | +3：`RemoteBackgroundService.onHostStarted/onHostStopped` 生命周期两处 | 上游原样 | 07 的 4 处生命周期挂点与这两处共存，移植时逐处核对 |
| `speech/CallCapture.kt` | +6/−1：静音期 `onLevel(0.0)` 只发一次（`mutedLevelSent` 去重） | 上游原样 | 05 的 AEC 接入点（增益/电平之前）不变，但电平消费语义变了——AEC/诊断移植后按新行为验证 |
| `app/lib/app.dart` | +12：`didHaveMemoryPressure`（PetSheets/BotAvatar 缓存回收）、`remoteBackgroundProvider` watch、3 个 import | 上游原样 | 01/06 的 app.dart 挂点（import、`warmLocalTts()`、`navigatorKey`）在重排后的文件上重新锚定 |
| `app/lib/state/app_info.dart` | +1/−1：版本默认值 `1.3.0+1` → `1.4.1+1` | 上游原样 | 09 诊断页引用的版本常量随上游走 |

**新触点核对结论**：上游 80 提交（240 文件，+14020/−937）**未触及 §2 任何一个高危热点**——`SpeechPlugin.kt`、`speech_settings.dart`（`CallSettings`）、`voice_settings_page.dart`、`settings_widgets.dart`、`voice_call_page.dart`、`voice_call.dart`、`gradle.properties`、`speech_fakes.dart`、`companion_voice_source.dart`、`PcmStream.kt` 全部 0 改动。新内容集中在已登记的 6 个 B 列挂点文件自身的上游侧前移（上表）＋fork 无关域（remote 后台服务、pet overlay、companion、workshop、非 speech 的 l10n parts、docs/guide）。speech 域仅有的上游小改：`deepseek_speech.dart` 零拷贝 yield（+2/−1）、`ui/speech/call/call_parts.dart` 的 `CaptionWindow` 改 stateful 缓存 TextPainter（+48/−15）、`test/speech/voice_call_page_test.dart` +22——**07 移植时须一并接住上游对该页新增的测试**。

**无需新增登记行**：新触点全部落在既有 B 列挂点文件上；无新插件文件、无新 Activity 分支、无新设置结构（`CallSettings` 零改动）。

### 2026-11-30 同步回填（MIC-114：self-dev 线合并上游 48 提交）

**范围**：`upstream/main` `c4b6f4810` → `3096d7707`（48 提交，296 文件，+11775/−1113）。self-dev 侧同时带有 MIC-95~107 的语音域落地（49 提交），因此这次是双向合并，不是快进。同步前后打 `archive/self-dev-{before,after}-sync-20261130` tag。

**实际内容冲突 2 处**（`git merge-tree` 预演与实际一致），全部落在既有挂点：

| 文件 | 命中行 | 上游改了什么 | 落法 |
|---|---|---|---|
| `app/lib/ui/speech/voice_call_page.dart` | 07 | `feat/feel-grammar`：开页反馈 `HapticFeedback.mediumImpact()` → `Feel.press()`；「在听」一次性的 `HapticFeedback.mediumImpact()` → `Feel.moment(Haptic.micOn, Cue.micOn)`，条件仍是 `_since == null` | 保留 fork 的宿主控制器装配（`conversation`/`verbatimInput`/`recognizer`/`enhance*` choices）与 `_rang`（`_call.startedAt` 判定，收起后重推不重放「在听」）；反馈改用上游 `Feel` 两个调用。`_since` 仍是 `_call.startedAt` getter，不写回字段 |
| `tooling/companion/memory-model-fixtures.json` | 无（工具链文件） | `test(companion): re-pin the memory replay's bundle.dart`：只改 `app/test/support/bundle.dart` 一行 sha256 | self-dev 侧只有行尾归一（LF）造成的整文件差异；取 self-dev 版 + 上游新 sha256，55 个源哈希复核全中 |

**自动合并但需人工核对的热点**：

| 文件 | 结论 |
|---|---|
| `AndroidManifest.xml` | 上游本批未动 FGS/权限区；fork(wake) 的 `FOREGROUND_SERVICE_MICROPHONE` + `WakeWordService` 与 fork(call) 的 `MODIFY_AUDIO_SETTINGS`/`supportsPictureInPicture` 原样保留 |
| `DshFlutterEngine.kt` | 上游新增 `feel/FeelPlugin` 注册；fork(voiceprint) 与 fork(wake) 两行仍在同一 `.also{}` 块内，顺序与注释未丢 |
| `settings_widgets.dart` | 上游新增「声音与触感」入口；self-dev 该文件本就零 fork 改动（第 08 行的重排只在 fix 线），取上游版即可 |
| `speech/call/call_backdrop.dart` | 上游在文件前部改 `CaptionWindow` 侧；fork(call) 的 `callCardBackdrop` 尾部追加块完整保留 |
| `SpeechPlugin.kt`、`speech_settings.dart`、`voice_settings_page.dart`、`voice_call.dart`、`speech_audio.dart`、`PcmStream.kt`、`gradle.properties`、`speech_fakes.dart` | 本批 0 改动，无需处理 |

**新触点核对结论**：上游本批无新的语音插件文件、无 `MainActivity` 分支、无 `CallSettings` 字段；新增内容集中在 feel（触感/音效语法，`feel/` 包 + `FeelPlugin` + iOS `FeelChannel` + 设置页「声音与触感」）、PR/CI 侧栏状态、本地插件包导入、伙伴小屋聊天记录、1.5.0 版本与鸿蒙图片库配方。**不需新增登记行**；07 的通话页是唯一与 feel 语法相交的 fork 页面，已按上表接住。

**验证**：`flutter analyze` 0 issue；`test/speech` 181 通过、`test/feel` 19 通过；`l10n_merge --check`（81 parts / 9215 keys）与 `guide_sync --check`（38 文件）通过；记忆回放清单 55/55 源哈希一致。`test/launch` 6 张新 golden 在本机 macOS 渲染下 0.10% 像素差，同一测试在纯净 `upstream/main` 工作树复现同样 6 项失败，判定为渲染环境差异，未改基线。

### 2026-12-01 同步回填（MIC-116：self-dev 线合并上游 40 提交，v1.6.0/1.6.1）

**范围**：`upstream/main` `3096d7707` → `f990e0694`（40 提交，189 文件，+7404/−3244，含 release 1.6.0 / 1.6.1）。这条线接在 11-30 那次同步之上（`sync/upstream-20261130` → `sync/upstream-20261201`），是纯 merge 吸收，不重放 fork 历史。

**实际内容冲突 2 处**（另 1 处同名文件已能自动合并），全部落在既有挂点：

| 文件 | 命中行 | 上游改了什么 | 落法 |
|---|---|---|---|
| `app/lib/ui/shell/root_gate.dart` | 07 的 `CallCardLayer` 包层 | `feat(launch)`：开屏改成鲸鱼动画、**每次冷启动都播完整一轮**，`LaunchController.ready()` 去掉 `waitsForEngine` 参数、`_coldHold` 不再看 `coldEngine` | 取上游版（`launch.ready()` 无参）：fork 侧的 `waitsForEngine`（默认动画只在引擎现起时播完）已被上游语义取代，删掉不保留；`fork(call)` 的 import 与 `CallCardLayer` 包层逐字放回 |
| `app/lib/ui/speech/voice_call_page.dart` | 07 | 本批只改 2 行：`Feel.press()` / `Feel.thud()` → `Feel.haptic(Haptic.…)`（通话起止只震动、不出声，声音交给麦克风自己的 `_arrived`） | 取 fork 版（宿主控制器装配、`_rang` 语义原样），只叠这 2 行；该文件其余部分已在 11-30 同步里对齐过 3096d7707 |
| `tooling/companion/memory-model-fixtures.json` | 无（工具链文件） | 本批未动；11-30 已按上游新 sha256 定版 | 自动合并，无需处理 |

**自动合并但需人工核对的热点**（本批上游只动了其中 1 个）：

| 文件 | 结论 |
|---|---|
| `voice_settings_page.dart` | 上游 +5/−1：两处删除确认前加 `Feel.thud()`（语音模型、流式 ASR 模型）。fork 的三个分区（`VoiceprintGateSection` / `VoiceEnhanceSection` / `WakeSection`）与 `speechVoiceLabel` 均原样保留 |
| `AndroidManifest.xml`、`DshFlutterEngine.kt`、`MainActivity.kt`、`app/lib/app.dart`、`SpeechPlugin.kt`、`speech_settings.dart`、`PcmStream.kt`、`gradle.properties`、`speech_fakes.dart` | 本批 0 改动，fork 块（wake FGS/权限、voiceprint/wake 注册行、call 的 MODIFY_AUDIO_SETTINGS/画中画）自动合并无损 |

**新触点核对结论**：本批上游集中在启动动画（鲸鱼第五版 + 4.3 s 时间线 + `whale_motion.dart`）、feel 音效扩展（6 个新 `Cue`）、视频壁纸与带声音的启动视频、公测满月弹窗、伙伴小屋与 workshop 若干修复。**无新插件文件、无 `MainActivity` 分支、无 `CallSettings` 字段、无 `dsh/speech` 方法**，不需新增登记行。唯一的 fork 语义让位是 `waitsForEngine`（见上表），它本来就只为「默认动画别拖住冷启动」而存在，上游把默认动画改成固定播完一轮后该分支不再有意义。

**验证**：`flutter analyze` 0 issue；`test/{feel,launch,arch,speech,state}` 1243 通过、23 失败**全部**是 `test/launch` 的 golden（0.07% 像素差），同一命令在纯净 `upstream/main` 工作树复现**逐条相同**的 23 项失败，判定为 macOS 渲染环境差异；`test/{l10n,companion}` 981 通过（26 skip）；`l10n_merge --check`（81 parts / 9227 keys）与 `guide_sync --check`（38 文件）通过；上游残留 CRLF 的 8 个新文件按 R8 重导为 LF。**真机**：Pixel 4 / Android 13 覆盖安装 1.6.1（build 12011223，保留数据）——启动动画自播自走、引擎运行中、单轮对话收发、设置页三套 fork 语音分区、通话起→收起卡片→PiP→挂断清场，均通过，无 fatal/ANR。

### 2026-12-06 同步回填（MIC-116：self-dev 线合并上游 391 提交，v1.7.0）

**范围**：`upstream/main` `f990e0694` → `dca382c5f`（391 提交，1451 文件，+178176/−17759）。这是迄今最大的一次同步：上游把手机端从 1.6.1 推到 **1.7.0**，并新增**后台通话**（`speech/VoiceCallService.kt`、`callStart` 的 `background`/`title`、`callBackground` 通道方法、`CallSettings.background`、通话页 `keepInBackground`/`callTitle`/通话中会话记账/字幕在恢复时重启），同时把运行时输入换代（proot 5.1.107.104 + 12 个新补丁，`runtime/out` 必须按新 pins 重建，不能沿用旧 r15 产物）。

**实际内容冲突 14 个文件 20 处**（`git merge-tree` 预演未做，直接 merge 后按本表处理）：

| 文件 | 命中行 | 上游改了什么 | 落法 |
|---|---|---|---|
| `speech/SpeechPlugin.kt` | 05/07 | 后台通话：新增 `MainActivity` import、`callStart(background, title)`、`callBackground` case、`VoiceCallService` 启停与回调 | 一个签名吃下两边：`startCall(bargeIn, pause, background, title, enhance, softwareAec, aecLevelDb, micGain, offset)`；import 两条都留；`endCall` 的 `Voiceprint.endCall()` 与 `VoiceCallService.stop()` 并存 |
| `app/lib/speech/speech_audio.dart` | 07/08 | `startCall` 增 `background`/`title`，新增 `callBackground()` | fork 的 `enhance/softwareAec/aecLevelDb/micGain/offset` 与上游两参数并成同一方法；`probeMic` 与 `callBackground` 都留 |
| `app/lib/speech/call/voice_call.dart` | 07 | `backgrounded()/resumed()`、`setBackground()`、后台事件、`keepInBackground`/`callTitle` | 取上游逻辑；fork 的 `enhance*` 指派跟着新签名走 |
| `app/lib/ui/speech/voice_call_page.dart` | 07 | 页面自建控制器的 `keepInBackground`/`callTitle`、`callChatProvider` 记账、`_startLiveWords` 抽出、`didChangeAppLifecycleState` 改 `backgrounded()/resumed()` | 保留 fork 的宿主装配（`conversation`/`verbatimInput`/`enhance` choices、`_rang`、宿主控制器注入），接住上游全部新增；两套 import 并集。**fork 语义让位**：先前「切后台不主动结束通话」（为锁屏叫醒）的注释与空实现，改由上游的 `backgrounded()` + 后台通话前台服务承担——默认开（`CallSettings.background` 默认 true），关掉才按上游语义结束 |
| `app/lib/state/voice_call_host.dart` | **fork 新挂点** | 无冲突 | 上游的后台通话只会接在页面自建控制器上；自研分支通话一律走宿主，因此 `makeChatCallController` 补 `keepInBackground`/`callTitle`，宿主 `container.listen` 补 background 变化 → `setBackground`（收起后仍生效）。`collapsed_call_flow_test` 加一条钉住 |
| `app/android/app/build.gradle.kts` | 09 | 新增 `buildFeatures { buildConfig = true }` | 与 fork(voiceprint) 的 `testOptions.unitTests.isReturnDefaultValues` 并存 |
| `app/android/app/src/main/AndroidManifest.xml` | 06/07 | 新增 `VoiceCallService` 与 `FOREGROUND_SERVICE_MICROPHONE` | 同一条权限声明合并为一行（wake 与通话服务共用），`VoiceCallService` 与 `WakeWordService` 并列 |
| `app/lib/l10n/parts/speech_{zh,en}.arb` | 02~09 | 改写 `speechInsecure` 文案 | 取上游新文案 + fork 的声纹/唤醒键；`app_*.arb` 与 `gen/` 由 `l10n_merge.py` 重生成（81 parts / 9424 keys） |
| `tooling/companion/memory-model-fixtures.json` | 无 | 一批测试源换哈希 | 取上游清单，`prepare-memory-fixtures.py` 复核 55/55 与树内一致（fork 未改这些源） |
| `.github/workflows/ios-compile.yml`、`app/test/feel/feel_test.dart` | 无 | `archive_only` 输入、HarmonyOS 触感用例 | 取上游版（fork 无改动），按 R8 重导 LF |

**自动合并但需人工核对的热点**：`DshFlutterEngine.kt`（上游注册区继续前移，fork(voiceprint)/fork(wake) 两行仍在）、`MainActivity.kt`（上游 +4 行后台服务生命周期，fork(call) 的 5 个 case 与 16 处生命周期挂点全在）、`app.dart`、`voice_settings_page.dart`（上游新增「后台保持通话」开关，fork 三套分区原样）、`speech_settings.dart`（上游 `CallSettings` 只加 `background` 字段，fork 未加字段）、`PcmStream.kt`、`CallCapture.kt`、`gradle.properties`、`root_gate.dart` 均零冲突。

**新触点核对结论**：本批唯一新增的 B 列挂点是**后台通话**（服务 + `callStart` 两个可选参数 + 页面生命周期语义），已按上表接住；其余是 companion/phone/theme/docs 等 fork 无关域。`CallSettings` 的 fork 字段仍为零新增。**运行时**：proot 与补丁换代，`tooling/build-apk.sh` 前必须 `runtime/build-runtime.sh arm64-v8a` 重建 `runtime/out`（版本 `r15-dsh0.2.2-rc.1-…-22a8e0123ece`）。

**验证**：`flutter analyze` 0 issue；`test/{speech,feel,state,arch}` 1160 通过；`test/{companion,l10n,launch}` 1747 通过（26 skip）、23 失败**全部**是 `test/launch` golden，纯净 `upstream/main` 工作树复现**逐条相同**的 23 项；`l10n_merge --check`（81 parts / 9424 keys）与 `guide_sync --check`（38 文件）通过；记忆回放清单 55/55；上游本批 6 个 CRLF 文件按 R8 重导为 LF（独立提交）。**真机**：Pixel 4 / Android 13 覆盖安装 1.7.0（保留数据）——鲸鱼开屏→运行时热更新→引擎「本机运行中」→一轮对话往返、设置页三套 fork 分区（声纹门控/通话增强/唤醒词）与上游新「后台保持通话」开关、通话起→收起卡片→PiP（浮在系统设置上）→挂断。详见 PR 描述。

---

### 2026-12-11 同步回填（MIC-120：self-dev 线合并上游 224 提交，v1.8.0/1.8.1/1.8.2）

**范围**：`upstream/main` `dca382c5f` → `255c5b881`（224 提交，2328 文件，+184403/−60129），版本从 1.7.0 推到 **1.8.2**。纯 merge 吸收，未重放 fork 历史。运行时补丁新增 13 个 diff（piai 用量快照/断流、companion 回执、屏幕行等），`pins.json` 与 `series` 已随 merge 更新。

**实际内容冲突 9 个文件**（`git merge-tree --write-tree` 预演即同名单）：

| 文件 | 上游改了什么 | 落法 |
|---|---|---|
| `MainActivity.kt` | 新增 `android.view.Display` import；`onPause` 去掉 `framesActive = false`、`applyRefreshRate()` 改为无条件调用；新增 `PhoneControl.onAppVisibilityChanged` | import 取并集；`onPause` 保留 fork(call) 的锁屏判定与「画中画不停帧」分支（`!isInPictureInPictureMode` 才 `framesActive = false`），`applyRefreshRate()` 留在分支外与上游一致，尾部接 `onAppVisibilityChanged` |
| `app.dart` | 新增 `visit_days_state.dart` import | 与 fork(wake) 的 `wake_state.dart` import 并列 |
| `companion_voice_source.dart` | `_deepseek(...)` 改名导出为 `fetchDeepSeekCompanionVoice(..., timeout:)` | 调上游新签名，保留 fork(tts) 的 `edge` 分支 |
| `companion_voice_source_test.dart` | 新增 deepseek/connection/settings 等 import | 与 fork(tts) 的 `edge_tts.dart` import 并列 |
| `launch_state.dart`、`root_gate.dart`、`phone/PhoneCore.kt`、`feel_test.dart` | 上游本批这 4 个文件是 **CRLF**，与 R8 归一后的 LF 版本整文件冲突 | 按 R8 用「去 CR →`git merge-file` 三方合并」：3 个文件直接干净合并（fork 内容零丢失），`root_gate.dart` 只剩 1 处 import 冲突（`ui_mode_state.dart` 与 `call_card_layer.dart` 并存） |
| `tooling/companion/memory-model-fixtures.json` | 一批测试源换哈希 | 取上游清单后 `prepare-memory-fixtures.py` 重签（56 源） |

**自动合并但需人工核对的热点**：`DshFlutterEngine.kt`（fork(voiceprint)/fork(wake) 注册行仍在）、`SpeechPlugin.kt`（6 处 fork 标记全在，`CallSettings` 仍零新增字段）、`AndroidManifest.xml`、`build.gradle.kts`、`voice_settings_page.dart`、`voice_call_page.dart`、`PcmStream.kt`、`CallCapture.kt` 均零冲突；`git grep "fork("` 39 → 40 文件（新增的是上游测试文本里的同形串，不是挂点）。

**新门禁**：上游新增 `tooling/check_docs_hygiene.py`（要求 `docs/design/` 全量登记进 `docs/architecture.md` §5.3、源码注释不许引用不存在的文档）。fork 的 9 篇设计稿此前未登记、`call_surface_state.dart` 注释指向 fix 线已不存在的 `wake-call-on-companion.md`，本批一并补登记并把注释改指 `call-surface-handoff.md`；`check_docs_hygiene` 现为 OK。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel}` 1208 通过；全量 `flutter test` 17789 通过、379 跳过、1024 失败**全部**是 golden 像素差异（本机字体不是 CI 用的 Noto CJK 20230817 + NotoColorEmoji 2.051）；对非 golden 命名的套件单跑复核，115/115 失败同样全是 `Pixel test failed`；同一 `access_golden_test` 在纯净 `upstream/main` 工作树复现**逐字节相同**的偏差（`access_pick_light` 两侧均 3.04% / 40063px）。`l10n_merge --check`（85 parts / 9872 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`check_docs_hygiene` 通过。Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过。**构建**：`tooling/build-apk.sh --debug -f arm64` 成功（`app-arm64-debug.apk`，1.8.2 / 12111324，Kotlin 与 Dart 全量编译）。**release 未构建**：本机是 macOS，`runtime/build-runtime.sh` 只支持 x86_64 Linux 宿主，新 pins 的 `runtime/out` 无法在此重建，故 release 的运行时包检查无法通过（非 fork 代码问题）。**真机**：未运行。

### 2026-12-13 同步回填（MIC-121：self-dev 线合并上游 52 提交，v1.9.0 / DSH 0.3.0-rc.1）

**范围**：`upstream/main` `255c5b881` → `94dec6671`（52 提交，1766 文件，+156193/−58543，含 release 1.9.0）。版本 1.8.2 → **1.9.0**，引擎 0.2.2-rc.1 → **0.3.0-rc.1**（Node 24.22.3）。仍按 R8 用 merge 吸收，不重放 fork 历史；前后打 `archive/self-dev-{before,after}-sync-20261213` tag。

**实际内容冲突 1 处**（`git merge-tree` 预演与实际一致）：

| 文件 | 命中行 | 上游改了什么 | 落法 |
|---|---|---|---|
| `tooling/companion/memory-model-fixtures.json` | 无（工具链文件） | 伙伴小屋一批测试源换哈希 | 取合并后的 `memory-replay-cases.json`，`prepare-memory-fixtures.py` 重签（56 源，sha256 62bfb0bf…） |

**行尾**：上游本批 6 个文件仍是 CRLF（`timeline_state.dart`、`timeline_sheet.dart`、`html_block.dart`、`connectors_page.dart`、`auto_resume_banner.dart`、`timeline_state_test.dart`），按 R8 单独提交归一为 LF（内容零差异）。

**自动合并但需人工核对的热点**：`MainActivity.kt`、`DshFlutterEngine.kt`（fork(voiceprint)/fork(wake) 注册行仍在）、`SpeechPlugin.kt`（6 处 fork 标记全在）、`AndroidManifest.xml`、`voice_settings_page.dart`、`voice_call_page.dart`、`PcmStream.kt`、`CallCapture.kt`、`app.dart`、`root_gate.dart` 均零冲突；`git grep "fork("` 命中文件数上升是上游新文案/测试里的同形串（如「从这里分叉」的 `reply_versions_test.dart`），不是新挂点。`CallSettings` 仍零新增字段。

**验证**：`flutter analyze` 0 issue；`test/{state,speech,feel,arch,voice,phone}` 2459 通过、1 跳过、78 失败全为 golden 像素差；`test/companion` 2693 通过、3 失败（SQLite 文件锁超时/顺序断言）在纯净 `upstream/main` 工作树逐例复现，判定为本机 macOS 环境差异；`test/{chat,engine,update,settings}` 3396 通过、250 失败全为 `Pixel test failed`，`dnd_mode_golden_test` 8 张在纯净上游工作树给出**完全相同**的偏差（如 `dnd_first_visit_dark` 两侧均 1.02% / 15887px）。`l10n_merge --check`（92 parts / 10326 keys）、`guide_sync --check`（40 文件）、`sync-skill --check`、`check_docs_hygiene` 通过。

**构建**：本机 macOS 跑不了 `runtime/build-runtime.sh`（只支持 x86_64 Linux），release 的运行时输入取官方 1.9.0 arm64 发布 APK 的 `assets/runtime` 与 4 个 JNI 库（`tooling/check_runtime_bundle.py arm64` 通过：schema 1、runtimeVersion `r16-dsh0.3.0-rc.1-node24.22.3-ubuntu24.04.5-48b320360490`）。`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：1.9.0 / build **12132142** / 310.4 MB。

**真机**：Pixel 4（Android 13）与 Xperia 1 IV（XQ-CQ72，Android 14）均 `adb install -r` 覆盖 1.8.2，`firstInstallTime` 未变（数据保留）。
- Pixel：冷启动 → 运行环境更新（191 MB，界面写明对话与文件保留）→ 引擎页 **DSH v0.3.0-rc.1 / Node 24.22.3 / 运行中**；新会话发「看看工作区…」走完一轮 6 步工具链（含被拒的 `danger-full-access` 提权与 glob/read/search 交叉验证），1 分 06 秒出最终回答；语音设置三套 fork 分区齐全（声纹门控默认关、通话增强 -42 dBFS/1.0×、唤醒词 肥鱼/灵敏）；通话全屏页（在听）→ 收起为底部卡片 → Home 进系统画中画（`mLastReportedPictureInPictureMode=true`）→ 挂断清场，`SoftwareAec` 全程 `callActive=true` 并打出 `call end`；logcat 无 `FATAL EXCEPTION` / ANR。
- Xperia：1.9.0（12132142）覆盖安装成功，关于页显示 1.9.0，引擎「本机」在线、历史会话保留；验证中途无线 adb 掉线（端口 37713 拒连）未能复跑对话/通话，需下轮补。
- 已知非本批问题：Pixel 屏幕边缘的绿色描边是 fork 的 Accessibility「操控手机」光带（`phone/a11y/EdgeBeam.kt`）遗留开启状态，与本包无关。

### 2026-12-15 同步回填（MIC-124：self-dev 线合并上游 25 提交，v1.9.1 / v1.9.2）

**范围**：`upstream/main` `94dec6671` → `99185ce48`（25 提交，448 文件，+26776/−3196），版本 1.9.0 → **1.9.2**（含 release 1.9.1、1.9.2）。仍按 R8 用 merge 吸收，不重放 fork 历史；前后打 `archive/self-dev-{before,after}-sync-20261215` tag。

**实际内容冲突 8 个文件，均为行尾/清单类，无 fork 代码语义冲突**：

| 文件 | 原因 | 落法 |
|---|---|---|
| `PrivilegedDisplayCore.kt`、`feel_patterns.dart`、`timeline_sheet.dart`、`liquid.dart`、`connectors_page.dart`、`feel_test.dart`、`liquid_widget_test.dart` | 上游本批这 7 个文件仍是 CRLF，与 R8 已归一的 LF 版本整文件冲突；fork 相对基点无内容改动（`git diff --ignore-cr-at-eol` 为空） | 取上游 `99185ce48` 内容并按 R8 重导 LF |
| `tooling/companion/memory-model-fixtures.json` | 伙伴小屋一批测试源换哈希 | 取合并后的 `memory-replay-cases.json`，`prepare-memory-fixtures.py` 重签（56 源，sha256 `55aad330…`） |

**自动合并但需人工核对的热点**：`DshFlutterEngine.kt`（fork(voiceprint)/fork(wake) 注册行仍在）、`MainActivity.kt`（fork(call) 各 case 与生命周期挂点全在）、`SpeechPlugin.kt`（fork 标记全在）、`AndroidManifest.xml`、`voice_settings_page.dart`（fork 三套分区 `VoiceprintGateSection`/`VoiceEnhanceSection`/`WakeSection` 与 Edge 朗读入口原样）、`voice_call_page.dart`、`PcmStream.kt`、`CallCapture.kt`、`app.dart`、`root_gate.dart` 均零冲突。**新触点核对结论**：本批上游集中在 feel 触感、宠物贴边/提醒、MCP/连接器设置页、伙伴缓存、性能优化与运行时锁恢复，无新插件/新通道/新 `MainActivity` 分支，不需新增登记行。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel,phone,chat,plugins,providers,pets}` 6950 通过、1 跳过、406 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异，与历次同步一致）；`l10n_merge --check`（93 parts / 10485 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene` 通过；Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过；`python3 -I runtime/tests/test_patch_dsh.py` 通过。

**构建**：本机 macOS 跑不了 `runtime/build-runtime.sh`（只支持 x86_64 Linux），release 运行时输入取官方 1.9.2 arm64 发布 APK 的 `assets/runtime` 与 4 个 JNI 库（`tooling/check_runtime_bundle.py arm64` 通过：schema 1、runtimeVersion `r16-dsh0.3.0-rc.1-node24.22.3-ubuntu24.04.5-421ad73774cb`）。`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：1.9.2 / build **12152209** / 310.7 MB。

**真机**：Pixel 4（Android 13）`adb install -r` 覆盖 1.9.0，`firstInstallTime=2026-11-15 23:34:22` 未变（数据保留）：
- 冷启动 → 运行环境更新 191/191 MB（100%，界面写明对话和文件保留）→ 进入历史会话，引擎状态绿色「本机 · workspace」；设置页「本机引擎 · 运行中 · DSH 0.3.0-rc.1」。
- 会话发「ping-1.9.2-check」走完一轮工具调用（允许本次 `danger-full-access` 后查插件目录）→ 回复「pong，收到。本机插件目录里没有找到 ping 相关插件，版本 1.9.2 有什么需要我查的吗？」，用时 1 分 08 秒 / 2 步。
- 语音设置：朗读声音「Edge 云端（微软）」，三套 fork 分区齐全（声纹门控默认关、通话增强 -42 dBFS / 麦克风增益 1.0×、唤醒词 肥鱼 / 灵敏），上游「后台保持通话」开关在。
- 通话：全屏页「在听」00:04 → 收起为底部卡片 → Home 进入系统画中画（bounds `672,1216-1036,1701`，小窗「在听」）→ 回前台点卡片挂断清场；logcat `SoftwareAec` 全程 `callActive=true` 并打出 `call end`，无 `FATAL EXCEPTION` / ANR。
- Xperia：本次未连接（`adb devices` 仅列出 Pixel 4 USB），跳过安装，待下轮补。

### 2026-12-16 同步回填（MIC-124：self-dev 线合并上游 5 提交，v2.0.0 / DSH 0.3.0-rc.2）

**范围**：`upstream/main` `99185ce48` → `ee03be9f5`（5 提交，516 文件，+129663/−3149），版本 1.9.2 → **2.0.0**；引擎 DSH 0.3.0-rc.1 → **0.3.0-rc.2**（运行时 `r17`），含多 Agent 后端切换（Claude Code / Codex / ACP）、全平台灵动岛与会话完成/失败通知。仍按 R8 用 merge 吸收，不重放 fork 历史；前后打 `archive/self-dev-{before,after}-sync-20261216` tag。

**实际内容冲突 2 个文件**：

| 文件 | 上游改了什么 | 落法 |
|---|---|---|
| `app/lib/app.dart` | 新增 `state/live_activity_state.dart` import、语言切换刷新通知渠道、语言重算刷新 live activity | import 取并集（fork(wake) 的 `app_navigation.dart` 与上游 `live_activity_state.dart` 并列），其余自动合并 |
| `app/lib/ui/shell/root_gate.dart` | 上游仍是 CRLF，与 R8 归一的 LF 整文件冲突；内容仅新增「仅远程模式也提前创建通知渠道」3 行 | 取上游 `ee03be9f5` 内容重导 LF，再逐字放回 fork(call) 的 `CallCardLayer` import 包层 |

**自动合并但需人工核对的热点**：`DshFlutterEngine.kt`、`MainActivity.kt`、`SpeechPlugin.kt`、`AndroidManifest.xml`、`voice_settings_page.dart`、`voice_call_page.dart`、`PcmStream.kt`、`CallCapture.kt`、`build.gradle.kts` 均零冲突，fork 块与三套语音分区完整。本批上游新增 Agent 设置入口（设置 › AI › Agent，默认 `DSH`），无新 fork 挂点。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel,phone,plugins,providers,pets,agents,notify}` 4607 通过、108 跳过、258 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异）；`l10n_merge --check`（103 parts / 11038 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene` 通过；Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过；`runtime/tests/test_patch_dsh.py` 通过。

**构建**：本机 macOS 跑不了 `runtime/build-runtime.sh`（只支持 x86_64 Linux），release 运行时输入取官方 2.0.0 arm64 发布 APK 的 `assets/runtime` 与 4 个 JNI 库（`tooling/check_runtime_bundle.py arm64` 通过：schema 1、`r17-dsh0.3.0-rc.2-node24.22.3-ubuntu24.04.5-3909bb1ea8f6`）。**构建坑**：官方 APK 解出的文件时间戳均为 1981，且本版 `manifest.json` 与上版同为 13004 字节，Gradle 增量资产打包会复用旧 `r16` manifest（与新 rootfs 混装）；清理 `app/build` 并 `touch runtime/out/arm64-v8a` 后重建解决，产物核对 APK 内 manifest 为 `r17` / `rootfsBytes=201216924`。`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：2.0.0 / build **12160918** / 313.0 MB。

**真机**：Pixel 4（Android 13）`adb install -r` 覆盖 1.9.2，`firstInstallTime=2026-11-15 23:34:22` 未变（数据保留）：
- 冷启动 → 运行环境更新 192/192 MB（17%→100%，界面写明对话和文件保留）→ 进入历史会话，引擎状态绿色「本机 · workspace」；设置页「本机引擎 · 运行中 · DSH 0.3.0-rc.2」，并出现上游新「Agent：DSH」入口。
- 会话发「ping-rc2-check」→ 回复「pong，rc2 这个也收到了。」（3.5 秒 / 1 步）；此前「ping-2.0.0-check」在旧运行时上也已往返通过。
- 语音设置：朗读声音「Edge 云端（微软）」，三套 fork 分区齐全（声纹门控默认关、通话增强 -42 dBFS / 麦克风增益 1.0×、唤醒词 肥鱼 / 灵敏），上游「后台保持通话」开关在。
- 通话：全屏页「在听」00:03 → 收起为底部卡片 → Home 进入系统画中画（小窗「在听」）→ 回前台点卡片挂断清场；logcat `SoftwareAec` 全程 `callActive=true` 并打出 `call end`，无 `FATAL EXCEPTION` / ANR。
- Xperia：本次每日巡检时未连接（`adb devices` 仅列出 Pixel 4 USB），跳过安装。

### 2026-12-17 同步回填（MIC-124：self-dev 线合并上游 1 提交，v2.0.0 pet AOT 修复）

**范围**：`upstream/main` `ee03be9f5` → `98ae86908`（1 提交，2 文件，+74/−6：`pet_signals.dart` 修复 Dart AOT LICM 空指针、`live_activity_test.dart` 补测），版本仍为 2.0.0。按 R8 用 merge 吸收，零冲突；前后打 `archive/self-dev-{before,after}-sync-20261217` tag。

**验证**：`flutter analyze` 0 issue；`test/{pets,notify,arch,speech,state,feel,phone,plugins,providers,agents}` 4608 通过、108 跳过、258 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异）；`l10n_merge --check`（103 parts / 11038 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene` 通过。

**构建**：运行时沿用官方 2.0.0 arm64 发布 APK 的 `assets/runtime` + 4 个 JNI 库（`check_runtime_bundle.py arm64` 通过，`r17-dsh0.3.0-rc.2-node24.22.3-ubuntu24.04.5-3909bb1ea8f6`，APK 内核 manifest/rootfs 已核对一致）；`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：2.0.0 / build **12170909** / 313.0 MB。

**真机**：Pixel 4 未连接（USB 不在 `adb devices`）；Xperia 无线调试广播端口拒绝连接，未出现在 `adb devices`。两者均跳过安装，不阻塞推送。

### 2026-12-18 同步回填（MIC-124：self-dev 线合并上游 6 提交，v2.1.0 / DSH 0.3.0-rc.2）

**范围**：`upstream/main` `98ae86908` → `9238e7d82`（6 提交，1251 文件，+357479/−9970），版本 2.0.0 → **2.1.0**；含 release 2.1.0、蜂巢多 Agent 协作与 Windows 桌面端、多 Agent 自定义模型渠道/网关、插件原生插槽对齐、新增日语/俄语/西班牙语/韩语四语言与六语 README。按 R8 用 merge 吸收；前后打 `archive/self-dev-{before,after}-sync-20261218` tag。

**实际内容冲突 3 个文件**：

| 文件 | 上游改了什么 | 落法 |
|---|---|---|
| `app/lib/ui/shell/root_gate.dart` | 上游仍是 CRLF（新增桌面平台分支、启动就绪选择子与配对请求处理） | 取上游 `9238e7d82` 内容重导 LF，再放回 fork(call) `CallCardLayer` import 包层 |
| `app/pubspec.yaml` | 新增 Windows 桌面依赖（`window_manager`/`tray_manager`/`screen_retriever`/`ffi`） | 与 fork(wake) 的 `lpinyin` 并列取并集 |
| `tooling/companion/memory-model-fixtures.json` | 伙伴小屋测试源换哈希 | 取合并后的 `memory-replay-cases.json`，`prepare-memory-fixtures.py` 重签（56 源，sha256 `3c6de335…`） |

**新增语言门禁**：上游新增 ja/ru/es/ko 四语言后，`l10n_merge --check` 报自研分支语音/朗读 138 个字面量键在四语言缺失；在 `companion_{ja,ru,es,ko}.arb`、`speech_{ja,ru,es,ko}.arb` 补入英文兜底文案并重生成 `app_*.arb` 与 `gen/`，独立提交（`ec99623cf`），现为 110 parts / 11523 keys。

**行尾**：上游本批新增的 13 个 `app/windows/` 文件仍为 CRLF，按 R8 单独提交归一为 LF（`a684c7c70`）。

**自动合并但需人工核对的热点**：`DshFlutterEngine.kt`、`MainActivity.kt`、`SpeechPlugin.kt`、`AndroidManifest.xml`、`voice_settings_page.dart`、`voice_call_page.dart`、`PcmStream.kt`、`CallCapture.kt`、`build.gradle.kts` 零冲突，fork 块与三套语音分区完整；`app.dart`、`root_gate.dart` 的 import/包层与既有 fork 挂点均在。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel,phone,plugins,providers,pets,agents,notify,l10n}` 4690 通过、116 跳过、258 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异）；Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过；`l10n_merge --check`（110 parts / 11523 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene`、`runtime/tests/test_patch_dsh.py` 通过。

**构建**：本机 macOS 跑不了 `runtime/build-runtime.sh`（只支持 x86_64 Linux），运行时输入取官方 2.1.0 arm64 发布 APK 的 `assets/runtime` 与 4 个 JNI 库（`tooling/check_runtime_bundle.py arm64` 通过：schema 1、`r17-dsh0.3.0-rc.2-node24.22.3-ubuntu24.04.5-c398859b1d9a`）；`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：2.1.0 / build **12180913** / 316.2 MB，APK 内 manifest 与 rootfs（201205128 字节）已核对一致。

**真机**：Pixel 4（Android 13）`adb install -r` 覆盖 2.0.0，`firstInstallTime=2026-11-15 23:34:22` 未变（数据保留）：
- 冷启动 → 运行环境更新 192/192 MB（100%，界面写明对话和文件保留）→ 历史会话在，引擎绿色「本机 · workspace」；设置页「本机引擎 · 运行中 · DSH 0.3.0-rc.2」。
- 会话发「ping-2.1.0-check」→ 回复「pong，2.1.0 这个也收到了。」（3.9 秒 / 1 步）。
- 语音设置：朗读声音「Edge 云端（微软）」，三套 fork 分区齐全（声纹门控默认关、通话增强：软件回声消除 / 回声门限 -42 dBFS / 麦克风增益 1.0×、唤醒词 肥鱼 / 灵敏），上游「后台保持通话」开关在。
- 通话：全屏页「在听」00:03 → 收起为底部卡片 → Home 进入系统画中画（小窗「在听」）→ 回前台挂断清场；logcat `SoftwareAec` 打出 `call end`，无 `FATAL EXCEPTION` / ANR。
- Xperia：本次未连接（`adb devices` 仅列出 Pixel 4 USB），跳过安装。

### 2026-12-18 补同步回填（MIC-124：同日上游再增 9 提交，v2.1.0）

**范围**：`upstream/main` `9238e7d82` → `82dd2e670`（9 提交，255 文件，+30103/−3214），版本仍为 2.1.0；含蜂巢席位移除/重绑与删除会话自愈、Android 运行时零退出恢复、SSH agent-host 跨设备节点、托管 dsh web 生命周期与外部会话同步、iOS/鸿蒙语音与 Intl.Segmenter 修复、Windows 桌面加固等。按 R8 用 merge 吸收；前后打 `archive/self-dev-{before,after}-sync-20261218b` tag。

**实际内容冲突 4 个文件，均为行尾冲突且 fork 无内容改动**：`PrivilegedDisplayCore.kt`（上游仍 CRLF）与上一批已归一 LF 的 `app/windows/runner/{CMakeLists.txt,flutter_window.cpp,main.cpp}`（上游本批改动仍 CRLF）；均取上游内容重导 LF，零语义冲突。`voice_call_page.dart`、`voice_call.dart`、`DshFlutterEngine.kt`、`MainActivity.kt`、`SpeechPlugin.kt`、`voice_settings_page.dart` 自动合并，fork 块与三套语音分区完整。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel,phone,plugins,providers,pets,agents,notify,l10n}` 4701 通过、116 跳过、258 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异）；Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过；`l10n_merge --check`（110 parts / 11579 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene` 通过。

**构建**：运行时沿用官方 2.1.0 arm64 发布 APK 的 `assets/runtime` + 4 个 JNI 库（`check_runtime_bundle.py arm64` 通过，`r17-dsh0.3.0-rc.2-node24.22.3-ubuntu24.04.5-c398859b1d9a`）；`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：2.1.0 / build **12182049** / 316.3 MB，APK 内 manifest 与 rootfs（201205128 字节）已核对一致。

**真机**：Pixel 4（Android 13）`adb install -r` 覆盖 2.1.0（build 12180913），`firstInstallTime` 未变（数据保留）：冷启动进入历史会话，引擎绿色「本机 · workspace」；设置页「本机引擎 · 运行中 · DSH 0.3.0-rc.2」；发「ping-latest-check」回复「pong，latest 这个收到了。」（4.6 秒 / 1 步）；Edge 云端朗读与三套 fork 语音分区在；通话全屏「在听」→ 收起卡片 → Home 系统画中画 → 挂断清场，logcat 有 `call end`，无 `FATAL EXCEPTION` / ANR。Xperia 在同步构建期间无线调试连接掉线（mDNS 旧广播、IP 不可达），本次未能安装，待重连补装。

### 2026-12-23 同步回填（MIC-129：self-dev 线合并上游 40 提交，v2.2.0 / v2.3.3）

**范围**：上游 `82dd2e670` → `da15c4d81`（40 提交，1094 文件，+227518/−38128），版本 2.1.0 → **2.3.3**（含 2.2.0、2.3.0、2.3.1、2.3.2、2.3.3；新增 Linux/macOS 桌面端、Skydive 实验室、蜂巢/伙伴小屋精修与多语言文案）。按 R8 用 merge 吸收；前后打 `archive/self-dev-{before,after}-sync-20261223` tag。

**实际冲突 6 个文件**：`root_gate.dart`（上游仍 CRLF，取新内容重导 LF 后放回 fork(call) `CallCardLayer` import 包层）；`pubspec.yaml`（上游 2.3.3 版本与 macOS `menu_bar.png` 资产 vs fork(wake) 的 `lpinyin` / wake 资产，取并集）；`app/windows/runner/{CMakeLists.txt,flutter_window.cpp,main.cpp}`（fork 仅行尾改动，取上游内容重导 LF）；`tooling/companion/memory-model-fixtures.json`（fork 仅行尾改动，取上游新哈希）。上游新增 CRLF 文件 `packages/dsh_client/test/hive_watch_test.dart`、`app/macos/.gitignore` 已归一 LF。热点 `MainActivity.kt`、`DshFlutterEngine.kt`、`SpeechPlugin.kt`、`voice_settings_page.dart`、`voice_call_page.dart`、`app.dart` 自动合并，fork 块与三套语音分区完整。

**验证**：`flutter analyze` 0 issue；`test/{arch,speech,state,feel,phone,plugins,providers,pets,agents,notify,l10n}` 4847 通过、168 跳过、258 失败**全部**是 golden 像素差（`Pixel test failed`，本机字体环境差异）；Kotlin 单测 `SoftwareAecTest`/`KaldiFbankTest`/`SpeechGateTest` 通过；`l10n_merge --check`（114 parts / 12116 keys）、`guide_sync --check`（40 文件）、`make_replay_viewer --check`、`sync-skill --check`、`check_docs_hygiene`、`runtime/tests/test_patch_dsh.py` 通过。

**构建**：运行时取官方 2.3.3 arm64 发布 APK 的 `assets/runtime` + 4 个 JNI 库（`check_runtime_bundle.py arm64` 通过，`r17-dsh0.3.0-rc.2-node24.22.3-ubuntu24.04.5-f14c19342b3b`；APK 内 manifest 与官方 sha256 一致，rootfs 201331528 字节与 manifest 一致）；`tooling/build-apk.sh -f arm64 --release --no-companion` 成功：2.3.3 / build **12232041** / 318.2 MB。

**真机（按要求先 Pixel 测试通过，再装 Xperia）**：
- Pixel 4（Android 13）`adb install -r` 覆盖 2.1.0 → 2.3.3；`firstInstallTime` 未变（数据保留）。冷启动进入历史会话，引擎绿色「本机 · workspace」，设置页「本机引擎 · 运行中 · DSH 0.3.0-rc.2」；发「ping-2.3.3-check」回复「pong，2.3.3 也收到了。」（3.9 秒 / 1 步）；语音设置三套 fork 分区与上游「后台保持通话」均在；通话全屏「在听」→ 收起卡片 → Home 系统画中画 → 回前台挂断清场，logcat `SoftwareAec` 打出 `call end`，无 `FATAL EXCEPTION` / ANR。
- Xperia 1 IV（XQ-CQ72，无线 adb）在 Pixel 验证通过后 `adb install -r` 覆盖 2.2.0 → 2.3.3；`firstInstallTime` 保持 `2026-11-16 21:20:25`；冷启动进程存活、`DshLaunch` 完成、无 `FATAL EXCEPTION` / ANR（设备锁屏，未做界面交互）。

---

## 4. MIC-94 验收覆盖对照

- [x] `SpeechPlugin.kt` — §1（03/04/05/09）、§2
- [x] `speech_settings.dart`（CallSettings 10 字段）— §1（08）、§2
- [x] `voice_settings_page.dart` — §1（08）、§2
- [x] `settings_widgets.dart` — §1（08）、§2
- [x] `voice_call_page.dart` — §1（07）、§2
- [x] `gradle.properties` — §1（09）、§2、§3
- [x] `speech_fakes.dart` — §1（04）、§2

---

## 5. 当前状态备注

- **fork(...) 打标：tts 域已打齐（MIC-95/96，`git grep "fork(tts)" 可列全，含 02 Edge 的枚举/edgeVoice/fetch 分支/页面与测试挂点）；其余域仍 0 处。** 打标随各功能点重构任务（MIC-97~103）落地，落地时回填本表。`DshFlutterEngine.kt:58` 仍只有说明注释、未按格式打标。
- **行尾：64 个 CRLF 文件已归一**（独立提交，仅改行尾）；`.gitattributes` 补 `dart/kt/properties/gradle` 及实际出现 CRLF 的 `yml/json/arb/sh/txt/LICENSE` 规则；patch/diff 类 `-text` 条目原样保留。
- 表中 ± 行数以 `origin/main`（基点 `db854f6f7`）为参照；每次同步后如冲突热度与实际不符，勘误保留、不删行。
- **2026-11-28 上游同步（MIC-105）已完成**：self-dev 线 = `c4b6f4810`（上游 80 提交）＋ 地基提交 ＋ 本回填；同步前后打 `archive/self-dev-{before,after}-sync-20261128` tag。self-dev 上 `fork(` 打标仍为 0 处（随 MIC-95~103 落地）；fix 线未动，仍为移植参考。
- **2026-11-30 上游同步（MIC-114）已完成**：self-dev 线合并 `upstream/main` `3096d7707`（48 提交），实际冲突 2 处（通话页 feel 语法、记忆回放清单的 `bundle.dart` 重签），详见 §3 回填；同步前后打 `archive/self-dev-{before,after}-sync-20261130` tag。本批上游新 feel 域（`feel/` 包 + `FeelPlugin` + iOS `FeelChannel` + 「声音与触感」设置）与 07 的通话页相交，已改用 `Feel.press`/`Feel.moment` 并保留 `_rang` 的宿主重推语义；其余热点自动合并、fork 块无损。
- 上游残留 CRLF：19 个文件已随同步按 `.gitattributes` 重导（独立提交，仅改行尾，`git diff --ignore-cr-at-eol` 为空证明）。
- **2026-12-01 上游同步（MIC-116）已完成**：self-dev 线继续合并 `upstream/main` `f990e0694`（40 提交，v1.6.0/1.6.1）；实际冲突 2 处（`root_gate.dart` 的启动语义、`voice_call_page.dart` 的 feel 两行），详见 §3 回填。`waitsForEngine` 随上游「动画固定播完一轮」退场。本批另有 8 个上游 CRLF 文件重导为 LF。
- **2026-11-29（MIC-107 调研）**：第 05 行 AEC 的自建方案落到 `docs/design/software-aec-plan.md`。核心结论：D4 的解法不是换滤波器，而是把通话里所有 AI 声音统一成"解码成 PCM → 喂参考 → 写 `PcmStream`"（Edge/系统 TTS 现在都拿不到参考）；MIC-101 把呼叫流改 `USAGE_MEDIA` 后更依赖这条自建路。落地时按该方案补 B 区挂点，并与 MIC-99 的验收对接。
- **2026-11-29（MIC-107 第一版）**：软件 AEC 已落地（`speech/AecReference.kt`、`speech/SoftwareAec.kt`、`nativemedia/CallClipPlayer.kt` 三个 A 区文件）；B 区新增 `CompanionVoicePlugin` 的通话播放分支、`CallCapture` 的过 AEC 点、`PcmStream.write` 喂参考、`SpeechPlugin` 的 begin/end——均按第 05 行登记。系统 TTS 无参考、诊断靠 `SoftwareAec` logcat；接通话实测后再回填效果。
- **2026-11-29 语音增强设置模块（MIC-107）**：A 区 `ui/settings/voice_enhance_section.dart`（一级页里的分区）、`speech/voice_enhance_settings.dart`、`speech/MicGainProbe.kt`、`nativemedia/CallAudioSettings.kt`；B 区只在 `voice_settings_page.dart` 加一行 `VoiceEnhanceSection()`，`SpeechPlugin.callStart` 增四个可选键（`enhance`/`softwareAec`/`aecLevelDb`/`micGain`），其余挂点沿用 05 行。总开关关 = 上游行为（系统 AEC、无门限、增益 1×、`ClipPlayer`）。`CallSettings` 没有新增字段。
- **2026-11-29 声纹录入域（MIC-98）**：`dsh/voiceprint` 通道已建（`speech/VoiceprintPlugin.kt`，注册在 `DshFlutterEngine` 一行），**`SpeechPlugin.kt` 零改动**——第 2 节里它那行「高，04/05 共用」从此对 04 不再成立，只剩 05/09 的事。`speaker_gate_bridge.dart`/`sherpa_speaker_embedder.dart` 随 98 先落（03 复用，见行 03 备注）。录入增益统一到 `CallAudioSettings.micGain`（不再引入 fix 的 `Voiceprint.fixedGain`）。CAM++ 资产由 97 补齐（见下一条）。验收与偏离清单见 `docs/design/voiceprint-enroll-handoff.md`。
- **2026-11-29 唤醒词落地（MIC-100）**：第 06 行全量落地 self-dev，共享热点（§2 全表）零触碰。`fork(wake)` 打标齐全（`git grep "fork(wake)"` 可列全：引擎注册行、Manifest 权限+service、app.dart 两处、设置页挂点行、pubspec 两处；l10n parts 是生成器输入、按惯例以本表代登记——同 02 行 Edge）。与 fix 线的三处有意差异见 `docs/design/wake-handoff.md` §2（枚举挪 A 区、开通话入口改组合根注入、通知文案随默认词修正）。**真机**：Pixel 4 / Android 13 运行时五条已过（开关→FGS+通知、16k `VOICE_RECOGNITION` 采集、HOME 后台继续听、关闭即停、R9 首启拷贝+SHA 校验实跑）；命中链四条（唤醒推页 / 锁屏 / 通话中忽略 / 外放不自触发）与 8 小时耗电待真人；Xperia / Android 14 安装 + 包内核对已过。**构建注意**：`flutter build apk` 直接出包不带运行环境（启动即「运行环境包不完整」），须 `runtime/out/<abi>/` 就位后走 `tooling/build-apk.sh`，详见 handoff §4 末条。
- **2026-11-29 声纹门控落地（MIC-97，与 MIC-98 并行后按 R8 合并互吸）**：第 03 行按落地实况改写。R3 首次实战：voiceprint* 方法直接落 `dsh/voiceprint` 新通道（不经过 `dsh/speech`），`SpeechPlugin` 的声纹增量 ≈10 行；判定事件 `speechJudge` 也走新通道，`dsh/speech` 的事件流不带声纹字段。CAM++ 资产四件套在 LICENSE 里钉死（sha256 已复核）。合并时与 98 的协调落点：**同一 handler**（98 骨架 + 97 门控 case）、**`voiceprintAvailable` 升级为 embedder 就绪**（98 交接里预留的升级点）、**`VoiceprintKind` 复用 `voiceprint_log.dart`**、**判定日志进水口 `voiceprintVerdictTapProvider`**（诊断页已 watch；MIC-102 接通话前推送后全程采样）。两个有意偏离 fix 线的决策（都进了 voiceprint-gate-handoff）：① `fixedGain/applyGain` 不搬——05 行的 `CallAudioSettings.micGain` 已占住"增益在 AEC 后、电平/判定前"这个位置，再挂第二个就是双倍放大（98 的录入链独立做了同一决策，合并零冲突）；② `SpeakerGate.DUMP` 默认关——排查时改回 true。KaldiFbankTest 两例整段正弦在 fix 线就与自己的段内静默检测矛盾（恒定声无起伏 → 判无人声 → null），已按"先静后说"的语音形信号改写并加一例钉住恒定声行为。
- **2026-11-30 声纹门控补设置入口与状态行（MIC-97，回应用户「开关呢/不知道为什么没拦」）**：新增 A 区 `speech/voiceprint_settings.dart`（R5 独立 provider，键 `speech_voiceprint_v1`，总闸默认关）、`speech/voiceprint_push.dart`、`speech/voiceprint_gate_status.dart`、`ui/settings/voiceprint_gate_section.dart`；B 区新增 `voice_settings_page.dart` 一行 `VoiceprintGateSection()`、`voice_call_host.dart` 两处（openCall 前 await 推送、`_subs` 监听设置/白名单）、`SpeechPlugin.endCall` 一行 `Voiceprint.endCall()`；原生 `Voiceprint.kt` 增 `CallStats`（judged/silent/best）并进 `describe()`。l10n `parts/speech_{zh,en}.arb` +33 键，中英同步已跑。`CallSettings` 仍零新增字段（MIC-102 的四卡/滑条/bias 微调不受影响）。
