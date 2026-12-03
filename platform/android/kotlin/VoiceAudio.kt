package com.carryyu.glassseek.deepseek_glass

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.SystemClock
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Capture mono 16-bit PCM and write the WAV container understood by DeepSeek. */
internal class WavCapture private constructor(
    private val path: File,
    private val recorder: AudioRecord,
    private val onFrame: (RecordingFrame) -> Unit,
) {
    private val done = CountDownLatch(1)
    private val terminal = Any()
    @Volatile private var stopping = false
    @Volatile private var cancelled = false
    private var recording: File? = null

    fun requestStop() {
        stopping = true
        try { recorder.stop() } catch (_: IllegalStateException) { }
    }

    fun discard() {
        synchronized(terminal) {
            cancelled = true
            recording?.delete()
            recording = null
        }
        requestStop()
    }

    fun finish(): File? {
        requestStop()
        if (!done.await(5, TimeUnit.SECONDS)) {
            discard()
            return null
        }
        return synchronized(terminal) { recording }
    }

    private fun runWriter() {
        var count = 0L
        val meter = PcmRecordingMeter(RATE)
        var lastFrameAt = 0L
        try {
            RandomAccessFile(path, "rw").use { wav ->
                wav.write(ByteArray(44))
                val data = ByteArray(4096)
                while (!stopping && count < MAX_BYTES) {
                    val size = minOf(data.size.toLong(), MAX_BYTES - count).toInt()
                    val read = recorder.read(data, 0, size)
                    if (read <= 0 && stopping) break
                    if (read < 0) throw IOException("Audio input failed")
                    if (read == 0) continue
                    val completeSamples = read and 1.inv()
                    wav.write(data, 0, completeSamples)
                    count += completeSamples
                    meter.add(data, completeSamples)
                    val now = SystemClock.elapsedRealtime()
                    if (now - lastFrameAt >= METER_INTERVAL_MS && !cancelled) {
                        lastFrameAt = now
                        dispatchFrame(meter.takeFrame())
                    }
                }
                wav.seek(0)
                wav.write(wavHeader(count.toInt()))
            }
            synchronized(terminal) {
                if (!cancelled && count > 0) recording = path
            }
        } catch (_: Exception) {
            synchronized(terminal) { recording = null }
        } finally {
            requestStop()
            recorder.release()
            synchronized(terminal) {
                if (recording == null) path.delete()
            }
            done.countDown()
            if (!cancelled) dispatchFrame(meter.takeFrame(ended = true))
        }
    }

    private fun dispatchFrame(frame: RecordingFrame) {
        // A stale or detached UI must not affect a user's WAV.
        try { onFrame(frame) } catch (_: RuntimeException) { }
    }

    companion object {
        private const val RATE = 16_000
        private const val MAX_BYTES = 115L * RATE * 2
        private const val METER_INTERVAL_MS = 95L

        @SuppressLint("MissingPermission")
        fun start(directory: File, onFrame: (RecordingFrame) -> Unit): WavCapture {
            val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) throw IOException("No recorder")
            val recorder = AudioRecord(MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(min * 2, 4096))
            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                recorder.release()
                throw IOException("No recorder")
            }
            var temporary: File? = null
            try {
                val destination = File.createTempFile("voice-", ".wav", directory)
                temporary = destination
                recorder.startRecording()
                if (recorder.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw IOException("Microphone unavailable")
                return WavCapture(destination, recorder, onFrame).also { capture ->
                    thread(name = "GlassSeek-WAV") { capture.runWriter() }
                }
            } catch (error: Exception) {
                try { recorder.stop() } catch (_: IllegalStateException) { }
                recorder.release()
                temporary?.delete()
                throw error
            }
        }

        private fun wavHeader(dataBytes: Int): ByteArray = ByteBuffer.allocate(44)
            .order(ByteOrder.LITTLE_ENDIAN)
            .put("RIFF".toByteArray(Charsets.US_ASCII)).putInt(36 + dataBytes)
            .put("WAVEfmt ".toByteArray(Charsets.US_ASCII)).putInt(16)
            .putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
            .put("data".toByteArray(Charsets.US_ASCII)).putInt(dataBytes).array()
    }
}

/** Playback of the official tools endpoint's streamed 24 kHz mono Int16 PCM. */
internal class SpeechPlayer {
    private data class Output(val id: Int, val track: AudioTrack, var byteCount: Long = 0)

    private val lock = Any()
    @Volatile private var output: Output? = null
    private var stoppedThrough = -1

    fun open(id: Int) = synchronized(lock) {
        if (id <= stoppedThrough) return@synchronized
        disposeTrack()
        val min = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) throw IOException("No audio output")
        val track = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(RATE).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(min * 2, 8192))
            .build()
        try {
            if (track.state != AudioTrack.STATE_INITIALIZED) throw IOException("No audio output")
            track.play()
            output = Output(id, track)
        } catch (error: Exception) {
            track.release()
            throw error
        }
    }

    fun write(id: Int, bytes: ByteArray) {
        val current = output?.takeIf { it.id == id } ?: return
        if (bytes.size > 8192 || bytes.size % 2 != 0) throw IOException("Invalid audio chunk")
        var position = 0
        val expires = SystemClock.elapsedRealtime() + 6000
        while (position < bytes.size && output === current) {
            val written = synchronized(lock) {
                if (output !== current) return
                current.track.write(bytes, position, bytes.size - position, AudioTrack.WRITE_NON_BLOCKING)
            }
            when {
                written < 0 -> throw IOException("Audio output failed")
                written > 0 -> {
                    position += written
                    current.byteCount += written
                }
                SystemClock.elapsedRealtime() >= expires -> throw IOException("Audio output timed out")
                else -> SystemClock.sleep(8)
            }
        }
    }

    fun finish(id: Int) {
        val current = output?.takeIf { it.id == id } ?: return
        val end = SystemClock.elapsedRealtime() + 6000
        while (output === current && SystemClock.elapsedRealtime() < end) {
            val head = synchronized(lock) {
                if (output !== current) return
                current.track.playbackHeadPosition.toLong() and 0xffffffffL
            }
            if (head >= current.byteCount / 2) break
            SystemClock.sleep(20)
        }
        synchronized(lock) {
            if (output === current) disposeTrack()
        }
    }

    fun stop(id: Int) = synchronized(lock) {
        stoppedThrough = maxOf(stoppedThrough, id)
        if ((output?.id ?: Int.MAX_VALUE) <= id) disposeTrack()
    }

    fun close() = synchronized(lock) {
        stoppedThrough = Int.MAX_VALUE
        disposeTrack()
    }

    private fun disposeTrack() {
        val former = output ?: return
        output = null
        try { former.track.pause() } catch (_: IllegalStateException) { }
        try { former.track.flush() } catch (_: IllegalStateException) { }
        former.track.release()
    }

    companion object {
        private const val RATE = 24_000
    }
}
