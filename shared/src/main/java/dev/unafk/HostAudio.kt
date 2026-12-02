package dev.unafk

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Log
import java.net.Socket

/** Plays what a host is playing. */
object HostAudio {
    private const val TAG = "unafk"

    /**
     * Plays the sound of the host behind loopback [port] for as long as
     * [alive] returns true: a connection carrying 48 kHz stereo 16-bit PCM.
     * Writes never block, so after a network stall the backlog is dropped
     * instead of being played late. Reconnects if the connection drops.
     * Blocks; run it on its own thread.
     */
    fun play(port: Int, alive: () -> Boolean) {
        while (alive()) {
            var track: AudioTrack? = null
            var sock: Socket? = null
            try {
                sock = Socket("127.0.0.1", port).apply {
                    tcpNoDelay = true
                    soTimeout = 3000 // so that alive() is checked even when the host is silent
                }
                sock.getOutputStream().write("{\"audio\":true}\n".toByteArray())
                val format = AudioFormat.Builder()
                    .setSampleRate(48000)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                    .build()
                val min = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build()
                    )
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(maxOf(min, 48000 * 4 / 8)) // about 125 ms
                    .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                track.play()
                val input = sock.getInputStream()
                val buf = ByteArray(4800 * 4)
                var have = 0
                var total = 0L
                while (alive()) {
                    val n = try {
                        input.read(buf, have, buf.size - have)
                    } catch (e: java.net.SocketTimeoutException) {
                        continue
                    }
                    if (n < 0) break
                    have += n
                    val whole = have - have % 4 // whole stereo frames only
                    if (whole > 0) {
                        track.write(buf, 0, whole, AudioTrack.WRITE_NON_BLOCKING)
                        System.arraycopy(buf, whole, buf, 0, have - whole)
                        have -= whole
                    }
                    if (total == 0L) Log.i(TAG, "audio: first samples received")
                    total += n
                }
            } catch (e: Exception) {
                if (alive()) Log.w(TAG, "audio stopped: ${e.message}")
            } finally {
                runCatching { sock?.close() }
                runCatching { track?.stop(); track?.release() }
            }
            if (alive()) Thread.sleep(2000)
        }
    }
}
