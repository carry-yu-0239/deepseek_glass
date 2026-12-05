package com.carryyu.glassseek.deepseek_glass

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** One uninterrupted PCM stream, rotated to complete WAVs without restarting the mic. */
internal class ClassroomCapture private constructor(
    private val directory: File,
    private val mic: AudioRecord,
    private val epochMs: Long,
) {
    private val lock = Any()
    private val completed = ArrayDeque<Map<String, Any>>()
    private val done = CountDownLatch(1)
    private var flushRequest: CountDownLatch? = null
    @Volatile private var stopping = false
    @Volatile private var discarded = false
    @Volatile private var ended = false
    @Volatile private var error = false

    fun stop() {
        stopping = true
        try { mic.stop() } catch (_: IllegalStateException) {}
    }

    fun take(): Map<String, Any> = synchronized(lock) {
        val result = mapOf("chunks" to completed.toList(), "ended" to ended, "error" to error)
        completed.clear()
        result
    }

    fun flush(): Map<String, Any> {
        val request = synchronized(lock) {
            if (ended || stopping) null
            else flushRequest ?: CountDownLatch(1).also { flushRequest = it }
        }
        request?.await(650, TimeUnit.MILLISECONDS)
        return take()
    }

    fun finish(): Map<String, Any> {
        stop()
        if (!done.await(3, TimeUnit.SECONDS)) {
            discard()
            return mapOf("chunks" to emptyList<Any>(), "ended" to true, "error" to true)
        }
        return take()
    }

    fun discard() {
        synchronized(lock) {
            discarded = true
            for (chunk in completed) File(chunk.getValue("path") as String).delete()
            completed.clear()
        }
        stop()
    }

    private fun writeChunks() {
        var file: File? = null
        var wav: RandomAccessFile? = null
        var count = 0
        var total = 0L
        var signal = 0
        val data = ByteArray(4096)
        fun finishChunk() {
            val target = file ?: return
            val opened = wav ?: return
            opened.seek(0)
            opened.write(header(count))
            opened.close()
            wav = null
            synchronized(lock) {
                // Never transmit empty/no-signal chunks or retain an unbounded backlog.
                if (!discarded && count >= RATE * 2 / 2 && signal >= MIN_SIGNAL_SAMPLES && completed.size < MAX_QUEUED) {
                    completed.addLast(mapOf(
                        "path" to target.absolutePath,
                        "startedAt" to epochMs + (total - count) * 1000 / (RATE * 2),
                        "endedAt" to epochMs + total * 1000 / (RATE * 2),
                    ))
                } else {
                    target.delete()
                    if (!discarded && count >= RATE && signal >= MIN_SIGNAL_SAMPLES && completed.size >= MAX_QUEUED) {
                        error = true
                        stopping = true
                    }
                }
            }
            file = null
            count = 0
            signal = 0
        }

        try {
            while (!stopping) {
                val read = mic.read(data, 0, minOf(data.size, CHUNK_BYTES - count))
                if (read < 0 && !stopping) throw IOException("Audio input failed")
                if (read <= 0) continue
                val valid = read and 1.inv()
                if (valid == 0) continue
                if (wav == null) {
                    val target = File.createTempFile("classroom-", ".wav", directory)
                    file = target
                    wav = RandomAccessFile(target, "rw").also { it.write(ByteArray(44)) }
                }
                wav!!.write(data, 0, valid)
                for (i in 0 until valid step 2) {
                    val sample = ((data[i + 1].toInt() shl 8) or (data[i].toInt() and 255))
                    if (sample > 120 || sample < -120) signal++
                }
                count += valid
                total += valid
                if (count == CHUNK_BYTES) finishChunk()
                val flush = synchronized(lock) { flushRequest.also { flushRequest = null } }
                if (flush != null) {
                    try { if (count >= RATE * 2 / 2) finishChunk() } finally { flush.countDown() }
                }
            }
            finishChunk()
        } catch (_: Exception) {
            error = true
        } finally {
            try { wav?.close() } catch (_: IOException) {}
            file?.delete()
            stop()
            mic.release()
            synchronized(lock) {
                ended = true
                flushRequest?.countDown()
                flushRequest = null
            }
            done.countDown()
        }
    }

    companion object {
        private const val RATE = 16000
        private const val CHUNK_BYTES = RATE * 2 * 16
        private const val MIN_SIGNAL_SAMPLES = 400
        private const val MAX_QUEUED = 4

        @SuppressLint("MissingPermission")
        fun start(directory: File): ClassroomCapture {
            val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) throw IOException("No recorder")
            val mic = AudioRecord(MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(min * 2, 4096))
            try {
                if (mic.state != AudioRecord.STATE_INITIALIZED) throw IOException("No recorder")
                mic.startRecording()
                if (mic.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw IOException("No microphone")
                return ClassroomCapture(directory, mic, System.currentTimeMillis()).also { capture ->
                    thread(name = "GlassSeek-classroom") { capture.writeChunks() }
                }
            } catch (error: Exception) {
                try { mic.stop() } catch (_: IllegalStateException) {}
                mic.release()
                throw error
            }
        }

        private fun header(bytes: Int): ByteArray = ByteBuffer.allocate(44)
            .order(ByteOrder.LITTLE_ENDIAN)
            .put("RIFF".toByteArray(Charsets.US_ASCII)).putInt(36 + bytes)
            .put("WAVEfmt ".toByteArray(Charsets.US_ASCII)).putInt(16)
            .putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
            .put("data".toByteArray(Charsets.US_ASCII)).putInt(bytes).array()
    }
}
