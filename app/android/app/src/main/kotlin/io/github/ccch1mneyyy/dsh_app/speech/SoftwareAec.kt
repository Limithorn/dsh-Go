package io.github.ccch1mneyyy.dsh_app.speech

import kotlin.math.log10
import kotlin.math.min
import kotlin.math.sqrt

/**
 * 归一化 LMS 回声消除器。
 *
 * 输入是 16 kHz 单声道采集帧和**已经对齐**的播放参考帧，输出写回同一帧。
 * 选 NLMS 而不是 WebRTC AEC3 的理由很实际：项目里没有 native C++ 构建链，
 * 而这个场景只有一条自家 TTS 播放流、采样率已知、没有网络抖动；一条
 * 64 ms 的自适应 FIR 足够把扬声器→麦克风的线性通路消掉，代价是几百行
 * Kotlin，而不是塞进一整套 AEC3 + 构建系统。
 *
 * 已知边界：房间混响的尾部、麦克风削波、以及双工时近端说话，单靠线性
 * NLMS 消不干净。这里用"双工降步长"避免把近端人声当成回声学进去；
 * 残余抑制留给已有的 SpeechGate/Voiceprint 层判断，不在这里乱加门。
 */
private class NlmsFilter(
    val taps: Int = 1024, // 64 ms @ 16 kHz
    private val mu: Float = 0.35f,
) {
    private val w = FloatArray(taps)
    private val x = FloatArray(taps)
    private var xPos = 0
    private var windowPower = 0.0

    /** 最近一次双工判据：采集与参考的归一化相关。越低越可能是近端在说话。 */
    @Volatile var lastCorrelation = 0f
        private set

    /** 回声削减量（dB），前后 RMS 的平滑比。 */
    @Volatile var gainDb = 0f
        private set

    @Volatile var frames = 0L
        private set

    /** 最近一次采集/参考的电平（dBFS），诊断用：判断"参考到底有没有声音"。 */
    @Volatile var micDb = -100.0
        private set
    @Volatile var refDb = -100.0
        private set

    private var before = 0.0
    private var after = 0.0

    fun reset() {
        w.fill(0f)
        x.fill(0f)
        xPos = 0
        windowPower = 0.0
        lastCorrelation = 0f
        gainDb = 0f
        frames = 0
        before = 0.0
        after = 0.0
    }

    fun run(mic: ShortArray, ref: ShortArray) {
        val n = min(mic.size, ref.size)
        if (n <= 0) return

        var micPower = 0.0
        var refPower = 0.0
        var cross = 0.0
        for (i in 0 until n) {
            val d = mic[i] / 32768.0
            val r = ref[i] / 32768.0
            micPower += d * d
            refPower += r * r
            cross += d * r
        }
        lastCorrelation = if (micPower > MIN_POWER && refPower > MIN_POWER) {
            (cross / sqrt(micPower * refPower)).toFloat().coerceIn(-1f, 1f)
        } else {
            0f
        }
        if (!micPower.isFinite() || !refPower.isFinite() || refPower <= MIN_POWER) return
        micDb = 10.0 * log10((micPower / n) + 1e-12)
        refDb = 10.0 * log10((refPower / n) + 1e-12)
        // 系统 AEC 已经消掉的内容在参考里没有相干性；这时再减只会把采集弄得更响
        // （上一轮 gainDb 出现 −20 dB 就是这个）。没有相干回声就直通。
        if (lastCorrelation < MIN_ECHO_CORR) return

        val step = (if (lastCorrelation >= DOUBLE_TALK_CORR) mu else mu * QUIET_STEP).toDouble()
        val out = ShortArray(n)
        var outPower = 0.0
        for (i in 0 until n) {
            // 逐采样推进参考：mic[i] 必须和 ref[i] 及其过去对齐，不能先
            // 把整帧写进延迟线再用帧末状态去减整帧（那样每帧只剩一个值）。
            val r = (ref[i] / 32768.0).toFloat()
            val old = x[xPos]
            windowPower += r.toDouble() * r - old.toDouble() * old
            if (!windowPower.isFinite() || windowPower < 0.0) windowPower = 0.0
            x[xPos] = r
            xPos++
            if (xPos == taps) xPos = 0
            val idx = if (xPos == 0) taps - 1 else xPos - 1

            var y = 0f
            var k = 0
            var p = idx
            while (k < taps) {
                y += w[k] * x[p]
                p--
                if (p < 0) p = taps - 1
                k++
            }
            val d = (mic[i] / 32768.0).toFloat()
            var e = d - y
            if (!e.isFinite()) {
                // 数值坏了就别把这一帧（以及后面的麦克风）毁掉：整帧直通，
                // 滤波器清空重来。第一版就是在这里把 e 写成 NaN，采集帧被清零，
                // 结果"不再自打断"其实是因为麦克风死了，人也插不进话。
                reset()
                return
            }
            // 前后都有界：e 超过满量程 4 倍只可能是发散，不是人声。
            e = e.coerceIn(-4f, 4f)
            outPower += e.toDouble() * e

            // 分母必须是用当前窗口算的：窗口从 0 开始时固定用上一帧的
            // power 会让第一步的步长上千倍，几百毫秒内就发散。
            val norm = (step / (windowPower + EPS)).toFloat()
            val delta = (norm * e).coerceIn(-8f, 8f)
            p = idx
            k = 0
            while (k < taps) {
                val next = w[k] + delta * x[p]
                w[k] = if (next.isFinite()) next.coerceIn(-8f, 8f) else 0f
                p--
                if (p < 0) p = taps - 1
                k++
            }
            out[i] = (e * 32767f).toInt().coerceIn(-32768, 32767).toShort()
        }

        out.copyInto(mic, 0, 0, n)
        val b = micPower / n
        val a = outPower / n
        before += SMOOTH * (b - before)
        after += SMOOTH * (a - after)
        val gain = 10.0 * log10((before + 1e-9) / (after + 1e-9))
        gainDb = if (gain.isFinite()) gain.coerceIn(-24.0, 24.0).toFloat() else 0f
        frames++
    }

    private companion object {
        const val DOUBLE_TALK_CORR = 0.35f
        const val QUIET_STEP = 0.15f
        const val EPS = 1e-6
        const val SMOOTH = 0.08
        const val MIN_POWER = 1e-8
        const val MIN_ECHO_CORR = 0.2f
    }
}

