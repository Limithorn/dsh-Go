package io.github.ccch1mneyyy.dsh_app.nativemedia

import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SpeakerGate 的离线钉子（规范 R4/R6：合成信号，不依赖真机、ONNX 或噪声环境）。
 *
 *  1. **直通不变量**：不在播放、功能关、没有模板时逐帧直通——且连音频都不看
 *     （embedder 零调用）。关掉声纹后通话行为与上游一致就靠它。
 *  2. **不排队**：判定落后于音频就丢段——读麦克风的线程绝不能被推理拖住。
 *  3. **结论要对得上最近这段音频**：没结论、结论过期，都按 UNKNOWN 处理；
 *     播放期 UNKNOWN 拦、不播放不存在这条路径（直通）。
 *  4. 播放期的回声底：OTHER 分数低于 reject 的一半按回声拦（自打断真凶）；
 *     YOU 要连续两个窗口才认（回声分数飘高的单帧过不去）。
 */
class SpeakerGateTest {

    /** 手写 inner gate：记下每一帧、按脚本吐边沿。 */
    private class Inner : TurnGate {
        val levels = ArrayList<Double>()
        var onFrame: (Int) -> SpeechGate.Edge = { SpeechGate.Edge.NONE }
        override fun consume(frame: ShortArray, levelDb: Double, nowMs: Long): SpeechGate.Edge {
            levels.add(levelDb)
            return onFrame(levels.size - 1)
        }
        override var pause = TurnPause.NORMAL
        override var bargeOffset = 0f
        var playing = -1
        override fun setPlaying(on: Boolean, nowMs: Long) { playing = if (on) 1 else 0 }
        var resets = 0
        override fun reset() { resets++ }
        var closed = false
        override fun close() { closed = true }
    }

    /** 想要什么分数就给什么分数：与模板 [1,0,0…] 的余弦 = [score]。 */
    private class FakeEmbedder : SpeakerGate.Embedder {
        var score = 1f
        var calls = 0
        override fun embed(samples: FloatArray): FloatArray? {
            calls++
            val v = FloatArray(192)
            v[0] = score
            v[1] = kotlin.math.sqrt((1.0 - score.toDouble() * score).coerceAtLeast(0.0)).toFloat()
            return v
        }
    }

    /** 内联执行：判定在攒满窗口的那一帧同步发生。 */
    private class Inline : AbstractExecutorService() {
        var runs = 0
        override fun execute(command: Runnable) { runs++; command.run() }
        override fun shutdown() {}
        override fun shutdownNow() = mutableListOf<Runnable>()
        override fun isShutdown() = false
        override fun isTerminated() = false
        override fun awaitTermination(timeout: Long, unit: TimeUnit) = true
    }

    /** 只攒不跑：模拟推理比音频慢，用来钉「落后就丢段」。 */
    private class Stalled : AbstractExecutorService() {
        val tasks = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { tasks.addLast(command) }
        fun drain() { while (tasks.isNotEmpty()) tasks.removeFirst().run() }
        override fun shutdown() {}
        override fun shutdownNow() = mutableListOf<Runnable>()
        override fun isShutdown() = false
        override fun isTerminated() = false
        override fun awaitTermination(timeout: Long, unit: TimeUnit) = true
    }

    private val template = SpeakerGate.Profile("p", FloatArray(192).also { it[0] = 1f })

    /** 有人声的帧：恒定幅度，每一帧都过 voicedFraction。 */
    private val voiced = ShortArray(SpeakerGate.FRAME_SAMPLES) { 8000 }

    private val cutoffs = SpeakerGate.Cutoffs(
        accept = 0.5f,
        reject = 0.45f,
        allowOthers = true,
        enabled = true,
    )

    private fun gate(
        inner: Inner,
        embedder: FakeEmbedder,
        profiles: List<SpeakerGate.Profile> = listOf(template),
        worker: java.util.concurrent.ExecutorService = Inline(),
        onVerdict: (SpeakerGate.Verdict) -> Unit = {},
    ) = SpeakerGate(
        inner = inner,
        embedder = embedder,
        profiles = SpeakerGate.ProfileSource { profiles },
        worker = worker,
        onVerdict = onVerdict,
    )

