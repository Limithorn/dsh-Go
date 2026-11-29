# 唤醒词 handoff — MIC-100

> 2026-11-29。把 `fix/mic-source-unify` 上的唤醒词模块（KWS + 麦克风前台服务）按模块化规范
> 移植到 self-dev 线的交接记录。规范依据 `docs/design/fork-modularity-standard.md`；接触面登记见
> `docs/design/fork-seams.md` §1 行 06。fix 线参考提交：`5d261b722`（唤醒词初版）及其后续
> （唤醒灵敏度 / 自定义词 / 绑定会话）。原始设计文档在 fix 线 `docs/design/wake-call-on-companion.md`
> （唤醒与悬浮通话合写的规划稿；其 §6.1 的三条真机验证已并入本文 D-WAKE-1）。

## 1. 已确认（带证据）

- **整包范例成立**：A 区整包照搬后，`git grep "fork(wake)"` 列出的 B 区挂点共五处（引擎注册行、
  Manifest 权限 + service 独立条目、`app.dart` 的 `navigatorKey` 与组合根注入、设置页 `WakeSection()`
  一行、pubspec 两行），§2 共享热点表零触碰——唤醒词确实是全部分支里模块化程度最好的功能点。
- **模型资产四件套（R9）**：zipformer zh KWS（WenetSpeech 3.3M，int8）encoder 4777666 B /
  decoder 181069 B / joiner 65242 B / tokens 1627 B + 词表 83 B，来源
  `https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01.tar.bz2`
  （Apache-2.0，全文随包）。SHA-256 钉死在 `wake_word.dart` 的 `wakeModelFiles`，**首次开启落盘时
  逐文件校验**（长度 + 摘要，不过 → `model_unavailable`，不静默）。构建出的 debug APK 解包复核：
  5 个资产字节的 SHA-256 与钉死值逐一相同——运行时校验对的是包里真实的东西。
- **编译后 manifest 已核**（aapt2 dump xmltree）：`FOREGROUND_SERVICE_MICROPHONE` 权限在；
  `.wake.WakeWordService` `exported=false`、`foregroundServiceType=0x80`（microphone）。APK 在
  Pixel 4（Android 13）与 Xperia XQ-CQ72（Android 14）双机安装通过。
- **`service_refused` 如实上抛**：`WakeWordService.ensure` 捕获后台拉起被拒 → `wake_state` 报
  `service_refused`，设置行显示「系统不让它在后台开麦克风」，开关弹回关。开机自启不做承诺
  （`START_NOT_STICKY` + 无人开机监听）。
- **唤醒灵敏度是独立参数**（fix 线 7861df20b 的教训）：`WakeSensitivity`（0.15/0.25/0.40，sherpa
  keywordsThreshold）与插话灵敏度 `CallBargeSensitivity` 分属两文件、两个存储键
  （`wake.sensitivity` vs `CallSettings`），换档要 stop→start 重建 spotter（门槛只在构造时读得进去）。
- **离线探针可用**：`cd app && dart run tool/wake_probe.dart` ——「你好肥鱼 / 你好米 / 小艺小艺 /
  米米」四个词全部转出音素行且逐一命中 tokens.txt（227 个 token，零缺失）。
- **验证记录（本机 macOS + Pixel 4 真机，命令与结果）**：
  - `flutter analyze`（app/）：**No issues found**。
  - `flutter test test/speech test/state`：**+1025 全绿**（含新增 `wake_state_test.dart` 5 例、
    照搬的 `wake_sensitivity_test.dart` 3 例）。
  - `flutter test test/arch/import_direction_test.dart`：**全绿**——state→ui 零新增边（fix 线
    wake_state→voice_call_page 那条边在 self-dev 没有复现，见 §2）。
  - `flutter test test/settings/voice_settings_test.dart`：**+19 全绿**（挂上新分区的宿主页）。
  - `python3 app/tool/l10n_merge.py` + `--check`：✓ 79 parts / 9033 keys（改前 9016，+17/语言）。
  - `gradle :app:compileArm64DebugKotlin`：**通过**（wake 包三文件 + 引擎注册行）。
  - `gradle :app:testArm64DebugUnitTest`：**2500 例，7 失败**——与基线同一组
    （L2sMigrationTest ×1、ProotTempFilesTest ×6，本机文件系统环境差异，call-surface-handoff
    已登记），**零新增**。
  - `dart run tool/wake_probe.dart`：见上。
  - **Pixel 4 / Android 13 运行时**：服务/采集/后台/关闭/R9 五条全过，详见 D-WAKE-1。