/**
 * 通话链路上的软件 AEC 单例。
 *
 * 播放端（[PcmStream.write]、[io.github.ccch1mneyyy.dsh_app.nativemedia.CallClipPlayer]）喂参考，
 * 采集端（[CallCapture]）取结果。系统 AEC/NS 仍照常挂在录音上：软件这层消的是系统没消掉的
 * 残余（Xperia 实测系统 AEC/NS 在链上，AI 的外放仍会漏进麦克风）。
 * [callActive] 同时告诉伴生语音插件：通话中的文件播放要走解码成 PCM 的那条路，参考才拿得到。
 */
internal object SoftwareAec {
    @Volatile var enabled: Boolean = true
        private set

    @Volatile var active: Boolean = false
        private set

    /** 通话进行中：通话里的文件播放必须走 CallClipPlayer 才能喂参考。 */
    @Volatile var callActive: Boolean = false
        private set

    private val reference = AecReference()
    private val filter = NlmsFilter()

    fun setEnabled(on: Boolean) {
        if (enabled == on) return
        enabled = on
        if (!on) end()
    }

    /** 一通通话开始：清掉上一通的参考和滤波器状态。 */
    fun begin() {
        reference.reset()
        filter.reset()
        active = true
        callActive = true
    }

    fun end() {
        active = false
        callActive = false
        reference.reset()
        filter.reset()
    }

    /** 播放侧原始 PCM（任意采样率）。不在通话中时也存着，begin() 会清掉。 */
    fun feedPlayback(rate: Int, pcm: ByteArray) {
        if (!enabled) return
        reference.feed(rate, pcm)
    }

    /** 采集侧 16 kHz 帧；有可信参考时原地消回声，否则什么都不做。 */
    fun processCapture(frame: ShortArray) {
        if (!enabled || !active) return
        val ref = reference.next(frame.size, frame) ?: return
        filter.run(frame, ref)
    }

    fun report(): Map<String, Any?> = mapOf(
        "enabled" to enabled,
        "active" to active,
        "callActive" to callActive,
        "mode" to "nlms",
        "taps" to filter.taps,
        "delayMs" to reference.delaySamples / 16.0,
        "correlation" to reference.lastCorrelation.toDouble(),
        "filterCorrelation" to filter.lastCorrelation.toDouble(),
        "gainDb" to filter.gainDb.toDouble(),
        "micDb" to filter.micDb,
        "refDb" to filter.refDb,
        "frames" to filter.frames,
        "alignedFrames" to reference.alignedFrames,
    )
}
