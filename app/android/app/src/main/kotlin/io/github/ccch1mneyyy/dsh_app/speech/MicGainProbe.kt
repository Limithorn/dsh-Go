package io.github.ccch1mneyyy.dsh_app.speech

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.SystemClock
import io.github.ccch1mneyyy.dsh_app.nativemedia.SpeechGate
import kotlin.math.max

/**
 * A short listen to the same microphone path a call uses, to recommend a gain.
 *
 * The level is the 75th percentile of 20 ms frame RMS values: the loud parts are speech, the
 * pauses are not. It uses VOICE_COMMUNICATION like [CallCapture], without effects: with no playback
 * going on the platform AEC has nothing to cancel, and the point is the person's voice level.
 */
internal object MicGainProbe {
    private const val RATE = 16_000
    private const val FRAME = RATE / 50
    private const val SKIP_MS = 300L

    data class Reading(val lowDb: Double, val midDb: Double, val highDb: Double, val ms: Int)

    @SuppressLint("MissingPermission") // SpeechPlugin checks RECORD_AUDIO first.
    fun measure(ms: Int = 2_400): Reading? {
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return null
        val record = runCatching {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(min, RATE / 5 * 2),
            )
        }.getOrNull() ?: return null
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            return null
        }
        val levels = ArrayList<Double>()
        val frame = ShortArray(FRAME)
        val started = SystemClock.elapsedRealtime()
        try {
            if (runCatching { record.startRecording() }.isFailure) return null
            while (SystemClock.elapsedRealtime() - started < ms) {
                val n = record.read(frame, 0, frame.size)
                if (n <= 0) break
                if (SystemClock.elapsedRealtime() - started < SKIP_MS) continue
                levels += SpeechGate.levelOf(frame, n)
            }
        } finally {
            runCatching { record.stop() }
            record.release()
        }
        if (levels.size < 20) return null
        levels.sort()
        fun at(percent: Int) = levels[(levels.size * percent / 100).coerceIn(0, levels.size - 1)]
        val low = at(10)
        val mid = at(50)
        val high = at(90)
        if (high < -80.0) return null
        return Reading(low, mid, high, (SystemClock.elapsedRealtime() - started).toInt())
    }
}
