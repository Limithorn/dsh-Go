package io.github.ccch1mneyyy.dsh_app.nativemedia

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.github.ccch1mneyyy.dsh_app.speech.SoftwareAec
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max

/**
 * One fetched sentence during a voice call: decoded to PCM here so the software echo canceller can
 * use the exact samples that go to the speaker as its reference ([SoftwareAec.feedPlayback]).
 *
 * [ClipPlayer] stays the non-call player: MediaPlayer cannot hand out PCM, and without the reference
 * the software AEC has nothing to subtract (the D4 hole). Same events and one-at-a-time semantics as
 * [ClipPlayer], so the companion-voice queue needs no change.
 */
class CallClipPlayer(private val context: Context, private val listener: Listener) {
    interface Listener {
        fun onStarted()

        fun onEnded()

        fun onStopped(reason: String)

        fun onError(reason: String)
    }

    private val main = Handler(Looper.getMainLooper())
    private var thread: Thread? = null
    private var generation = 0

    @Volatile private var running = false
    @Volatile private var track: AudioTrack? = null
    @Volatile private var ducked = false

    /** Decoding or playing. */
    val active get() = thread != null

    /** Starts [file]; false only when it cannot even be opened. Decode failures arrive as onError. */
    fun play(file: File): Boolean {
        stop()
        if (!file.isFile) return false
        val gen = ++generation
        running = true
        thread = Thread({ run(file, gen) }, "dsh-call-audio").also { it.start() }
        return true
    }

    /** Turns the sentence down while the call decides whether it was the person or the echo. */
    fun duck(on: Boolean) {
        ducked = on
        track?.let { t -> runCatching { t.setVolume(if (on) DUCK_VOLUME else 1f) } }
    }

    /** Stops now; the worker leaves its blocking write when the track is released. */
    fun stop() {
        generation++
        running = false
        val t = thread
        thread = null
        runCatching { t?.join(600) }
        releaseTrack()
    }

    private fun post(gen: Int, block: () -> Unit) = main.post { if (gen == generation) block() }

    private fun run(file: File, gen: Int) {
        var extractor: MediaExtractor? = null
        var codec: MediaCodec? = null
        var out: AudioTrack? = null
        var started = false
        var writtenFrames = 0L
        try {
            val ex = MediaExtractor()
            extractor = ex
            ex.setDataSource(file.absolutePath)
            val trackIndex = (0 until ex.trackCount).firstOrNull { i ->
                ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalStateException("no audio track")
            ex.selectTrack(trackIndex)
            val format = ex.getTrackFormat(trackIndex)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: throw IllegalStateException("no mime")
            val sourceRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val sourceChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)

            val dec = MediaCodec.createDecoderByType(mime)
            codec = dec
            dec.configure(format, null, null, 0)
            dec.start()
            val outputFormat = dec.outputFormat
            val rate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE, sourceRate)
            val channels = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT, sourceChannels)
            val encoding = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                outputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }
            if (rate <= 0 || channels <= 0) throw IllegalStateException("bad format")

            val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) throw IllegalStateException("no track")
            val audio = AudioTrack.Builder()
                .setAudioAttributes(ATTRIBUTES)
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(rate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                // 200 ms: long enough for a decoder hiccup, short enough to stay inside the
                // reference's 20–400 ms delay search.
                .setBufferSizeInBytes(max(min, rate * 2 / 5))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            out = audio
            if (audio.state != AudioTrack.STATE_INITIALIZED) throw IllegalStateException("track")
            track = audio
            if (ducked) runCatching { audio.setVolume(DUCK_VOLUME) }
            audio.play()

            var inputDone = false
            var outputDone = false
            val info = MediaCodec.BufferInfo()
            while (running && gen == generation && !outputDone) {
                if (!inputDone) {
                    val inIndex = dec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val input = dec.getInputBuffer(inIndex)
                        val size = if (input != null) ex.readSampleData(input, 0) else -1
                        if (size < 0) {
                            dec.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            dec.queueInputBuffer(inIndex, 0, size, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val outIndex = dec.dequeueOutputBuffer(info, 10_000)
                if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
                if (outIndex < 0) continue
                val buffer = dec.getOutputBuffer(outIndex)
                if (buffer != null && info.size > 0) {
                    buffer.position(info.offset)
                    buffer.limit(info.offset + info.size)
                    val raw = ByteArray(info.size)
                    buffer.get(raw)
                    val pcm = toMono16(raw, channels, encoding)
                    SoftwareAec.feedPlayback(rate, pcm)
                    var offset = 0
                    while (offset < pcm.size && running && gen == generation) {
                        val n = audio.write(pcm, offset, pcm.size - offset, AudioTrack.WRITE_BLOCKING)
                        if (n <= 0) break
                        offset += n
                    }
                    writtenFrames += offset / 2
                    if (!started) {
                        started = true
                        post(gen) { listener.onStarted() }
                    }
                }
                val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                dec.releaseOutputBuffer(outIndex, false)
                if (eos) outputDone = true
            }

            if (started && running && gen == generation) {
                // Let the hardware play what is still buffered before saying it ended.
                val deadline = SystemClock.elapsedRealtime() + END_WAIT_MS
                while (running && gen == generation &&
                    audio.playbackHeadPosition.toLong() < writtenFrames &&
                    SystemClock.elapsedRealtime() < deadline
                ) {
                    Thread.sleep(10)
                }
                post(gen) { listener.onEnded() }
            } else if (!started && running && gen == generation) {
                post(gen) { listener.onError("player") }
            }
        } catch (t: Throwable) {
            if (gen == generation && running) {
                Log.w(TAG, "call clip failed: ${t.javaClass.simpleName}")
                post(gen) { listener.onError("player") }
            }
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor?.release() }
            runCatching { out?.stop() }
            runCatching { out?.release() }
            if (track === out) track = null
            if (thread === Thread.currentThread()) thread = null
        }
    }

    private fun releaseTrack() {
        val t = track ?: return
        track = null
        runCatching { t.pause() }
        runCatching { t.flush() }
        runCatching { t.stop() }
        runCatching { t.release() }
    }

    /** Downmix and normalise to the PCM16 mono the AEC reference and the stream track use. */
    private fun toMono16(raw: ByteArray, channels: Int, encoding: Int): ByteArray {
        if (encoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val floats = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
            val frames = floats.remaining() / channels
            val out = ByteArray(frames * 2)
            for (i in 0 until frames) {
                var sum = 0f
                repeat(channels) { sum += floats.get() }
                val v = (sum / channels * 32767f).toInt().coerceIn(-32768, 32767)
                out[2 * i] = v.toByte()
                out[2 * i + 1] = (v shr 8).toByte()
            }
            return out
        }
        if (channels == 1) return raw
        val shorts = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val frames = shorts.remaining() / channels
        val out = ByteArray(frames * 2)
        for (i in 0 until frames) {
            var sum = 0
            repeat(channels) { sum += shorts.get().toInt() }
            val v = (sum / channels).coerceIn(-32768, 32767)
            out[2 * i] = v.toByte()
            out[2 * i + 1] = (v shr 8).toByte()
        }
        return out
    }

    private companion object {
        const val TAG = "CallClipPlayer"
        const val END_WAIT_MS = 3_000L
        const val DUCK_VOLUME = 0.22f
        val ATTRIBUTES: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
    }
}
