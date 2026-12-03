package com.carryyu.glassseek.deepseek_glass

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private val imports = Executors.newSingleThreadExecutor()
    private val audioJobs = Executors.newSingleThreadExecutor()
    private val incoming = ArrayDeque<Map<String, Any>>()
    private var sessionToOpen: String? = null
    private var awaitingMic: MethodChannel.Result? = null
    private var capture: WavCapture? = null
    private var finishingCapture: WavCapture? = null
    private var captureEpoch = 0L
    private val player = SpeechPlayer()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (state == null) receiveIncoming(intent)
        imports.execute(::pruneCache)
    }

    override fun onStart() {
        super.onStart()
        GenerationService.appVisible = true
    }

    override fun onStop() {
        GenerationService.appVisible = false
        capture?.requestStop()
        super.onStop()
    }

    override fun onNewIntent(source: Intent) {
        super.onNewIntent(source)
        setIntent(source)
        receiveIncoming(source)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "glassseek/android")
        channel?.setMethodCallHandler(::handle)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        awaitingMic?.error("MIC_PERMISSION", "录音已取消", null)
        awaitingMic = null
        discardRecording()
        player.close()
        imports.shutdown()
        audioJobs.shutdown()
        super.onDestroy()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "takeIncoming" -> {
                val snapshot = incoming.toList()
                incoming.clear()
                result.success(snapshot)
            }
            "takeOpenSession" -> {
                val session = sessionToOpen
                sessionToOpen = null
                result.success(session)
            }
            "generationStarted" -> {
                val command = generationCommand(call, GenerationService.START)
                if (command != null && GenerationService.appVisible) {
                    try {
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(command) else startService(command)
                        requestNotificationPermissionOnce()
                    } catch (_: RuntimeException) {
                        // The network stream still works in the foreground.
                    }
                }
                result.success(null)
            }
            "generationProgress" -> {
                val command = generationCommand(call, GenerationService.UPDATE)
                if (command != null && GenerationService.running) updateService(command)
                result.success(null)
            }
            "generationFinished" -> {
                val command = generationCommand(call, GenerationService.FINISH)
                if (command != null) updateService(command)
                result.success(null)
            }
            "startRecording" -> {
                if (awaitingMic != null) {
                    result.error("MIC_PERMISSION", "正在等待麦克风授权", null)
                } else if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    awaitingMic = result
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_MIC)
                } else {
                    startCapture(result)
                }
            }
            "finishRecording" -> {
                val current = capture ?: return result.success(null)
                ++captureEpoch
                capture = null
                finishingCapture = current
                current.requestStop()
                audioJobs.execute {
                    val file = try { current.finish() } catch (_: Exception) { current.discard(); null }
                    runOnUiThread {
                        if (finishingCapture !== current) {
                            file?.delete()
                            result.success(null)
                        } else {
                            finishingCapture = null
                            result.success(file?.absolutePath)
                        }
                    }
                }
            }
            "cancelRecording" -> {
                awaitingMic?.error("MIC_CANCELLED", "录音已取消", null)
                awaitingMic = null
                discardRecording()
                result.success(null)
            }
            "openAudioOutput" -> {
                val id = call.argument<Int>("id") ?: return result.error("AUDIO", "无法播放", null)
                audioWork(result) { player.open(id); null }
            }
            "writeAudioOutput" -> {
                val id = call.argument<Int>("id") ?: return result.error("AUDIO", "无法播放", null)
                val bytes = call.argument<ByteArray>("bytes") ?: return result.error("AUDIO", "无法播放", null)
                audioWork(result) { player.write(id, bytes); null }
            }
            "finishAudioOutput" -> {
                val id = call.argument<Int>("id") ?: return result.error("AUDIO", "无法播放", null)
                audioWork(result) { player.finish(id); null }
            }
            "stopAudioOutput" -> {
                val id = call.argument<Int>("id") ?: return result.success(null)
                player.stop(id)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun generationCommand(call: MethodCall, action: String): Intent? {
        val id = call.argument<String>("id")?.takeIf { it.isNotBlank() && it.length <= 160 } ?: return null
        return Intent(this, GenerationService::class.java)
            .setAction(action)
            .putExtra(GenerationService.SESSION, id)
            .putExtra(GenerationService.CHARACTERS, call.argument<Int>("characters") ?: -1)
            .putExtra(GenerationService.STAGE, call.argument<String>("stage"))
            .putExtra(GenerationService.SUCCEEDED, call.argument<Boolean>("succeeded") ?: false)
    }

    private fun updateService(command: Intent) {
        try { startService(command) } catch (_: RuntimeException) { }
    }

    private fun requestNotificationPermissionOnce() {
        if (Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED ||
            awaitingMic != null) return
        val state = getSharedPreferences("glassseek_notifications", MODE_PRIVATE)
        if (state.getBoolean("requested", false)) return
        state.edit().putBoolean("requested", true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode != REQUEST_MIC) return
        val pending = awaitingMic ?: return
        awaitingMic = null
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            startCapture(pending)
        } else {
            pending.error("MIC_PERMISSION", "未授予麦克风权限", null)
        }
    }

    private fun startCapture(result: MethodChannel.Result) {
        if (!GenerationService.appVisible) {
            result.error("AUDIO", "请在前台开始录音", null)
            return
        }
        if (capture != null || finishingCapture != null) {
            result.error("AUDIO", "已有录音", null)
            return
        }
        try {
            val dir = File(cacheDir, RECORDINGS_DIR).apply { mkdirs() }
            val epoch = ++captureEpoch
            capture = WavCapture.start(dir) { frame ->
                runOnUiThread {
                    if (captureEpoch == epoch && capture != null) {
                        channel?.invokeMethod("recordingFrame", mapOf(
                            "elapsedMs" to frame.elapsedMs,
                            "level" to frame.level,
                            "ended" to frame.ended,
                        ))
                    }
                }
            }
            result.success(null)
        } catch (_: RuntimeException) {
            result.error("AUDIO", "无法打开麦克风", null)
        } catch (_: IOException) {
            result.error("AUDIO", "无法开始录音", null)
        }
    }

    private fun discardRecording() {
        ++captureEpoch
        capture?.discard()
        capture = null
        finishingCapture?.discard()
        finishingCapture = null
    }

    private fun audioWork(result: MethodChannel.Result, work: () -> Any?) {
        audioJobs.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (_: Exception) {
                runOnUiThread { result.error("AUDIO", "无法处理音频", null) }
            }
        }
    }

    private fun receiveIncoming(source: Intent?) {
        val intent = source ?: return
        try {
            when (intent.action) {
                GenerationService.OPEN -> {
                    sessionToOpen = intent.getStringExtra(GenerationService.SESSION)
                        ?.takeIf { it.isNotBlank() && it.length <= 160 }
                    if (sessionToOpen != null) channel?.invokeMethod("sessionAvailable", null)
                }
                Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE, Intent.ACTION_PROCESS_TEXT -> {
                    val selecting = intent.action == Intent.ACTION_PROCESS_TEXT
                    val field = if (selecting) Intent.EXTRA_PROCESS_TEXT else Intent.EXTRA_TEXT
                    val clip = intent.clipData
                    val streams = if (selecting) emptyList() else streamUris(intent)
                    val sharedLinks = streams.filter { it.scheme.equals("https", true) || it.scheme.equals("http", true) }
                    val text = (intent.getCharSequenceExtra(field)?.toString()
                        ?: clip?.let { if (it.itemCount > 0) it.getItemAt(0).text?.toString() else null }
                        ?: sharedLinks.joinToString("\n")).take(100000)
                    val uris = streams - sharedLinks.toSet()
                    if (text.isBlank() && uris.isEmpty()) return
                    if (uris.isEmpty()) {
                        enqueue(text, emptyList(), selecting, 0)
                    } else {
                        imports.execute {
                            val files = mutableListOf<Map<String, Any>>()
                            var remaining = IMPORT_TOTAL
                            for (uri in uris.take(MAX_FILES)) {
                                val file = copyShare(uri, remaining) ?: continue
                                files.add(file)
                                remaining -= file.getValue("size") as Long
                            }
                            runOnUiThread { enqueue(text, files, selecting, uris.size - files.size) }
                        }
                    }
                }
            }
        } catch (_: RuntimeException) {
            // Intents from other apps can contain unsupported or malformed extras.
        }
    }

    private fun enqueue(text: String, files: List<Map<String, Any>>, selection: Boolean, rejected: Int) {
        if (isFinishing || isDestroyed) return
        if (incoming.size >= 8) incoming.removeFirst()
        incoming.addLast(mapOf("text" to text, "files" to files, "fromSelection" to selection, "rejectedFiles" to rejected))
        channel?.invokeMethod("sharingAvailable", null)
    }

    @Suppress("DEPRECATION")
    private fun streamUris(intent: Intent): List<Uri> {
        val uris = LinkedHashSet<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.take(16)?.let(uris::addAll)
        } else {
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::add)
        }
        intent.clipData?.let { clip ->
            for (i in 0 until minOf(clip.itemCount, 16)) clip.getItemAt(i).uri?.let(uris::add)
        }
        return uris.toList()
    }

    private fun copyShare(uri: Uri, remaining: Long): Map<String, Any>? {
        if (uri.scheme != "content" || remaining <= 0) return null
        var target: File? = null
        try {
            var title: String? = null
            var declaredSize: Long? = null
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 && !cursor.isNull(it) }?.let {
                        title = cursor.getString(it)
                    }
                    cursor.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !cursor.isNull(it) }?.let {
                        declaredSize = cursor.getLong(it)
                    }
                }
            }
            val fallbackExt = MimeTypeMap.getSingleton().getExtensionFromMimeType(contentResolver.getType(uri))
            val safeTitle = (title ?: "附件" + (fallbackExt?.let { ".$it" } ?: ""))
                .substringAfterLast('/').substringAfterLast('\\')
                .replace(Regex("[\\u0000-\\u001f]"), "_")
                .takeLast(180)
            val ext = safeTitle.substringAfterLast('.', "").lowercase(Locale.ROOT)
            if (ext !in FILE_EXTENSIONS) return null
            val limit = minOf(remaining, if (ext in LARGE_EXTENSIONS) 64L * MB else 32L * MB)
            if (declaredSize?.let { it > limit } == true) return null

            val workspace = File(cacheDir, SHARE_DIR).apply { mkdirs() }
            val destination = File.createTempFile("shared-", ".$ext", workspace)
            target = destination
            val total = contentResolver.openInputStream(uri)?.use { input ->
                destination.outputStream().use { output ->
                    val buffer = ByteArray(32768)
                    var length = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count == -1) break
                        if (count == 0) break
                        length += count
                        if (length > limit) throw IOException("Attachment exceeds limit")
                        output.write(buffer, 0, count)
                    }
                    length
                }
            } ?: 0L
            if (total == 0L) {
                destination.delete()
                return null
            }
            return mapOf("name" to safeTitle, "path" to destination.absolutePath, "size" to total)
        } catch (_: Exception) {
            target?.delete()
            return null
        }
    }

    private fun pruneCache() {
        val cutoff = System.currentTimeMillis() - 86_400_000L
        for (folder in listOf(SHARE_DIR, RECORDINGS_DIR)) {
            File(cacheDir, folder).listFiles()?.forEach { it.takeIf { item -> item.lastModified() < cutoff }?.delete() }
        }
    }

    companion object {
        private const val REQUEST_MIC = 409
        private const val REQUEST_NOTIFICATIONS = 410
        private const val MAX_FILES = 5
        private const val MB = 1024L * 1024L
        private const val IMPORT_TOTAL = 100L * MB
        private const val SHARE_DIR = "glassseek-shares"
        private const val RECORDINGS_DIR = "glassseek-recordings"
        private val LARGE_EXTENSIONS = setOf("jpg", "jpeg", "png", "gif", "webp", "pdf", "doc", "docx", "ppt", "pptx")
        private val FILE_EXTENSIONS = LARGE_EXTENSIONS + setOf("txt", "md", "csv", "json", "html", "py", "dart", "js")
    }
}
