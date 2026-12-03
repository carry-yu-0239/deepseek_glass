package com.carryyu.glassseek.deepseek_glass

import kotlin.math.log10
import kotlin.math.sqrt

internal data class RecordingFrame(val elapsedMs: Long, val level: Double, val ended: Boolean)

/** Meter for the actual 16-bit little-endian mono samples written to the WAV. */
internal class PcmRecordingMeter(private val sampleRate: Int) {
    private var totalSamples = 0L
    private var windowSamples = 0
    private var squareSum = 0L

    fun add(pcm: ByteArray, length: Int) {
        val size = length.coerceIn(0, pcm.size) and 1.inv()
        var offset = 0
        while (offset < size) {
            val sample = (pcm[offset + 1].toInt() shl 8) or (pcm[offset].toInt() and 0xff)
            squareSum += sample.toLong() * sample
            offset += 2
        }
        val samples = size / 2
        totalSamples += samples
        windowSamples += samples
    }

    fun takeFrame(ended: Boolean = false): RecordingFrame {
        val rms = if (windowSamples == 0 || squareSum == 0L) 0.0
            else sqrt(squareSum.toDouble() / windowSamples) / 32768.0
        val level = if (rms <= 0.001) 0.0 else (1.0 + 20.0 * log10(rms) / 60.0).coerceIn(0.0, 1.0)
        squareSum = 0
        windowSamples = 0
        return RecordingFrame(totalSamples * 1000 / sampleRate, level, ended)
    }
}