## 2. 已排除（别再走一遍）

- **wake_state 直接 import ui/voice_call_page.dart**：fix 线这么写了，但那条边进不了
  `import_direction_test` 的 allowlist（「只减不增」），self-dev 改为组合根注入——`app.dart`
  initState 里 `WakeController.openCall = openChatCall`（app.dart 是组合根、免检），state 零 ui
  依赖，行为不变。移植其他域时同款问题照此办理。
- **`WakeSensitivity` 放 `speech_audio.dart`**：fix 线把它挤进上游文件（C 区 +404 热点）。
  self-dev 挪进 fork 自己的 `wake_sensitivity.dart`（R1/R5），`speech_audio.dart` 保持上游原样，
  且与插话灵敏度物理分家。
- **`wakeSensitivitySegments` 放 `call_backdrop.dart` 尾部**：同上，挪进 `wake_section.dart`，
  不给 07 行的共享文件加行。
- **notification 文案「你好米」**：fix 线 strings 与 `WakeWords.fallback`（你好肥鱼）不一致——
  `syncTo` 会把 keywords.txt 重写成用户词（默认即 fallback），说「你好米」永远不会命中。
  已随默认词修正两语言文案。
- **用电脑/手机喇叭放录音诱发唤醒**：fix 线实测过、诱不出来——`VOICE_RECOGNITION` 音源自带
  AEC，把喇叭回放压掉了。命中链路的验证只能真人开口，别再试合成音。
- **shell 拉起 WakeWordService 验证 FGS**：`exported=false` 拒绝 shell uid（`app=null`）——
  这是对的行为；服务只能从 App 内（开关）启动，合成路径验不了运行时。
- **开机自启承诺**：不写、不做。Android 14 对麦克风 FGS 的「App 可见时启动」约束靠开关在
  设置页满足；后台/自启路径一律如实失败停掉。

## 3. 未解决 / 决策点

- **D-WAKE-1（真机清单）**：2026-11-29 在 **Pixel 4 / Android 13** 上完成运行时验证（解锁后 UI 驱动 +
  dumpsys/logcat/run-as 取证）；**Xperia / Android 14** 只完成安装与包内核对（设备仍锁屏）。逐条：
  **已过（Pixel）**：
  1. 开关打开 → 服务前台（`isForeground=true foregroundId=3091`，通知渠道 `dsh-wake`），toggle 变
     「在听你叫它」，无报错。
  2. 采集实跑：`dumpsys media.audio_flinger` 的 InputThread 为 16 kHz 单声道
     `AUDIO_SOURCE_VOICE_RECOGNITION` + 内置麦克风，`Frames read` 持续增长、`Last read 27 ms`；
     `dumpsys audio` 记录 `rec update … src:VOICE_RECOGNITION`。
  3. **后台继续听**：HOME 后服务仍 `isForeground=true`、InputThread 不 Standby、继续读帧。targetSdk 28
     下 FGS 麦克风在 App 不可见时保持；Android 14 的 FGS 类型强制对 targetSdk<34 不生效，manifest 仍
     如实声明 `microphone` 类型。
  4. 开关关闭 → 服务 0、InputThread 消失、通知 3091 撤销（渠道定义按 Android 惯例保留）——R4 成立。
  5. R9 实跑：删掉 `files/wake` 后开启，五个文件按钉死大小重落盘，encoder/decoder/joiner/tokens 的
     SHA-256 与 `wakeModelFiles` 逐一相同；keywords.txt 为自定义词（`syncTo` 写入），与打包词表不同
     属预期。
  **待真人（合成音替代不了）**：
  6. 真人说唤醒词 → 回前台 + 通话页推上来（验 `DshFlutterEngine` 注册行 + `openCall` 注入 + 会话绑定）。
     实测电脑喇叭放「肥鱼」「你好肥鱼」多轮均不触发——与 fix 线结论一致（`VOICE_RECOGNITION` 自带
     AEC / 声学条件）。
  7. 锁屏命中 → 亮屏 + 通话页过 keyguard（`bringToFront` + setCallActive 的 showWhenLocked 链；需先有命中）。
  8. 通话进行中命中 → 不另开一通、不打断（`openChatCall` 的 host.call 分支只做 reexpand）。
  9. 外放长句不自触发（回声自唤；`VOICE_RECOGNITION` 的 AEC 声称兜住，未测）。
  10. 连续挂 8 小时耗电曲线（§6.1 第 2 条，soak 由人跑）。
  **Xperia（Android 14）**：安装随运行环境的构建（包内 `assets/runtime/manifest.json`、kernel 含
  `WakeSection`，均已核对）；UI 验证待解锁后按同上清单走。
