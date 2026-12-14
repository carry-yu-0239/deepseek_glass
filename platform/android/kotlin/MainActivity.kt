package com.carryyu.glassseek.deepseek_glass

import android.Manifest
import android.content.Intent
import android.content.ClipboardManager
import android.content.pm.PackageManager
import android.content.res.Resources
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
    private var appearanceChannel: MethodChannel? = null
    private val camera by lazy { CameraCapture(this) }
    private val imports = Executors.newSingleThreadExecutor()
    private val audioJobs = Executors.newSingleThreadExecutor()
    private val incoming = ArrayDeque<Map<String, Any>>()
    private var sessionToOpen: String? = null
    private var messageLinkToOpen: String? = null
    private val imageOcr by lazy { LocalImageOcr(imports) }
    private var classroom: ClassroomCapture? = null
    private var awaitingClassroom: MethodChannel.Result? = null
    private var awaitingClassroomOwner: ClassroomSpool.Owner? = null
    private val classroomSpool by lazy { ClassroomSpool(File(filesDir, "glassseek-classroom-handoff-v1")) }
    private val classroomJobs = Executors.newSingleThreadExecutor()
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
        classroom?.stop()
        awaitingClassroom?.error("MIC_CANCELLED", "转录已取消", null)
        awaitingClassroom = null
        awaitingClassroomOwner = null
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
        appearanceChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "glassseek/appearance")
        appearanceChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getSystemAccent" -> result.success(systemAccent())
                else -> result.notImplemented()
            }
        }
    }

    private fun systemAccent(): Long? {
        if (Build.VERSION.SDK_INT < 31) return null
        return try {
            getColor(android.R.color.system_accent1_500).toLong() and 0xffffffffL
        } catch (_: Resources.NotFoundException) {
            null
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        camera.onActivityResult(requestCode, resultCode)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        appearanceChannel?.setMethodCallHandler(null)
        appearanceChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        awaitingMic?.error("MIC_PERMISSION", "录音已取消", null)
        awaitingMic = null
        discardRecording()
        awaitingClassroom?.error("MIC_CANCELLED", "转录已取消", null)
        awaitingClassroom = null
        awaitingClassroomOwner = null
        classroom?.discard()
        classroom = null
        classroomJobs.shutdown()
        camera.close()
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
            "takeMessageLink" -> {
                val link = messageLinkToOpen
                messageLinkToOpen = null
                result.success(link)
            }
            "recognizeLocalImage" -> imageOcr.recognize(call.argument<ByteArray>("png"), result)
            "capturePhoto" -> camera.start(result)
            "pasteClipboardImage" -> pasteClipboardImage(result)
            "releaseClipboardImage" -> {
                val path = call.argument<String>("path")
                val workspace = File(cacheDir, SHARE_DIR)
                try {
                    if (path != null) {
                        val file = File(path).canonicalFile
                        if (file.parentFile == workspace.canonicalFile && file.name.startsWith("clipboard-")) file.delete()
                    }
                    result.success(null)
                } catch (_: IOException) {
                    result.success(null)
                }
            }
            "classroomStart" -> {
                val ownerId = call.argument<String>("classroomId")
                val epoch = call.argument<String>("captureEpoch")
                val owner = try {
                    if (ownerId == null && epoch == null) null
                    else ClassroomSpool.Owner(ownerId ?: "", epoch ?: "")
                } catch (_: IllegalArgumentException) {
                    return result.error("AUDIO_OWNER", "无效的课堂录音会话", null)
                }
                if (classroom?.hasFinished() == true) classroom = null
                if (awaitingClassroom != null || awaitingMic != null || capture != null || finishingCapture != null || classroom != null) {
                    result.error("MIC_BUSY", "麦克风正在使用", null)
                } else if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    awaitingClassroom = result
                    awaitingClassroomOwner = owner
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_CLASSROOM_MIC)
                } else startClassroom(result, owner)
            }
            "classroomTake" -> {
                val owner = call.argument<String>("classroomId")
                val current = classroom
                if (owner == null) {
                    result.success(current?.take() ?: mapOf("ended" to true))
                } else classroomIo(result) {
                    if (current != null && current.belongsTo(owner)) current.take()
                    else mapOf("chunks" to classroomSpool.peek(owner), "ended" to true)
                }
            }
            "classroomFlush" -> {
                val owner = call.argument<String>("classroomId")
                val current = classroom
                classroomIo(result) {
                    if (current != null && (owner == null || current.belongsTo(owner))) current.flush()
                    else if (owner != null) mapOf("chunks" to classroomSpool.peek(owner), "ended" to true)
                    else mapOf("ended" to true)
                }
            }
            "classroomFence" -> {
                val owner = call.argument<String>("classroomId")
                val current = classroom
                result.success(if (owner != null && current?.belongsTo(owner) == true) current.fence() else null)
            }
            "classroomAck" -> {
                val owner = call.argument<String>("classroomId") ?: return result.error("AUDIO_OWNER", "缺少课堂会话", null)
                val ids = call.argument<List<String>>("chunkIds") ?: return result.error("AUDIO_OWNER", "缺少录音分片", null)
                classroomIo(result) { classroomSpool.acknowledge(owner, ids); null }
            }
            "classroomDeletePending" -> {
                val owner = call.argument<String>("classroomId") ?: return result.error("AUDIO_OWNER", "缺少课堂会话", null)
                if (classroom?.belongsTo(owner) == true || awaitingClassroomOwner?.classroomId == owner) {
                    return result.error("MIC_BUSY", "请先停止课堂录音", null)
                }
                classroomIo(result) { classroomSpool.deleteClassroom(owner); null }
            }
            "classroomStop" -> {
                val owner = call.argument<String>("classroomId")
                val pendingOwner = awaitingClassroomOwner?.classroomId
                if (owner == null || owner == pendingOwner) {
                    awaitingClassroom?.error("MIC_CANCELLED", "转录已取消", null)
                    awaitingClassroom = null
                    awaitingClassroomOwner = null
                }
                val current = classroom
                if (current == null || (owner != null && !current.belongsTo(owner))) {
                    if (owner == null) return result.success(mapOf("ended" to true))
                    return classroomIo(result) { mapOf("chunks" to classroomSpool.peek(owner), "ended" to true) }
                }
                current.stop()
                classroomJobs.execute {
                    val value = try { current.finish() } catch (_: Exception) {
                        current.discard()
                        mapOf("ended" to true, "error" to true)
                    }
                    runOnUiThread {
                        if (classroom === current && current.hasFinished()) classroom = null
                        result.success(value)
                    }
                }
            }
            "classroomReadPdf", "classroomReadPdfPages" -> {
                val path = call.argument<String>("path") ?: return result.error("PDF", "无法读取 PDF", null)
                imports.execute {
                    try {
                        val file = File(path).canonicalFile
                        if (!file.path.startsWith(cacheDir.canonicalPath + File.separator) &&
                            !file.path.startsWith(filesDir.canonicalPath + File.separator)) throw IOException("Not app-local")
                        val text = if (call.method == "classroomReadPdfPages")
                            ClassroomPdf.pages(this, file)
                        else ClassroomPdf.read(this, file)
                        runOnUiThread { result.success(text) }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("PDF", "无法读取 PDF 文本", null) }
                    }
                }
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
                if (awaitingMic != null || awaitingClassroom != null || classroom != null) {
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
            .putExtra(GenerationService.RETURN_ACTIVITY, componentName.className)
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
            awaitingMic != null || awaitingClassroom != null) return
        val state = getSharedPreferences("glassseek_notifications", MODE_PRIVATE)
        if (state.getBoolean("requested", false)) return
        state.edit().putBoolean("requested", true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode == REQUEST_CLASSROOM_MIC) {
            val pending = awaitingClassroom ?: return
            awaitingClassroom = null
            val owner = awaitingClassroomOwner
            awaitingClassroomOwner = null
            if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) startClassroom(pending, owner)
            else pending.error("MIC_PERMISSION", "未授予麦克风权限", null)
            return
        }
        if (requestCode != REQUEST_MIC) return
        val pending = awaitingMic ?: return
        awaitingMic = null
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            startCapture(pending)
        } else {
            pending.error("MIC_PERMISSION", "未授予麦克风权限", null)
        }
    }

    private fun classroomIo(result: MethodChannel.Result, work: () -> Any?) {
        classroomJobs.execute {
            try {
                val response = work()
                runOnUiThread { result.success(response) }
            } catch (_: Exception) {
                runOnUiThread { result.error("AUDIO_STORAGE", "无法读取或保存课堂录音", null) }
            }
        }
    }

    private fun startClassroom(result: MethodChannel.Result, owner: ClassroomSpool.Owner?) {
        if (!GenerationService.appVisible || capture != null || finishingCapture != null || classroom != null) {
            result.error("MIC_BUSY", "请在前台启动转录", null)
            return
        }
        try {
            val dir = File(cacheDir, CLASSROOM_DIR).apply { mkdirs() }
            classroom = ClassroomCapture.start(dir, if (owner == null) null else classroomSpool, owner)
            result.success(null)
        } catch (_: Exception) {
            result.error("AUDIO", "无法打开麦克风", null)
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
                Intent.ACTION_VIEW -> {
                    val link = intent.data
                    if (link?.scheme == "glassseek" && link.host == "message") {
                        messageLinkToOpen = link.toString().takeIf { it.length <= 512 }
                        if (messageLinkToOpen != null) channel?.invokeMethod("messageLinkAvailable", null)
                    }
                }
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

    private fun pasteClipboardImage(result: MethodChannel.Result) {
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
        val clip = try {
            if (clipboard.primaryClipDescription?.hasMimeType("image/*") == true) clipboard.primaryClip else null
        } catch (_: SecurityException) { null }
        val uri = (if (clip != null && clip.itemCount > 0) clip.getItemAt(0).uri else null)
            ?: return result.success(null)
        if (uri.scheme != "content") return result.success(null)
        imports.execute {
            val image = try {
                val extension = when (contentResolver.getType(uri)?.lowercase(Locale.ROOT)) {
                    "image/jpeg" -> "jpg"
                    "image/png" -> "png"
                    "image/webp" -> "webp"
                    "image/gif" -> "gif"
                    else -> null
                }
                if (extension == null) null else copyShare(uri, 32L * MB, extension)
            } catch (_: Exception) { null }
            runOnUiThread { result.success(image) }
        }
    }

    private fun copyShare(uri: Uri, remaining: Long, clipboardExt: String? = null): Map<String, Any>? {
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
            val safeTitle = (clipboardExt?.let { "粘贴图片.$it" } ?: title ?: "附件" + (fallbackExt?.let { ".$it" } ?: ""))
                .substringAfterLast('/').substringAfterLast('\\')
                .replace(Regex("[\\u0000-\\u001f]"), "_")
                .takeLast(180)
            val ext = safeTitle.substringAfterLast('.', "").lowercase(Locale.ROOT)
            if (ext !in FILE_EXTENSIONS) return null
            val limit = minOf(remaining, if (ext in LARGE_EXTENSIONS) 64L * MB else 32L * MB)
            if (declaredSize?.let { it > limit } == true) return null

            val workspace = File(cacheDir, SHARE_DIR).apply { mkdirs() }
            val destination = File.createTempFile(if (clipboardExt == null) "shared-" else "clipboard-", ".$ext", workspace)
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
        for (folder in listOf(SHARE_DIR, RECORDINGS_DIR, CLASSROOM_DIR, CameraCapture.CACHE_DIRECTORY)) {
            File(cacheDir, folder).listFiles()?.forEach { it.takeIf { item -> item.lastModified() < cutoff }?.delete() }
        }
    }

    companion object {
        private const val REQUEST_MIC = 409
        private const val REQUEST_NOTIFICATIONS = 410
        private const val REQUEST_CLASSROOM_MIC = 411
        private const val CLASSROOM_DIR = "glassseek-classroom-audio"
        private const val MAX_FILES = 5
        private const val MB = 1024L * 1024L
        private const val IMPORT_TOTAL = 100L * MB
        private const val SHARE_DIR = "glassseek-shares"
        private const val RECORDINGS_DIR = "glassseek-recordings"
        private val LARGE_EXTENSIONS = setOf("jpg", "jpeg", "png", "gif", "webp", "pdf", "doc", "docx", "ppt", "pptx")
        private val FILE_EXTENSIONS = LARGE_EXTENSIONS + setOf("txt", "md", "csv", "json", "html", "py", "dart", "js")
    }
}
