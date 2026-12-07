package com.carryyu.glassseek.deepseek_glass

import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/** Runs bundled Chinese/Latin recognition against explicit, size-limited pixels. */
class LocalImageOcr(private val decoder: Executor) {
    private val main = Handler(Looper.getMainLooper())
    private var processing = false

    fun recognize(bytes: ByteArray?, response: MethodChannel.Result) {
        if (processing) return response.error("OCR_BUSY", "正在识别图片", null)
        if (bytes == null || bytes.isEmpty() || bytes.size > 8 * 1024 * 1024) {
            return response.error("OCR_INPUT", "选区太大或不可读", null)
        }
        processing = true
        try {
            decoder.execute {
                try { decodeAndRecognize(bytes, response) }
                catch (_: RuntimeException) { fail(response, "OCR_FAILED", "识别失败") }
            }
        } catch (_: RuntimeException) {
            processing = false
            response.error("OCR_FAILED", "识别失败", null)
        }
    }

    private fun fail(response: MethodChannel.Result, error: String, description: String) {
        main.post {
            processing = false
            response.error(error, description, null)
        }
    }

    private fun decodeAndRecognize(bytes: ByteArray, response: MethodChannel.Result) {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outMimeType != "image/png" ||
            bounds.outWidth !in 16..1600 || bounds.outHeight !in 16..1600) {
            return fail(response, "OCR_INPUT", "选区太小或不可读")
        }
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            ?: return fail(response, "OCR_INPUT", "无法读取选区")
        val recognizer = try {
            TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        } catch (error: Exception) {
            bitmap.recycle()
            return fail(response, "OCR_NOT_AVAILABLE", "本机无法识别图片")
        }
        try {
            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                .addOnCompleteListener { task ->
                    try {
                        if (!task.isSuccessful) {
                            response.error("OCR_FAILED", "识别失败", null)
                        } else {
                            val rows = task.result.textBlocks.flatMap { it.lines }.mapNotNull { line ->
                                val rect = line.boundingBox ?: return@mapNotNull null
                                if (line.text.isBlank()) return@mapNotNull null
                                val left = rect.left.toDouble().div(bitmap.width).coerceIn(0.0, 1.0)
                                val right = rect.right.toDouble().div(bitmap.width).coerceIn(0.0, 1.0)
                                val top = rect.top.toDouble().div(bitmap.height).coerceIn(0.0, 1.0)
                                val bottom = rect.bottom.toDouble().div(bitmap.height).coerceIn(0.0, 1.0)
                                if (right <= left || bottom <= top) return@mapNotNull null
                                mapOf<String, Any>(
                                    "text" to line.text.take(512),
                                    "rect" to listOf(left, top, right, bottom)
                                )
                            }.take(200)
                            response.success(rows)
                        }
                    } finally {
                        recognizer.close()
                        bitmap.recycle()
                        processing = false
                    }
                }
        } catch (error: Exception) {
            recognizer.close()
            bitmap.recycle()
            fail(response, "OCR_FAILED", "识别失败")
        }
    }
}
