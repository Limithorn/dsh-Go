package io.github.ccch1mneyyy.dsh_app.speech

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.nativemedia.KaldiFbank
import io.github.ccch1mneyyy.dsh_app.nativemedia.MicArbiter
import io.github.ccch1mneyyy.dsh_app.nativemedia.SpeakerGate
import io.github.ccch1mneyyy.dsh_app.nativemedia.Thresholds
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 声纹域的 MethodChannel：`dsh/voiceprint`（R3：fork 的 voiceprint* 方法从
 * `dsh/speech` 拆出自成一条，上游通道只留原有方法）。注册点是
 * [io.github.ccch1mneyyy.dsh_app.DshFlutterEngine] 的 `plugins.add` 一行
 * （fork(voiceprint) 挂点）。
 *
 * 两个域共用这一个 handler（一条 MethodChannel 只有一个 handler；任务协调
 * 2026-11-29：先落地者建通道、后者并入同一个 when）：
 *
 *  - **录入域（MIC-98）**：`voiceprintRecordStart` / `voiceprintRecordStop`
 *    （录音、回放片段、质量指标）、`voiceprintLevel`（实时电平）。
 *  - **门控域（MIC-97）**：`voiceprintConfigure`（白名单与门槛下发，人数变
 *    了门槛跟着重算）、`voiceprintAccept`（门槛绝对覆盖值）、
 *    `voiceprintEnabled`（只翻开关）、`voiceprintDescribe`（诊断对照）、
 *    `voiceprintEmbed`（向量兜底路径）、`voiceprintIsKnown`（唤醒闸）。
 *  - `voiceprintAvailable`：门控域落地后按其交接约定升级为「原生 embedder
 *    真的就绪」（等 warmUp 完成，最多几秒，不在主线程等）——比录入域
 *    先前的「资产在不在」更严格，录入页据此提示不会变假。
 *
 * 判定事件 `speechJudge` 走本通道的 `event` 回调；`dsh/speech` 的事件流不带
 * 声纹字段。门控的原生判定链与门槛曲线见 `nativemedia/SpeakerGate.kt`、
 * `Thresholds.kt`；决策点见 `docs/design/voiceprint-gate-handoff.md`。
 *
 * 录入不设"通话中拒录"的原生守卫：fix 线看的是 SpeechPlugin 的私有
 * `capture`，这里读不到也不该引 `dsh/speech` 的内部；同一守卫落在 Dart
 * 录入页（读 callSurfaceProvider），行为一致。
 */
class VoiceprintPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var methods: MethodChannel
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())

    /** 录入声纹时占着的麦克风（0 = 没占）。 */
    private var mic = 0

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        // 判定音频的落盘目录（排查用）。release 不写：SpeakerGate.DUMP 默认关。
        Voiceprint.dumpDir = File(context.getExternalFilesDir(null), "voiceprint-dumps").path
        // 判定事件由这条通道回 Dart（SpeechPlugin 不掺声纹事件）。
        Voiceprint.onVerdict = { v ->
            main.post {
                runCatching {
                    methods.invokeMethod(
                        "event",
                        mapOf(
                            "type" to "speechJudge",
                            "over" to v.overPlayback,
                            "verdict" to when (v.kind) {
                                SpeakerGate.Kind.YOU -> "you"
                                SpeakerGate.Kind.OTHER -> "other"
                                SpeakerGate.Kind.UNKNOWN -> "unknown"
                            },
                            "score" to v.score,
                            "matched" to v.matched,
                        ),
                    )
                }
            }
        }
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        Voiceprint.onVerdict = null
        // 录入页销毁前会先调 stop；引擎整个拆掉时这里兜底收掉录音。
        if (VoiceprintRecorder.active) {
            val samples = runCatching { VoiceprintRecorder.stop() }.getOrDefault(FloatArray(0))
            Log.i(TAG, "detached with an active recording: ${samples.size} samples dropped")
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // ── 录入域（MIC-98）───────────────────────────────────────────
            "voiceprintRecordStart" -> {
                mic = MicArbiter.beginDictation()
                // 录哪个音源：call（默认，带 AEC，和通话同分布）/ wake / raw / unprocessed。
                // 同一句话在两种场景下电平差十几 dB，模板要分开录才认得准。
                val which = VoiceprintRecorder.Source.of(call.argument<String>("source"))
                result.success(VoiceprintRecorder.start(which))
            }
            "voiceprintRecordStop" -> {
                val samples = VoiceprintRecorder.stop()
                val token = mic
                mic = 0
                if (token != 0) MicArbiter.endDictation(token)
                // 存一份原始音频。
                //
                // 用户提的：录进去的声纹能不能回放。之前只留了 192 维向量，
                // 想听"当时到底录到了什么"没有办法——而这恰恰是排查
                // "为什么认不出来"最需要的东西（比如录进去一半是空白）。
                val clip = runCatching {
                    val stamp = System.currentTimeMillis()
                    val f = File(
                        File(context.getExternalFilesDir(null), "voiceprint-clips").apply { mkdirs() },
                        "vp-$stamp.wav",
                    )
                    writeWav(f, samples)
                    f.absolutePath
                }.getOrNull()
                result.success(
                    mapOf(
                        "samples" to samples,
                        "clip" to clip,
                        "ms" to (samples.size * 1000L / VoiceprintRecorder.RATE),
                        "loudness" to VoiceprintRecorder.loudness(samples),
                        "noisiness" to VoiceprintRecorder.noisiness(samples),
                        // 底噪与"说话时比环境高多少"，界面靠这个判断够不够。
                        "floor" to VoiceprintRecorder.floor,
                        "snr" to (VoiceprintRecorder.loudness(samples) - VoiceprintRecorder.floor),
                    ),
                )
            }
            "voiceprintLevel" -> result.success(
                mapOf(
                    "db" to VoiceprintRecorder.level,
                    "floor" to VoiceprintRecorder.floor,
                ),
            )
            "voiceprintAvailable" -> {
                // 模型 28MB，加载要几百毫秒到几秒；问到的时候往往还没好。
                // 等它就绪再回答，但不在主线程等。按录入域交接的约定
                // （voiceprint-enroll-handoff），门控域落地后这里从
                // 「资产在不在」升级为「原生 embedder 真的就绪」。
                val done = result
                Thread({
                    val ok = Voiceprint.availableBlocking(context.assets)
                    main.post { done.success(ok) }
                }, "dsh-voiceprint-probe").apply { isDaemon = true }.start()
            }
            // ── 门控域（MIC-97）───────────────────────────────────────────
            "voiceprintConfigure" -> {
                Voiceprint.warmUp(context.assets)
                val raw = call.argument<List<Map<String, Any?>>>("profiles").orEmpty()
                val list = raw.mapNotNull { entry ->
                    val id = entry["id"] as? String ?: return@mapNotNull null
                    // MethodChannel 过来的是 FloatArray；个别 ROM 会包成 DoubleArray，一并认。
                    val vec = when (val v = entry["vector"]) {
                        is FloatArray -> v
                        is DoubleArray -> FloatArray(v.size) { v[it].toFloat() }
                        is List<*> -> v.mapNotNull { (it as? Number)?.toFloat() }.toFloatArray()
                        else -> null
                    } ?: return@mapNotNull null
                    // 只用来数有几个人、以及界面上显示，比对时不参与。
                    SpeakerGate.Profile(id, vec, entry["source"] as? String ?: "call")
                }
                Log.i("Voiceprint", "configure: raw=${raw.size} kept=${list.size} enabled=${call.argument<Boolean>("enabled")}")
                Voiceprint.setConfig(
                    enabled = call.argument<Boolean>("enabled") == true,
                    // 唤醒是否也认声音。默认关：唤醒是常开的被动监听，
                    // 判定次数多、误判代价也大。
                    wake = call.argument<Boolean>("wake") == true,
                    allowOthers = call.argument<Boolean>("allowOthers") ?: true,
                    level = when (call.argument<String>("level")) {
                        "loose" -> Thresholds.Level.LOOSE
                        "strict" -> Thresholds.Level.STRICT
                        "veryStrict" -> Thresholds.Level.VERY_STRICT
                        else -> Thresholds.Level.NORMAL
                    },
                    list = list,
                    // 这台机器上的微调，由设置页给（可以是手动拖的，也可以是
                    // 「测一下」算出来的建议值）。
                    bias = (call.argument<Double>("bias") ?: 0.0).toFloat().coerceIn(-0.2f, 0.2f),
                    // 静默检测随机器调。不传就沿用当前值（null 表示"别动"）。
                    silence = call.argument<Map<String, Any?>>("silence")?.let { m ->
                        val d = KaldiFbank.Silence()
                        KaldiFbank.Silence(
                            percentile = (m["percentile"] as? Number)?.toDouble()?.coerceIn(0.02, 0.80) ?: d.percentile,
                            multiple = (m["multiple"] as? Number)?.toDouble()?.coerceIn(1.5, 30.0) ?: d.multiple,
                            absoluteFloor = (m["absoluteFloor"] as? Number)?.toDouble()?.coerceIn(0.0, 1e-2) ?: d.absoluteFloor,
                            voicedFraction = (m["voicedFraction"] as? Number)?.toDouble()?.coerceIn(0.05, 0.60) ?: d.voicedFraction,
                        )
                    },
                )
                // 门槛随人数重算并推给正在跑的闸（SpeechPlugin 接的回调）：
                // 人来人往之后不能沿用旧值（5 人删到 1 人要回落）。
                Voiceprint.pushCutoffs()
                result.success(Voiceprint.describe())
            }
            "voiceprintAccept" -> {
                // 门槛滑条：拖到哪算哪，直接给绝对值。
                //
                // 传 null 表示「回到档位」——清掉覆盖值，让 level + bias 重新
                // 决定门槛。设置页切回四档胶囊时这么调。
                val v = call.argument<Double>("accept")
                Voiceprint.acceptOverride = if (v == null) Float.NaN else v.toFloat()
                // 立刻重算并推给正在跑的闸，不用等下一通电话。
                Voiceprint.pushCutoffs()
                result.success(Voiceprint.acceptOverride.takeIf { !it.isNaN() }?.toDouble())
            }
            "voiceprintEnabled" -> {
                Voiceprint.enabled = call.argument<Boolean>("enabled") == true
                Voiceprint.pushCutoffs()
                result.success(null)
            }
            "voiceprintDescribe" -> {
                // 诊断页用：把原生此刻真正在用的门槛、静默参数、模型状态都报上去。
                // 和设置页那份比对，就知道"改了的设置有没有送到原生"。
                Voiceprint.warmUp(context.assets)
                result.success(Voiceprint.describe())
            }
            "voiceprintEmbed" -> {
                val samples = call.argument<FloatArray>("samples")
                if (samples == null) {
                    result.success(null)
                    return
                }
                Voiceprint.warmUp(context.assets)
                // 录音页会连续调；放到后台线程算，别卡住 UI。
                Thread({
                    val v = Voiceprint.embedSamples(samples)
                    main.post { result.success(v) }
                }, "dsh-voiceprint-embed").apply { isDaemon = true }.start()
            }
            "voiceprintIsKnown" -> {
                // 唤醒用：这一段是不是录过的人。音频太短或功能没开都返回 true，
                // 宁可答应也不让开关变成"叫不应"。
                val samples = call.argument<FloatArray>("samples")
                if (samples == null || samples.isEmpty()) {
                    result.success(true)
                } else {
                    val done = result
                    Thread({
                        val ok = runCatching { Voiceprint.isKnownVoice(samples) }.getOrDefault(true)
                        main.post { done.success(ok) }
                    }, "dsh-voiceprint-known").apply { isDaemon = true }.start()
                }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * 44 字节 RIFF 头 + PCM16 数据，16k mono。
     *
     * fix 线用的是 SpeakerScreenTest.writeWav（实景测试域的文件，随诊断/构建任务
     * 迁移）；这里自带一份，免得把 300 行的实景测试整个拖进来。两边若都要写
     * wav，后续可统一进 nativemedia 的小工具。
     */
    private fun writeWav(f: File, samples: FloatArray) {
        val dataBytes = samples.size * 2
        val bytes = ByteBuffer.allocate(44 + dataBytes).order(ByteOrder.LITTLE_ENDIAN)
        bytes.put("RIFF".toByteArray())
        bytes.putInt(36 + dataBytes)
        bytes.put("WAVE".toByteArray())
        bytes.put("fmt ".toByteArray())
        bytes.putInt(16)
        bytes.putShort(1) // PCM
        bytes.putShort(1) // mono
        bytes.putInt(VoiceprintRecorder.RATE)
        bytes.putInt(VoiceprintRecorder.RATE * 2) // byte rate
        bytes.putShort(2) // block align
        bytes.putShort(16) // bits per sample
        bytes.put("data".toByteArray())
        bytes.putInt(dataBytes)
        for (v in samples) {
            bytes.putShort((v.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        }
        f.writeBytes(bytes.array())
    }

    companion object {
        private const val TAG = "VoiceprintPlugin"
        private const val CHANNEL = "dsh/voiceprint"
    }
}
