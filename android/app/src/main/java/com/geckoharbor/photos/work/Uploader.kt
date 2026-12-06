package com.geckoharbor.photos.work

import android.net.Uri
import com.geckoharbor.photos.data.BackupDb
import com.geckoharbor.photos.media.MediaScanner
import com.geckoharbor.photos.net.NasApi
import com.geckoharbor.photos.net.NasError
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest

/**
 * Uploads one photo or video: its SHA-256 first (from the original bytes), then the NAS either has it already (the
 * same content, from any phone) or it is sent in pieces from where the NAS is (an interrupted upload continues), and
 * finally the NAS checks the SHA-256 and links it into place. Only when the NAS answers "done" with the same SHA-256
 * is the photo marked as backed up.
 */
class Uploader(private val scanner: MediaScanner, private val db: BackupDb, private val api: NasApi,
               private val allowWithoutLocation: Boolean = false,
               private val onProgress: (name: String, sent: Long, size: Long) -> Unit) {

    /** Thrown for problems that stop the whole backup (not paired any more, NAS full, no folder): not one photo's fault. */
    class Stop(message: String, val unpaired: Boolean = false) : IOException(message)

    fun upload(item: BackupDb.Item): String {
        val uri = Uri.parse(item.uri)
        // the original with its location, or stop (LocationAccessDenied) before anything is sent; the SHA-256 is of
        // exactly the bytes sent, and the NAS checks it before the photo counts as backed up
        val noLocation = scanner.withoutLocation(uri, allowWithoutLocation)
        val (hash, size) = item.sha256?.takeIf { item.uploadId != null }?.let { it to item.size } ?: hashOf(uri)
        val companionOf = item.companionOf?.let { db.ownerPath(it) ?: throw IOException("waiting for its photo") }
        val taken = scanner.captureTime(item)
        val start = try {
            api.create(item.name, size, hash, item.modifiedMs, taken.local, taken.offset, taken.source, companionOf)
        } catch (e: NasError) {
            throw stopOr(e)
        }
        if (start.optString("status") == "exists") {
            if (noLocation) db.markWithoutLocation(item.id)
            db.mark(item.id, "done", start.getString("path"))
            return start.getString("path")
        }
        val id = start.getString("id")
        var offset = start.getLong("offset")
        db.progress(item.id, id, offset, hash)
        var tries = 0
        while (offset < size) {
            scanner.open(uri, allowWithoutLocation).use { input ->
                skipFully(input, offset)
                while (offset < size) {
                    val n = minOf(NasApi.CHUNK.toLong(), size - offset).toInt()
                    val got = try {
                        api.put(id, offset, input, n)
                    } catch (e: NasError) {
                        throw stopOr(e)
                    }
                    if (got != offset + n) {                // the NAS is somewhere else: start reading from there
                        if (++tries > 3) throw IOException("The NAS and the phone disagree about how much was sent")
                        offset = got
                        db.progress(item.id, id, offset, hash)
                        return@use
                    }
                    offset = got
                    db.progress(item.id, id, offset, hash)
                    onProgress(item.name, offset, size)
                }
            }
        }
        val done = try {
            api.finish(id)
        } catch (e: NasError) {
            if (e.status == 422) db.progress(item.id, null, 0, null)    // damaged on the way: sent again from the start
            throw stopOr(e)
        }
        if (done.optString("status") != "done" || done.optString("sha256") != hash)
            throw IOException("The NAS didn't confirm the file")
        if (noLocation) db.markWithoutLocation(item.id)
        db.mark(item.id, "done", done.getString("path"))
        return done.getString("path")
    }

    private fun stopOr(e: NasError): IOException = when (e.status) {
        401 -> Stop(e.message ?: "Not paired", unpaired = true)
        507, 409 -> if (e.body?.has("offset") == true) e else Stop(e.message ?: "The NAS can't take photos now")
        else -> e
    }

    private fun hashOf(uri: Uri): Pair<String, Long> {
        val md = MessageDigest.getInstance("SHA-256")
        var size = 0L
        scanner.open(uri, allowWithoutLocation).use { s ->
            val buf = ByteArray(1 shl 20)
            while (true) {
                val n = s.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
                size += n
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) } to size
    }

    private fun skipFully(input: InputStream, n: Long) {
        var left = n
        val buf = ByteArray(1 shl 16)
        while (left > 0) {
            val s = input.skip(left)
            if (s > 0) { left -= s; continue }
            val r = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
            if (r < 0) throw IOException("The photo is shorter than before; it changed on the phone")
            left -= r
        }
    }
}
