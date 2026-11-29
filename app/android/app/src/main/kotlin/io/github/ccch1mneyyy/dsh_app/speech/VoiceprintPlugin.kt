package io.github.ccch1mneyyy.dsh_app.speech

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.nativemedia.KaldiFbank
import io.github.ccch1mneyyy.dsh_app.nativemedia.SpeakerGate
import io.github.ccch1mneyyy.dsh_app.nativemedia.Thresholds
import java.io.File

/**
 * 声纹门控自己的 MethodChannel：`dsh/voiceprint`（规范 R3——fork 的声纹方法
 * 不进上游的 `dsh/speech`，那里只留上游原方法）。
 *
 * 方法（与 fix 线同名，仅换通道）：
 *  - `voiceprintConfigure` {enabled, wake, allowOthers, level, bias, silence?, profiles[]}：
 *    下发白名单与门槛，人数变了门槛跟着重算（删人要回落）；
 *  - `voiceprintAccept` {accept?}：判定门槛的绝对覆盖值，null=回到按档位算；
 *  - `voiceprintEnabled` {enabled}：只翻开关，不动白名单；
 *  - `voiceprintAvailable`：等模型就绪再答（后台加载 28MB，主线程不等）；
 *  - `voiceprintDescribe`：此刻原生真正在用的门槛/静默参数/模型状态（诊断用）；
 *  - `voiceprintEmbed` {samples}：一段音频 → 归一化向量（录入流程的兜底路径）；
 *  - `voiceprintIsKnown` {samples}：这一段是不是录过的人（唤醒闸用）。
 *
 * 录入侧（record/level/probe/gainMeasure，依赖 VoiceprintRecorder）随录入
 * 任务并入这条通道，方法名不变。
 *
 * 判定结论不走 `dsh/speech` 的事件流，而是本通道的 `event` 回调（type
 * `speechJudge`）。上游 `dsh/speech` 因此一条声纹代码都不带。
 */
class VoiceprintPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var methods: MethodChannel
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())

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
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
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
            "voiceprintAvailable" -> {
                // 模型 28MB，加载要几百毫秒到几秒；问到的时候往往还没好。
                // 等它就绪再回答，但不在主线程等。
                val done = result
                Thread({
                    val ok = Voiceprint.availableBlocking(context.assets)
                    main.post { done.success(ok) }
                }, "dsh-voiceprint-probe").apply { isDaemon = true }.start()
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

    companion object {
        private const val CHANNEL = "dsh/voiceprint"
    }
}
