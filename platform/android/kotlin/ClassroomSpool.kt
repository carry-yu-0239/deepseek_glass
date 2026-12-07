package com.carryyu.glassseek.deepseek_glass

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID

/** App-private handoff. A take is a peek; only Dart's durable registration ACK releases it. */
internal class ClassroomSpool(
    private val root: File,
    private val clock: () -> Long = System::currentTimeMillis,
    private val byteLimit: Long = 8L * 1024L * 1024L,
) {
    data class Owner(val classroomId: String, val epoch: String) {
        init { require(safeOwner.matches(classroomId) && safeOwner.matches(epoch)) }
    }

    private data class Offer(
        val id: String, val epoch: String, val seq: Long, val first: Long, val end: Long,
        val startMs: Long, val endMs: Long, val length: Long, val expires: Long, val gap: String,
    ) {
        fun encode(): String = listOf(id, epoch, seq, first, end, startMs, endMs, length, expires, gap).joinToString("\t")
        fun wire(path: String?): Map<String, Any> = buildMap {
            put("chunkId", id)
            put("captureEpoch", epoch)
            put("captureSeq", seq)
            put("sampleStart", first)
            put("sampleEnd", end)
            put("startedAt", startMs)
            put("endedAt", endMs)
            put("bytes", length)
            put("expiresAt", expires)
            if (path != null) put("path", path)
            if (gap.isNotEmpty()) put("gap", gap)
        }
    }

    fun newPart(owner: Owner): File = synchronized(guard) {
        val folder = ownerFolder(owner.classroomId)
        if (!folder.exists() && !folder.mkdirs()) throw IOException("Cannot prepare capture spool")
        val file = File(folder, "${UUID.randomUUID()}.part")
        if (!file.createNewFile()) throw IOException("Cannot reserve capture spool")
        file
    }

    fun seal(
        owner: Owner, part: File, seq: Long, first: Long, end: Long,
        startMs: Long, endMs: Long,
    ) = synchronized(guard) {
        val directory = ownerFolder(owner.classroomId)
        val id = part.name.removeSuffix(".part")
        val size = 44L + (end - first) * 2L
        if (part.parentFile != directory || !safeId.matches(id) || part.length() != size ||
            seq < 0 || first < 0 || end <= first || endMs < startMs) {
            throw IOException("Invalid sealed capture")
        }
        recover(directory)
        val used = root.listFiles()?.filter { it.isDirectory && safeOwner.matches(it.name) }?.sumOf { room ->
            // Expired raw bytes in a previously used room must not starve a new room.
            for (manifest in room.listFiles()?.filter { it.name.endsWith(".job") } ?: emptyList()) {
                val offer = decode(manifest)
                if (clock() >= offer.expires) updateAvailability(room, manifest, offer)
            }
            room.listFiles()?.filter { it.name.endsWith(".wav") }?.sumOf { it.length() } ?: 0L
        } ?: 0L
        val roomCount = directory.listFiles()?.count { it.name.endsWith(".job") } ?: 0
        if (roomCount >= maxOffers) throw IOException("Capture manifest limit")
        val gap = if (used + size > byteLimit) "overflow" else ""
        val offer = Offer(id, owner.epoch, seq, first, end, startMs, endMs, size, clock() + ttlMs, gap)
        val pending = File(directory, "$id.offer")
        atomicWrite(pending, offer.encode())
        promote(directory, pending, offer)
    }

    fun peek(classroom: String): List<Map<String, Any>> = synchronized(guard) {
        val directory = ownerFolder(classroom)
        if (!directory.exists()) return@synchronized emptyList()
        recover(directory)
        val offers = directory.listFiles()?.filter { it.name.endsWith(".job") } ?: emptyList()
        offers.map { meta -> updateAvailability(directory, meta, decode(meta)) }
            .sortedWith(compareBy<Offer> { it.startMs }.thenBy { it.epoch }.thenBy { it.seq })
            .map { offer ->
                offer.wire(if (offer.gap.isEmpty()) File(directory, "${offer.id}.wav").absolutePath else null)
            }
    }

    private fun updateAvailability(directory: File, meta: File, old: Offer): Offer {
        val wav = File(directory, "${old.id}.wav")
        val gap = when {
            old.gap.isNotEmpty() -> old.gap
            clock() >= old.expires -> "expired"
            !wav.exists() || wav.length() != old.length -> "missing"
            else -> ""
        }
        val updated = if (gap == old.gap) old else old.copy(gap = gap).also {
            // Preserve the interval, then remove the expired or unusable raw audio.
            atomicWrite(meta, it.encode())
        }
        if (gap.isNotEmpty()) wav.delete()
        return updated
    }

    fun acknowledge(classroom: String, ids: Collection<String>) = synchronized(guard) {
        val directory = ownerFolder(classroom)
        if (ids.size > maxOffers || ids.any { !safeId.matches(it) }) throw IOException("Invalid ACK")
        for (id in ids.toSet()) {
            val manifest = File(directory, "$id.job")
            if (!manifest.exists()) continue
            if (decode(manifest).id != id) throw IOException("Capture identity mismatch")
            val marked = File(directory, "$id.ack")
            if (!manifest.renameTo(marked)) throw IOException("Cannot commit capture acknowledgement")
            finalizeAck(directory, marked)
        }
    }

    fun deleteClassroom(classroom: String) = synchronized(guard) {
        val directory = ownerFolder(classroom)
        if (directory.exists() && !directory.deleteRecursively()) throw IOException("Cannot delete capture spool")
    }

    private fun ownerFolder(classroom: String): File {
        if (!safeOwner.matches(classroom)) throw IOException("Invalid classroom")
        return File(root, classroom)
    }

    private fun recover(directory: File) {
        for (pending in directory.listFiles() ?: emptyArray()) {
            when {
                pending.name.endsWith(".offer") -> promote(directory, pending, decode(pending))
                pending.name.endsWith(".ack") -> finalizeAck(directory, pending)
                pending.name.endsWith(".part") && clock() - pending.lastModified() >= ttlMs -> {
                    val id = pending.name.removeSuffix(".part")
                    if (safeId.matches(id) && !File(directory, "$id.offer").exists()) pending.delete()
                }
            }
        }
    }

    private fun finalizeAck(directory: File, marked: File) {
        val id = decode(marked).id
        val wav = File(directory, "$id.wav")
        if (wav.exists() && !wav.delete()) throw IOException("Cannot release acknowledged capture")
        if (!marked.delete() && marked.exists()) throw IOException("Cannot release capture manifest")
    }

    fun abandonUnregisteredPart(part: File) = synchronized(guard) {
        val id = part.name.removeSuffix(".part")
        if (safeId.matches(id) && !File(part.parentFile, "$id.offer").exists()) part.delete()
    }

    private fun promote(directory: File, pending: File, offer: Offer) {
        val part = File(directory, "${offer.id}.part")
        val wav = File(directory, "${offer.id}.wav")
        val manifest = File(directory, "${offer.id}.job")
        if (manifest.exists()) {
            if (pending.exists() && !pending.delete()) throw IOException("Cannot close capture transaction")
            return
        }
        var finalOffer = offer
        if (offer.gap.isEmpty() && !wav.exists()) {
            if (part.exists() && part.length() == offer.length) {
                if (!part.renameTo(wav)) throw IOException("Cannot seal capture")
            } else {
                finalOffer = offer.copy(gap = "missing")
            }
        }
        if (finalOffer.gap != offer.gap) atomicWrite(pending, finalOffer.encode())
        if (!pending.renameTo(manifest)) throw IOException("Cannot commit capture manifest")
        if (finalOffer.gap.isNotEmpty()) {
            part.delete()
            wav.delete()
        }
    }

    private fun atomicWrite(target: File, content: String) {
        val temporary = File(target.parentFile, "${target.name}.${UUID.randomUUID()}.tmp")
        try {
            FileOutputStream(temporary).use { out ->
                out.write(content.toByteArray(Charsets.UTF_8))
                out.fd.sync()
            }
            if (!temporary.renameTo(target)) throw IOException("Cannot commit capture metadata")
        } finally {
            temporary.delete()
        }
    }

    private fun decode(file: File): Offer {
        if (file.length() !in 1L..2048L) throw IOException("Invalid capture metadata size")
        val fields = file.readText(Charsets.UTF_8).split('\t')
        if (fields.size != 10 || !safeId.matches(fields[0]) || !safeOwner.matches(fields[1]) ||
            file.name.substringBefore('.') != fields[0] || fields[9] !in allowedGaps) {
            throw IOException("Invalid capture metadata")
        }
        val numbers = fields.subList(2, 9).map { it.toLongOrNull() ?: throw IOException("Invalid capture index") }
        val (seq, first, end) = numbers
        if (seq < 0 || first < 0 || end <= first || numbers[4] < numbers[3] ||
            numbers[5] != 44L + (end - first) * 2L || numbers[5] > 650000L) {
            throw IOException("Invalid capture bounds")
        }
        return Offer(fields[0], fields[1], seq, first, end, numbers[3], numbers[4], numbers[5], numbers[6], fields[9])
    }

    companion object {
        private val guard = Any()
        private val safeOwner = Regex("[A-Za-z0-9_-]{1,160}")
        private val safeId = Regex("[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}")
        private val allowedGaps = setOf("", "overflow", "expired", "missing")
        private const val maxOffers = 4096
        private const val ttlMs = 15L * 60L * 1000L
    }
}
