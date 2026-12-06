# 通话形态（收起卡片 / PiP / 锁屏 / 常驻通知）handoff

> MIC-101，2026-11-28。基线：self-dev `9d6ac0851`（= 上游 main `c4b6f4810` + MIC-94 地基）。
> 参考实现：`fix/mic-source-unify`（该线上 `voice_call_page.dart` +802/−214、
> `voice_call.dart` +193/−61）。本模块把它在自研分支重建为 A 区组件 + 最小挂点，
> 同时保住上游 `voice_call_page.dart` 的既有功能（backdrop 三分支、伙伴房间通话、
> verbatimInput 逐字模式、iOS 文案分支、liveWordsModel 字幕链、`_shows` 去重、
> image 存在性缓存、`companionSessions` watch——这些全部核对过与上游 HEAD 逐段一致）。

## 已确认（带验证）

**架构**：`VoiceCallController` 归宿主单例 `VoiceCallHost`（`state/voice_call_host.dart`，
纯状态、不 import ui——比参考实现更严：参考版 state→ui 的 import 会撞
`test/arch/import_direction_test.dart` 的方向守卫，展开/推页动作反转给
`ui/speech/call/call_card_layer.dart` 与 `voice_call_page.dart`，宿主只搬状态）。

- 收起 = pop 全屏路由 + 卡片挂 RootGate 的 `CallCardLayer`（`root_gate.dart` 一处包裹）。
- 点卡片 = `host.expanding()` + 卡片层重新 push 复用同一控制器；计时从
  `controller.startedAt` 起算（`voice_call.dart` +3 行小增量），展开不掉回 `--:--`。
- 会话只解析一次：`chat_call.dart` 的 `PinnedSession`——发起页 pop 之后不再回问它。
- 发不出去的句子先持有再补发（`_pendingSend`/`_retrySend`，12 次 ×900ms 后才报
  `CallSendFailed`），不再每段噪声都「没发出去，再说一次」。
- PiP：Android 12+ `setCallActive` 预置 `autoEnter`（`onUserLeaveHint` 再调就晚了）；
  `popSystemNavigator` 兜底；`pictureInPictureChanged` 通知 Dart 换简版布局
  （`CallPipView`，动态光球 + 一句状态，无按钮——小窗单击被系统拿走）；
  进小窗前收掉 root Navigator 上的弹层（`_closeSheets`，"小窗怎么是设置页"的教训）。
- 锁屏：`callScreenLocked` 由原生 KeyguardManager 判断（showWhenLocked 时 Activity
  resumed，Dart 收不到 onPause，判不准）；`leaveCallToLock` 收起时撤 flag，一次返回回
  锁屏；`setCallScreen` 锁竖屏 + PROXIMITY_SCREEN_OFF 贴耳熄屏。
- 音量（2026-11-29 真机复核后改）：通话 TTS 走**媒体用法**（`PcmStream` fork(call) 一律
  `USAGE_MEDIA`——增益按 STREAM_MUSIC 曲线算；voice_communication 在 Pixel 4 的 HAL 是
  固定增益，通话音量 7 与 1 输出功率都是 -33 dB，通话音量滑杆推不动它）；通话中音量键在
  `MainActivity.dispatchKeyEvent` 消费、直调 `adjustStreamVolume(STREAM_MUSIC)`。
  旧的 `volumeControlStream = STREAM_MUSIC` 方案已删：Android 13 的
  `AudioService.getActiveStreamType` 在 MODE_IN_COMMUNICATION 下只看 mode、把未消费的
  音量键强交给 STREAM_VOICE_CALL，窗口的建议流不生效（真机 dumpsys：VOICE_CALL
  7→4→5、MUSIC 一直 17）——fix 线的两半（媒体用法 + volumeControlStream）在真机上只有
  前半真的起作用，后半必须换成键拦截才成立。挂断后不再消费，按键回系统默认；PiP 小窗
  不收按键，走系统默认。`MODIFY_AUDIO_SETTINGS` 必须有（否则 setMode 静默失败、免提键无效）。
- 通知：~~`notify/CallNotification.kt` 常驻"语音通话中"~~ ——**2026-12-06 已删**，
  通话通知改由上游 1.7 的 `VoiceCallService`（前台服务，渠道 `dsh-voice-call` 3094，
  带静音/挂断/计时）承担，理由与真机结论见文末。
- 页面不再因「切到后台」主动结束通话（`didChangeAppLifecycleState` 留空）——
  锁屏叫醒后一秒就退的老 bug 的根治点；真正不可用时采集报 mic_busy 如实结束。

**验证（实际执行的命令与结果，macOS arm64 本机）**：

- `flutter analyze`（app/）：**No issues found**。
- `flutter test test/speech/call_card_controls_test.dart test/speech/collapsed_call_flow_test.dart
  test/speech/collapsed_card_hit_test.dart test/state/call_surface_state_test.dart`：
  **全绿**（收起后他处可点、拖动不出屏、计时接着走、PinnedSession、补发、PiP 事件
  监听不随页面走、原生通话标志、小窗动态光球/光晕/底片、收起弹回读原因等 29 条）。
