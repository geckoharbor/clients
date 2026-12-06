package com.geckoharbor.photos.media

import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * When a photo was taken, as the NAS names it: the local date and time where it was taken (folders 2026/11/16 and
 * the name 2026-11-16_14-32-05_…), the time zone offset when the photo recorded one, and where the time came from.
 *
 * Order: the photo's own capture time (EXIF DateTimeOriginal, with OffsetTimeOriginal when present: the time is kept
 * in the zone it was taken in, never moved to the phone's zone), a video's recorded date, Android's media date
 * (DATE_TAKEN), then the file's modification time. Times without a recorded zone are shown in the phone's zone.
 */
data class Taken(val local: String, val offset: String?, val source: String)

object CaptureTime {
    private val EXIF = DateTimeFormatter.ofPattern("yyyy:MM:dd HH:mm:ss")
    private val OUT = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss")
    private val OFFSET = Regex("^[+-]\\d{2}:\\d{2}$")
    private val VIDEO = Regex("^(\\d{4})(\\d{2})(\\d{2})T(\\d{2})(\\d{2})(\\d{2})(?:\\.\\d+)?(Z|[+-]\\d{4})?$")

    /** EXIF DateTimeOriginal ("2026:11:16 14:32:05") with OffsetTimeOriginal ("+01:00"), or null when missing or invalid. */
    fun fromExif(dateTimeOriginal: String?, offsetTimeOriginal: String?): Taken? {
        val dt = dateTimeOriginal?.trim()?.take(19) ?: return null
        if (dt.startsWith("0000") || dt.isBlank()) return null
        val local = try {
            LocalDateTime.parse(dt, EXIF)
        } catch (e: Exception) {
            return null
        }
        if (local.year < 1900 || local.year > 2200) return null
        val off = offsetTimeOriginal?.trim()?.takeIf { OFFSET.matches(it) }
        return Taken(local.format(OUT), off, "exif")
    }

    /**
     * A video's recorded date (MediaMetadataRetriever METADATA_KEY_DATE, "20261116T133205.000Z": UTC). Videos record
     * no zone of their own, so it is shown in [zone] (the phone's), with that offset.
     */
    fun fromVideo(date: String?, zone: ZoneId): Taken? {
        val m = VIDEO.matchEntire(date?.trim() ?: return null) ?: return null
        val (y, mo, d, h, mi, s) = m.destructured
        if (y.toInt() < 1971) return null           // 1904/1970: cameras without a clock
        val utc = try {
            LocalDateTime.of(y.toInt(), mo.toInt(), d.toInt(), h.toInt(), mi.toInt(), s.toInt())
        } catch (e: Exception) {
            return null
        }
        val z = m.groupValues[7]
        val offset = if (z.isEmpty() || z == "Z") ZoneOffset.UTC else ZoneOffset.of(z.substring(0, 3) + ":" + z.substring(3))
        return inZone(utc.toInstant(offset), zone, "video")
    }

    /** Android's DATE_TAKEN (milliseconds since 1970, UTC) in the phone's zone. */
    fun fromMediaStore(dateTakenMs: Long?, zone: ZoneId): Taken? {
        if (dateTakenMs == null || dateTakenMs <= 0) return null
        return inZone(Instant.ofEpochMilli(dateTakenMs), zone, "mediastore")
    }

    /** The file's modification time (milliseconds since 1970) in the phone's zone. */
    fun fromModified(modifiedMs: Long, zone: ZoneId): Taken = inZone(Instant.ofEpochMilli(maxOf(0L, modifiedMs)), zone, "mtime")

    private fun inZone(i: Instant, zone: ZoneId, source: String): Taken {
        val zdt = i.atZone(zone)
        return Taken(zdt.toLocalDateTime().format(OUT), zdt.offset.id.let { if (it == "Z") "+00:00" else it }, source)
    }

    /** The first time that is known, in the order above. */
    fun best(exif: Taken?, video: Taken?, mediaStore: Taken?, modified: Taken): Taken = exif ?: video ?: mediaStore ?: modified

    /** The name the NAS gives a file (the NAS builds it itself; shown in the app before uploading). */
    fun plannedPath(t: Taken, originalName: String): String {
        val (date, time) = t.local.split("T")
        val (y, mo, d) = date.split("-")
        return "$y/$mo/$d/${date}_${time.replace(':', '-')}_$originalName"
    }
}
