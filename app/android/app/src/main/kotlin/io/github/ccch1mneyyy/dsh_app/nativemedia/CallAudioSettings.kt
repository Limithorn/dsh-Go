package io.github.ccch1mneyyy.dsh_app.nativemedia

/**
 * Call-capture knobs the settings page owns: the software echo canceller's switch, the level below
 * which a sound is not taken for a person while the AI plays, and the microphone gain. Dart sends
 * them with `callStart`; the defaults are what a call gets before anybody touches the settings.
 */
object CallAudioSettings {
    /** The fork's whole voice-enhance module: off means upstream call behaviour. */
    @Volatile var enhance: Boolean = false

    @Volatile var softwareAec: Boolean = false

    /** −100 dBFS is no floor at all: upstream takes every voice as a person. */
    @Volatile var playbackLevelDb: Double = -100.0
    @Volatile var micGain: Float = 1f

    /** Amplifies a 16 kHz frame in place: after AEC, before level, gate and recognition. */
    fun applyGain(frame: ShortArray) {
        val gain = micGain
        if (gain == 1f) return
        for (i in frame.indices) {
            frame[i] = (frame[i] * gain).toInt().coerceIn(-32768, 32767).toShort()
        }
    }
}