    // ── 不变量 1：直通，逐帧一致，不看音频 ────────────────────────────────

    @Test fun passthroughWhenDisabledOrEmptyOrNotPlaying() {
        for (case in listOf("disabled", "no profiles", "not playing")) {
            val inner = Inner()
            val embedder = FakeEmbedder()
            val profiles = if (case == "no profiles") emptyList() else listOf(template)
            val g = gate(inner, embedder, profiles)
            g.configure(if (case == "disabled") SpeakerGate.Cutoffs(enabled = false) else cutoffs)
            if (case != "not playing") g.setPlaying(true, 0)
            // inner 在第 3 帧吐 START、第 8 帧吐 END：外层必须原样转发每一帧。
            val scripted = mutableListOf<SpeechGate.Edge>()
            inner.onFrame = { i ->
                when (i) {
                    3 -> SpeechGate.Edge.START
                    8 -> SpeechGate.Edge.END
                    else -> SpeechGate.Edge.NONE
                }.also { scripted.add(it) }
            }
            val out = (0 until 12).map { g.consume(voiced, -30.0, it * 20L) }
            assertEquals("case=$case: 每一帧都要原样直通", scripted, out)
            assertEquals("case=$case: 直通时不许碰模型", 0, embedder.calls)
            g.close()
        }
    }

    // ── 不变量 3：结论要对得上最近这段音频 ────────────────────────────────