- **D-WAKE-2（唤醒声纹闸，暂缓）**：fix 线 `_isKnownVoice`（命中取最近 1.5 s 缓冲送 CAM++ 判
  是否录过的人，`voiceprintWake` 开关 + WAKE 闸更严阈值）。依赖声纹模块（MIC-97/98 的
  `dsh/voiceprint` 通道、`voiceprint_store`）与参数面（MIC-102 的 `CallSettings` 字段），三者
  未落地前接不上；当前语义 = 声纹闸恒关（谁叫都应）。回接时参照 fix 线 `wake_state.dart` 的
  `_isKnownVoice`/`_recent`/`_recentLimit`，并在 03 行登记 WAKE 闸阈值标定结果。
- **D-WAKE-3（绑定会话被删后的兜底）**：`WakeBinding.read()` 指到的会话若已删除，唤醒会照旧
  把话送进死会话 id（fix 线同形）。设置页只列现存会话所以新绑定不会错；存量坏绑定可在回接
  D-WAKE-2 时顺手校验（绑定 id 不在 `sessionsProvider` → 当作未绑定现开一间）。
- **D-WAKE-4（通话与唤醒的双 AudioRecord）**：通话开始时没人叫停唤醒采集（fix 线也没有）——
  `VOICE_COMMUNICATION` + `VOICE_RECOGNITION` 两路并存，多数机型第二路会静默失败
  （`WakeCapture` 线程退出、`isRunning` 仍 true 的已知假象）。真机清单第 5 条（外放不自触发）
  顺手观察：通话中唤醒是否照常收音；若需要，通话开始时 stop 采集、挂断后重启，一行挂在
  `callStart/callEnd`（登记进 06 行 B 列再动）。

## 4. 移植面（2026-11-29，本机 macOS）

- **A 区**：`wake/` 三件（照搬）+ `wake_word.dart`（照搬 + 补 SHA-256 校验）/`wake_words.dart`/
  `wake_pinyin.dart`/`wake_binding.dart`/`wake_sensitivity.dart`（枚举挪入）/`wake_state.dart`
  （去 ui 边、声纹闸暂缓）/`wake_section.dart`（新，设置分区）/`wake_probe.dart`（print→stdout）/
  `wake_strings.xml` ×2（默认词修正）/资产 5 + LICENSE 1/测试 2。
- **B 区**（全部 `fork(wake)` 打标，登记 §1 行 06）：引擎注册行（`.also{}` 新位）、Manifest 权限 +
  service、`app.dart` navigatorKey + 组合根注入、`voice_settings_page.dart` 一行、pubspec 两行、
  l10n parts +17 键×2 语言。
- **真机**：见 D-WAKE-1——Pixel 4 / Android 13 运行时验证已过（服务/采集/后台/关闭/R9 五条），
  命中链四条与 8 小时耗电待真人；Xperia / Android 14 安装 + 包内核对已过。
- **构建注意（2026-11-29 实测）**：直接 `flutter build apk --debug` 的包**不带** `assets/runtime`，
  启动即进「运行环境包不完整」向导（manifest 缺失）。正确做法：`runtime/out/<abi>/` 就位后走
  `tooling/build-apk.sh --debug`（gradle sourceSets 无条件收 `runtime/out`，debug 只是跳过 release
  预检）；本次复用 MIC-98 工作区已建的 `runtime/out`（149 MB，`check_runtime_bundle.py arm64` 通过），
  产物 348 MB，`versionCode` 按构建分钟递增（11291941）才能盖过并行线的安装。