- `flutter test test/speech/voice_call_test.dart test/speech/voice_call_page_test.dart
  test/shell/root_gate_autostart_test.dart`：**全绿**（上游自己的控制器/页面/根门
  测试无回归——中途修过一次：`_shows()` 去重必须保留，纯麦克风电平不重建页面）。
- `flutter test test/speech test/state test/arch`：**全绿**（含
  `import_direction_test.dart`：state→ui 零新增边，为此加了 `voice_state.dart`
  的 `VoicePermissionGranted` extension）。
- `flutter test test/common test/shell`：**+335 / −66，失败集合与基线（干净
  9d6ac0851 工作树同跑）逐条一致**——66 条全是本机渲染环境的既有 golden 失败
  （MIC-94 报告的约 1009 条机器基线的一部分），零新增。
- `gradle :app:compileArm64DebugKotlin`：
  **编译通过**（MainActivity 5 个 case + 生命周期、CallNotification、Manifest）。
- `gradle :app:testArm64DebugUnitTest`：**2495 例，7 失败**（ProotTempFilesTest /
  L2sMigrationTest，文件系统环境差异），**与基线同一组 7 条逐条一致，零新增**。
- `python3 app/tool/l10n_merge.py --check`：79 parts / 8994 keys 通过。

**2026-11-29 音量修复轮（真机复核 MIC-101 验收的「音量键调媒体流」不符后）**：

- 改动：`PcmStream` usage 一律 `USAGE_MEDIA`（fix 线既有 delta 补搬，fork(call) 打标）；
  `MainActivity` 删 `volumeControlStream`、加 `dispatchKeyEvent` 音量键拦截。
- 依据：Air-DSH Pixel 4 / Android 13 / self-dev 1.4.1 dumpsys（VOICE_CALL 7→4→5、
  MUSIC 恒 17、通话 TTS 在 VOICE_COMMUNICATION 上）+ AOSP 13
  `AudioService.adjustSuggestedStreamVolume`/`getActiveStreamType`（mode 强制通话流，
  建议流仅在通话流不活跃时兜底）+ `PhoneWindowManager`（手机上音量键 PASS_TO_USER，
  Activity 可消费——相机快门键同机制）。
- `flutter analyze`（app/）：**No issues found**。
- `flutter test test/speech/call_card_controls_test.dart test/speech/collapsed_call_flow_test.dart
  test/speech/collapsed_card_hit_test.dart test/state/call_surface_state_test.dart`：**全绿**。
- `gradle :app:compileArm64DebugKotlin`：**编译通过**。
- `gradle :app:testArm64DebugUnitTest`：与基线同一组既有环境失败，零新增。
- 待真机复核：见「未解决」第 1 条更新。

## 已排除（别再走一遍）

- **参考实现里 state→ui 的 import**（`voice_call_host.dart` import `voice_call_page.dart`
  等）：在自研分支上直接撞 import_direction_test（只减不增的守卫）。宿主保持纯状态，
  推页/展开反转到 ui 层，行为与测试语义不变。
- **参考实现删掉的 `_shows()` 去重**：上游测试钉住"纯麦克风电平不重建页面"，
  删了必红。保留上游去重 + fork 的 `_collapsed`/`_scheduleLeave` 逻辑合并。
- **参考实现的 `callStatus` 丢了 iOS 文案分支**（`wordsForIos` → iosSpeechCallEnd*）：
  上游有 iOS 分支，抽到 `call_card.dart` 时补回。
- **参考实现把 `call_visuals.dart` 的三处上游性能活儿退回去了**（光晕渐变代替宽
  mask 模糊、8 层描边、CallClock 60fps 截流）：那是上游 perf/call-light-cost 的成果，
  不是本模块需要的。只加 `strength`/`opaque`/`halo` 三个加法参数（小窗需要），
  性能结构原样保留。
- **参考实现的 `streaming_asr_model_state` 字幕链改写**：上游已换成 `liveWordsModel(ref)`
  + `onFailure`，保留上游版；本模块只加 `start:` 参数（宿主已启动过的通话不再启动）。
- **`page_frame.dart` 的 `showLargeTitle`**：核查后发现消费者是 forum/tavern/web/诊断页，
  与通话模块无关，不搬（登记表已更正）。
- **`pushScriptedTestCall`**：属 MIC-103 的 scripted_conversation，未搬。
- 参考实现的 `app.dart`/`app_info.dart` 改动属唤醒词域（MIC-100），未搬。

## 未解决 / 决策点