    @Test fun noVerdictYetMeansUnknownAndBlockedWhilePlaying() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.9f }
        val g = gate(inner, embedder)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 只喂了 30 帧（预热 20 + 窗口没满）：开口那一刻还没有结论。
        repeat(30) { g.consume(voiced, -30.0, it * 20L) }
        inner.onFrame = { if (it == 30) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals(SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 30 * 20L))
        g.close()
    }

    @Test fun staleVerdictIsIgnored() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.9f }
        val worker = Stalled()
        val g = gate(inner, embedder, worker = worker)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 攒满第一扇窗（预热 20 + 窗口 75 帧），判定先不跑。
        repeat(SpeakerGate.WARMUP_SAMPLES / SpeakerGate.FRAME_SAMPLES + 75) {
            g.consume(voiced, -30.0, it * 20L)
        }
        assertEquals(1, worker.tasks.size)
        // 再过 51 帧（> STALE_FRAMES）才让判定落地：结论针对的是老音频，作废。
        repeat(51) { g.consume(voiced, -30.0, (120 + it) * 20L) }
        worker.drain()
        inner.onFrame = { if (it == 171) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        // 0.9 的本人分也救不回过期结论：按 UNKNOWN，播放期拦。
        assertEquals(SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 171 * 20L))
        g.close()
    }

    @Test fun verdictFromLastPlaybackIsDiscarded() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.9f }
        val verdicts = ArrayList<SpeakerGate.Verdict>()
        val g = gate(inner, embedder, onVerdict = { verdicts.add(it) })
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 攒满两扇窗，拿到确认过的 YOU。
        repeat(200) { g.consume(voiced, -30.0, it * 20L) }
        assertTrue(verdicts.any { it.kind == SpeakerGate.Kind.YOU })
        // 一段播报结束：下一段是别人说的，旧结论不许顶上。
        g.setPlaying(false, 4000)
        g.setPlaying(true, 4020)
        inner.onFrame = { if (it == 200) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals(SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 200 * 20L))
        g.close()
    }

    // ── 不变量 2：判定落后就丢段，绝不排队 ────────────────────────────────

    @Test fun aSlowJudgeDropsWindowsInsteadOfQueueing() {
        val inner = Inner()
        val embedder = FakeEmbedder()
        val worker = Stalled()
        val g = gate(inner, embedder, worker = worker)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 第一扇窗攒满 → 一个判定任务；判定没回来之前，后面的窗口全部丢弃。
        repeat(95) { g.consume(voiced, -30.0, it * 20L) }
        assertEquals(1, worker.tasks.size)
        repeat(150) { g.consume(voiced, -30.0, (95 + it) * 20L) }
        assertEquals("判定没落地就不许再排", 1, worker.tasks.size)
        worker.drain()
        // 落地之后恢复排程：drain 清空了队列，下一帧再排一个新判定。
        g.consume(voiced, -30.0, 250 * 20L)
        assertEquals("判定落地后恢复排程", 1, worker.tasks.size)
        worker.drain()
        g.consume(voiced, -30.0, 251 * 20L)
        assertEquals(1, worker.tasks.size)
        g.close()
    }

    // ── 判定行为：YOU / OTHER / UNKNOWN 与回声底 ─────────────────────────

    @Test fun youNeedsTwoWindowsWhilePlaying() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.9f }
        val worker = Stalled()
        val g = gate(inner, embedder, worker = worker)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 第一扇窗算出 YOU 也只记 UNKNOWN（回声的单帧高分过不去）。
        repeat(SpeakerGate.WARMUP_SAMPLES / SpeakerGate.FRAME_SAMPLES + 75) {
            g.consume(voiced, -30.0, it * 20L)
        }
        worker.drain() // 判定落地：第一个 YOU 窗口被扣成 UNKNOWN，等人确认。
        inner.onFrame = { if (it == 95) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals("第一个 YOU 窗口要等确认", SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 95 * 20L))
        worker.drain() // 第二扇窗：连续 YOU，确认。
        inner.onFrame = { if (it == 96) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals(SpeechGate.Edge.START, g.consume(voiced, -30.0, 96 * 20L))
        g.close()
    }

    @Test fun otherBelowEchoFloorIsBlockedButRealOthersPass() {
        val inner = Inner()
        val embedder = FakeEmbedder()
        val g = gate(inner, embedder)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 0.2 < reject 的一半（0.45 × 0.5 = 0.225）：播放期这是回声残差，拦。
        embedder.score = 0.2f
        repeat(170) { g.consume(voiced, -30.0, it * 20L) }
        inner.onFrame = { if (it == 170) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals("回声残差不许自打断", SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 170 * 20L))
        // 0.4 高于回声底：真人旁人，allowOthers 放行。
        embedder.score = 0.4f
        repeat(2) { g.consume(voiced, -30.0, (171 + it) * 20L) }
        inner.onFrame = { if (it == 173) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals(SpeechGate.Edge.START, g.consume(voiced, -30.0, 173 * 20L))
        g.close()
    }

    @Test fun othersAreBlockedWhenNotAllowed() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.2f } // 明确的 OTHER
        val g = gate(inner, embedder)
        g.configure(SpeakerGate.Cutoffs(accept = 0.5f, reject = 0.45f, allowOthers = false, enabled = true))
        g.setPlaying(true, 0)
        repeat(170) { g.consume(voiced, -30.0, it * 20L) }
        inner.onFrame = { if (it == 170) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals("关了「他人打断」就拦", SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 170 * 20L))
        g.close()
    }

    @Test fun unknownIsHeldBackWhilePlaying() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.47f } // reject 与 accept 之间
        val g = gate(inner, embedder)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        repeat(170) { g.consume(voiced, -30.0, it * 20L) }
        inner.onFrame = { if (it == 170) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals("播放期 UNKNOWN 最可能是自己的回声", SpeechGate.Edge.NONE, g.consume(voiced, -30.0, 170 * 20L))
        g.close()
    }

    @Test fun nearSilentWindowIsOtherWithoutTouchingTheModel() {
        val inner = Inner()
        val embedder = FakeEmbedder().apply { score = 0.9f }
        val g = gate(inner, embedder)
        g.configure(cutoffs)
        g.setPlaying(true, 0)
        // 全零帧：近乎空白，judge 直接报 OTHER，不劳模型。
        val silent = ShortArray(SpeakerGate.FRAME_SAMPLES)
        repeat(95) { g.consume(silent, -90.0, it * 20L) }
        assertEquals(0, embedder.calls)
        inner.onFrame = { if (it == 95) SpeechGate.Edge.START else SpeechGate.Edge.NONE }
        assertEquals("空白段不能成为打断的理由", SpeechGate.Edge.NONE, g.consume(silent, -90.0, 95 * 20L))
        g.close()
    }
}
