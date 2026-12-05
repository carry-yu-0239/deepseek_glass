package com.carryyu.glassseek.deepseek_glass

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

// A named subclass lets each app instance own its provider without sharing the
// base FileProvider component name with plugins in the same Android manifest.
class GlassSeekCameraProvider : FileProvider()

internal class CameraCapture(private val activity: Activity) {
    private data class Pending(val file: File, val uri: Uri, val result: MethodChannel.Result, var processing: Boolean = false)
    private val imageChecks = Executors.newSingleThreadExecutor()
    private var pending: Pending? = null

    @Suppress("DEPRECATION")
    fun start(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("CAMERA_BUSY", "相机正在使用", null)
            return
        }
        if (activity.isFinishing || activity.isDestroyed) {
            result.success(null)
            return
        }
        var output: File? = null
        try {
            val folder = File(activity.cacheDir, CACHE_DIRECTORY).apply { mkdirs() }
            val file = File.createTempFile("photo-", ".jpg", folder)
            output = file
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.glassseek.camera", file)
            pending = Pending(file, uri, result)
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                .putExtra(MediaStore.EXTRA_OUTPUT, uri)
                .addFlags(URI_FLAGS)
            intent.clipData = ClipData.newRawUri("Photo", uri)
            // Do not query package visibility: starting the implicit activity
            // directly works on Android 11+ and handles missing cameras below.
            activity.startActivityForResult(intent, REQUEST_CODE)
        } catch (_: ActivityNotFoundException) {
            clearFailed(output)
            result.error("CAMERA_UNAVAILABLE", "没有可用的相机", null)
        } catch (_: IOException) {
            clearFailed(output)
            result.error("CAMERA_ERROR", "无法保存照片", null)
        } catch (_: RuntimeException) {
            clearFailed(output)
            result.error("CAMERA_ERROR", "无法打开相机", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int) {
        if (requestCode != REQUEST_CODE) return
        val request = pending ?: return
        if (request.processing) return
        request.processing = true
        revoke(request.uri)
        if (resultCode != Activity.RESULT_OK) {
            pending = null
            request.file.delete()
            request.result.success(null)
            return
        }

        imageChecks.execute {
            val attachment = readAttachment(request.file)
            activity.runOnUiThread {
                if (pending !== request) {
                    request.file.delete()
                } else {
                    pending = null
                    if (attachment == null) {
                        request.file.delete()
                        request.result.error("CAMERA_ERROR", "无法使用这张照片", null)
                    } else {
                        request.result.success(attachment)
                    }
                }
            }
        }
    }

    fun close() {
        val request = pending
        pending = null
        if (request != null) {
            revoke(request.uri)
            request.file.delete()
            request.result.success(null)
        }
        imageChecks.shutdown()
    }

    private fun clearFailed(output: File?) {
        pending?.let { revoke(it.uri) }
        pending = null
        output?.delete()
    }

    private fun revoke(uri: Uri) {
        try { activity.revokeUriPermission(uri, URI_FLAGS) } catch (_: RuntimeException) { }
    }

    private fun readAttachment(file: File): Map<String, Any>? {
        return try {
            val length = file.length()
            if (length <= 3 || length > MAX_BYTES) return null
            // Only actual JPEG bytes are returned to the JPEG attachment flow.
            val jpeg = file.inputStream().buffered().use { stream ->
                stream.read() == 0xff && stream.read() == 0xd8 && stream.read() == 0xff
            }
            if (!jpeg) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val time = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.ROOT).format(Date())
            mapOf("name" to "IMG_$time.jpg", "path" to file.absolutePath, "size" to length)
        } catch (_: IOException) {
            null
        } catch (_: RuntimeException) {
            null
        }
    }

    companion object {
        const val CACHE_DIRECTORY = "glassseek-camera"
        private const val REQUEST_CODE = 421
        private const val URI_FLAGS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        private const val MAX_BYTES = 64L * 1024L * 1024L
    }
}
