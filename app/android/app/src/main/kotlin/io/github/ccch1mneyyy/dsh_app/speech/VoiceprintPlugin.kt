package io.github.ccch1mneyyy.dsh_app.speech

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.nativemedia.MicArbiter
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 声纹录入域的通道（R3：fork 的 voiceprint* 方法从 `dsh/speech` 拆出自成一条
 * `dsh/voiceprint`，上游通道只留原有方法）。注册点是 [io.github.ccch1mneyyy.dsh_app.DshFlutterEngine]
 * 的 `plugins.add` 一行（fork(voiceprint) 挂点）。
 *
 * 本 handler 先落**录入域**的方法（录音、电平、可用性探测）；门控域
 * （voiceprintConfigure / Enabled / Accept / Embed / IsKnown / Describe / Gain）由
 * 声纹门控任务（MIC-97）并入**同一条通道**——一条 MethodChannel 只有一个
 * handler，后落地者在同一个 when 里加自己的 case（任务协调 2026-11-29：
 * 先落地者建通道、后者复用）。
 *
 * 录入不设"通话中拒录"的原生守卫：fix 线看的是 SpeechPlugin 的私有 `capture`，
 * 这里读不到也不该引 `dsh/speech` 的内部；同一守卫落在 Dart 录入页
 * （读 callSurfaceProvider），行为一致。
 */
class VoiceprintPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var methods: MethodChannel
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())

    /** 录入声纹时占着的麦克风（0 = 没占）。 */
    private var mic = 0

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        // 录入页销毁前会先调 stop；引擎整个拆掉时这里兜底收掉录音。
        if (VoiceprintRecorder.active) {
            val samples = runCatching { VoiceprintRecorder.stop() }.getOrDefault(FloatArray(0))
            Log.i(TAG, "detached with an active recording: ${samples.size} samples dropped")
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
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
                // 声纹能不能跑，先看 CAM++ 模型有没有随包带上来（四件套由门控域
                // 负责，本域只引用不携带）。模型在，Dart 侧的 sherpa 提取器就能
                // 加载；模型不在，录入链路照常录音/回放，只是算不出向量。
                // 门控域落地后可换成"原生 embedder 真的就绪"。
                val done = result
                Thread({
                    val ok = runCatching { context.assets.open("speech/$MODEL").close() }.isSuccess
                    main.post { done.success(ok) }
                }, "dsh-voiceprint-probe").apply { isDaemon = true }.start()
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

        /** CAM++ 模型在 assets 里的名字（资产四件套由门控域落地，本域只引用）。 */
        private const val MODEL = "3dspeaker_campplus_sv_zh-cn_16k-common.onnx"
    }
}