1. **真机全链路**（2026-11-28 Air-DSH 在 Pixel 4 / Android 13 / self-dev 1.4.1 验过一轮）：
   通过——通话启动（通知 + MODE_IN_COMMUNICATION）、收起卡片（他处可点、计时接着走）、
   PiP 小窗（autoEnter、通话不断）、点通知回全屏、锁屏叫醒（不闪退）、收起后一次返回回锁屏
   （leaveCallToLock）、挂断（通知撤销、音频模式恢复）。**未过**——通话中音量键落
   STREAM_VOICE_CALL 而非媒体流（2026-11-29 已修，见上方修复轮，待重测：①按音量键
   `dumpsys audio` 的 STREAM_MUSIC 应动、VOICE_CALL 不动；②听感随媒体音量档位可听变化；
   ③媒体用法下听筒/免提切换仍正常——通话态媒体流跟随 setCommunicationDevice 的复核）。
   **未验证**——贴耳熄屏（PROXIMITY_SCREEN_OFF 无法 adb 模拟，需贴身测）；音量 +40% 听感、
   音色主观差异、中文音素需人耳。
2. **D1（verbatimInput 逐字模式落点）——拍板：维持上游形态，不引入新挂点。**
   上游 HEAD 的 `verbatimInput` 本来就是 `VoiceCallController` 的一个可选参数
   （`speech/call/voice_call.dart:101`，`conversation.send()` 时决定送逐字文本还是
   带提示词的整句），页面构造控制器的地方从 `widget.conversation` 读 `room.fullMode`。
   host 架构下构造点从页面挪到 `makeChatCallController`（voice_call_host.dart），
   同一个 switch 原样搬过去；页面自有 controller 的测试路径（`_mine`）也保留同款
   接线。逐字判断逻辑本身零改动——上游怎么变我们怎么跟。
3. **D3（PiP/CallNotification 与上游 CompanionAlwaysOnService 两套保活并存）——
   拍板：并存，不合并。** 依据（上游 HEAD 实读）：`CompanionAlwaysOnService` 持
   `PARTIAL_WAKE_LOCK`、跑通知回复（RemoteInput）那条链，保的是"引擎活着可回话"；
   通话侧保的是"Activity 可见→麦克风不被系统掐"（PiP 里 Activity 仍算可见）+
   一条 tap-to-return 的 ongoing 通知（非前台服务）。两者唤醒锁类型、通知渠道
   （`dsh-call` 3092 vs 会话通知）、目的互不重叠，同时运行无资源冲突；合并反而把
   通话模块耦合到上游的常驻对话功能上。通话开始时只停朗读（readAloud.stop，上游
   原行为），不动常驻对话服务。
4. **`VoiceCallController.backgrounded()` 成为无调用方**：页面不再因后台化主动结束
   （PiP/锁屏/前台服务撑麦的场景下这个判断是误伤源）。方法保留（上游原生代码，
   删掉是更大的上游 delta），CallEnd.background 的文案与处理链也保留；若上游日后
   给它新调用方，跟着上游走。
5. **参考实现未搬、留给后续模块的行为**（不是缺陷，是划界）：
   `utterance_dropped`（想/说期间的非插话段丢弃，防"识别失败"提示反复跳）与
   8 秒 TTS 看门狗（`_voiceWatch`，MIC-103 点名"已加、根因没查"）未随本模块搬运；
   `sensitivity`/`voiceprint*`/`callMicSource` 等字段与 `speech_fakes.dart` 的
   startCall 扩参未搬（MIC-97/99/102 落地时各自加，共享 fakes 届时仍遵守 R7 只加不改）。
   落地方式：哪个模块要哪个行为，从参考实现取那一段，别整文件覆盖。

---

## 2026-12-06：通话通知收口（MIC-116 同步后清理）

**背景**：上游 1.7.0（PR #2766）给语音通话加了麦克风前台服务 `VoiceCallService`，它自己挂着一条前台通知（渠道 `dsh-voice-call`，id 3094，带静音/挂断/计时）。fork 的 `CallNotification`（渠道 `dsh-call`，id 3092，只能点回 App）因此在每一通电话里都与它同时存在——Pixel 4 实测两条都在通知栏，挂断后一起撤。

**决定**：退掉 fork 的那条，通知只留上游。

- `MainActivity` 的 `setCallActive` 只保留画中画 autoEnter（`setPictureInPictureParams(autoEnterEnabled=callActive)`）；`CallNotification.show/cancel` 两处调用删除。
- 删除 `notify/CallNotification.kt` 与 `res/values{, -zh}/call_strings.xml`（4 个字符串随类一起走，无其他引用）。
- 不保留「服务没起来时回落 fork 通知」的兜底：上游 `backgrounded()` 在后台保持关闭/服务启动失败时直接结束通话，不存在「看不见的麦克风」，不需要第二条通知兜。
- 不做的事：不改上游 `VoiceCallService.onTaskRemoved`（划掉任务即挂断，防隐形麦克风）；不复刻「关小窗后通话仍在」的旧兜底语义。

**验证**（Pixel 4 / Android 13 / 1.7.0 build 12061950）：

- 通话中通知栏只剩 `dsh-voice-call` 一条，标题为会话名、带计时与静音/挂断两个按钮；
- 通知里的静音/挂断打到同一个 `VoiceCallController`：静音后通话页与卡片同步显示已静音，挂断后页面正常收尾；
- 按 home 仍自动缩成画中画（`setCallActive` 保留的就是这件事），PiP 中通话继续；
- 挂断后通知与前台服务一起撤、音频模式回 `MODE_NORMAL`，无 fatal/ANR。
