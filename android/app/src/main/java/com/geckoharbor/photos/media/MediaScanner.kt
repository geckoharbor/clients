package com.geckoharbor.photos.media

import android.content.ContentUris
import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.exifinterface.media.ExifInterface
import com.geckoharbor.photos.data.BackupDb
import java.io.InputStream
import java.time.ZoneId

/** The phone's photos and videos, read through MediaStore (no broad storage access needed). */
class MediaScanner(private val context: Context) {
    data class Album(val id: String, val name: String, val count: Int, val camera: Boolean)

    private val images = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
    private val videos = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)

    /** Albums with photos (and videos): the camera's first. */
    fun albums(includeVideos: Boolean): List<Album> {
        val map = LinkedHashMap<String, Triple<String, Int, String>>()
        for (base in listOfNotNull(images, if (includeVideos) videos else null)) {
            context.contentResolver.query(base, arrayOf(MediaStore.MediaColumns.BUCKET_ID, MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.RELATIVE_PATH), null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: continue
                    val old = map[id]
                    map[id] = Triple(c.getString(1) ?: "Photos", (old?.second ?: 0) + 1, c.getString(2) ?: "")
                }
            }
        }
        return map.map { (id, v) -> Album(id, v.first, v.second, v.third.startsWith("DCIM/Camera", ignoreCase = true)) }
            .sortedWith(compareByDescending<Album> { it.camera }.thenByDescending { it.count })
    }

    /** Adds the chosen albums' photos and videos to the queue (and links motion-photo videos to their photo). */
    fun scan(db: BackupDb, albums: Set<String>, includeVideos: Boolean): Int {
        if (albums.isEmpty()) return 0
        val found = ArrayList<Triple<Long, String, Companions.File>>()       // row id, album, file
        val present = HashSet<Long>()
        val sel = "${MediaStore.MediaColumns.BUCKET_ID} IN (${albums.joinToString(",") { "?" }}) AND ${MediaStore.MediaColumns.IS_PENDING}=0"
        for ((base, kind) in listOfNotNull(images to "image", if (includeVideos) videos to "video" else null)) {
            context.contentResolver.query(base, arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.BUCKET_ID), sel, albums.toTypedArray(), null)?.use { c ->
                while (c.moveToNext()) {
                    val mediaId = c.getLong(0)
                    val name = c.getString(1) ?: continue
                    val size = c.getLong(3)
                    if (size <= 0) continue
                    val uri = ContentUris.withAppendedId(base, mediaId).toString()
                    val taken = if (c.isNull(5)) null else c.getLong(5)
                    val row = db.upsert(mediaId, uri, c.getString(6), name, c.getString(2) ?: "$kind/*", size, c.getLong(4) * 1000, taken)
                    present += mediaId
                    found += Triple(row, c.getString(6), Companions.File(row.toString(), c.getString(6), name))
                }
            }
        }
        Companions.find(found.map { it.third }).forEach { (comp, owner) -> db.setCompanion(comp.toLong(), owner.toLong()) }
        db.forgetMissing(present, albums)
        return found.size
    }

    /** One photo or video picked by hand (any album). Returns its row id, or null when it isn't a MediaStore item. */
    fun addPicked(db: BackupDb, picked: Uri): Long? {
        val uri = try { MediaStore.getMediaUri(context, picked) ?: picked } catch (e: Exception) { picked }
        context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.BUCKET_ID), null, null, null)?.use { c ->
            if (!c.moveToFirst()) return null
            return db.upsert(c.getLong(0), uri.toString(), c.getString(6) ?: "picked", c.getString(1) ?: "photo",
                c.getString(2) ?: "image/*", c.getLong(3), c.getLong(4) * 1000, if (c.isNull(5)) null else c.getLong(5), manual = true)
        }
        return null
    }

    /** May GeckoHarbor read where photos were taken (GPS in EXIF, a video's location)? */
    fun hasLocationAccess(): Boolean =
        androidx.core.content.ContextCompat.checkSelfPermission(context, android.Manifest.permission.ACCESS_MEDIA_LOCATION) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED

    private fun isMediaStore(uri: Uri) = uri.scheme == "content" && uri.authority == MediaStore.AUTHORITY

    /** Would this file be opened without its location (the permission is missing and the person allowed that)? */
    fun withoutLocation(uri: Uri, allowWithoutLocation: Boolean): Boolean =
        LocationPolicy.decide(isMediaStore(uri), hasLocationAccess(), allowWithoutLocation) == LocationPolicy.Open.WITHOUT_LOCATION

    /**
     * The original file, byte for byte, with its location: GPS latitude, longitude, altitude, direction, GPS time,
     * camera details, orientation, color profile, all as recorded. With ACCESS_MEDIA_LOCATION granted,
     * setRequireOriginal stops Android from removing the location. Nothing is decoded, resized or re-encoded.
     * Without the permission it throws [LocationAccessDenied] instead of quietly giving the copy without location,
     * unless [allowWithoutLocation] (the person chose "Back up without location").
     */
    fun open(uri: Uri, allowWithoutLocation: Boolean = false): InputStream {
        val how = LocationPolicy.decide(isMediaStore(uri), hasLocationAccess(), allowWithoutLocation)
        val target = when (how) {
            LocationPolicy.Open.BLOCKED -> throw LocationAccessDenied()
            LocationPolicy.Open.ORIGINAL -> MediaStore.setRequireOriginal(uri)
            LocationPolicy.Open.AS_IS, LocationPolicy.Open.WITHOUT_LOCATION -> uri
        }
        return try {
            context.contentResolver.openInputStream(target) ?: throw java.io.FileNotFoundException(uri.toString())
        } catch (e: UnsupportedOperationException) {
            throw LocationAccessDenied()                  // "Caller must hold ACCESS_MEDIA_LOCATION": taken away meanwhile
        } catch (e: SecurityException) {
            if (how == LocationPolicy.Open.ORIGINAL) throw LocationAccessDenied() else throw e
        }
    }

    /** When it was taken: the photo's own capture time (and zone), a video's date, Android's date, or the file's date. */
    fun captureTime(item: BackupDb.Item, zone: ZoneId = ZoneId.systemDefault()): Taken {
        val uri = Uri.parse(item.uri)
        var exif: Taken? = null
        var video: Taken? = null
        if (item.mime.startsWith("video/")) {
            try {
                MediaMetadataRetriever().run {
                    try {
                        setDataSource(context, uri)
                        video = CaptureTime.fromVideo(extractMetadata(MediaMetadataRetriever.METADATA_KEY_DATE), zone)
                    } finally {
                        release()
                    }
                }
            } catch (e: Exception) { /* no date in the video */ }
        } else {
            try {
                open(uri, allowWithoutLocation = true).use { s ->   // only the date is read here
                    val e = ExifInterface(s)
                    exif = CaptureTime.fromExif(e.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL), e.getAttribute(ExifInterface.TAG_OFFSET_TIME_ORIGINAL))
                        ?: CaptureTime.fromExif(e.getAttribute(ExifInterface.TAG_DATETIME_DIGITIZED), e.getAttribute(ExifInterface.TAG_OFFSET_TIME_DIGITIZED))
                }
            } catch (e: Exception) { /* not a photo ExifInterface reads */ }
        }
        return CaptureTime.best(exif, video, CaptureTime.fromMediaStore(item.takenMs, zone), CaptureTime.fromModified(item.modifiedMs, zone))
    }

    companion object {
        /** The media permissions the app asks for on this Android version. */
        fun permissions(): Array<String> = buildList {
            if (Build.VERSION.SDK_INT >= 33) {
                add(android.Manifest.permission.READ_MEDIA_IMAGES)
                add(android.Manifest.permission.READ_MEDIA_VIDEO)
            } else add(android.Manifest.permission.READ_EXTERNAL_STORAGE)
            add(android.Manifest.permission.ACCESS_MEDIA_LOCATION)
        }.toTypedArray()
    }
}
