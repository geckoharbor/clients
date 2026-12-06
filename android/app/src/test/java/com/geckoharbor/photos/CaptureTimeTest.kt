package com.geckoharbor.photos

import com.geckoharbor.photos.media.CaptureTime
import com.geckoharbor.photos.media.Taken
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.ZoneId

class CaptureTimeTest {
    private val berlin = ZoneId.of("Europe/Berlin")
    private val tokyo = ZoneId.of("Asia/Tokyo")

    @Test fun exifKeepsTheTimeAndZoneItWasTakenIn() {
        // taken in New York at 14:32 local time; the phone is now in Berlin: the name keeps 14:32 and -05:00
        val t = CaptureTime.fromExif("2026:11:16 14:32:05", "-05:00")
        assertEquals(Taken("2026-11-16T14:32:05", "-05:00", "exif"), t)
        assertEquals("2026/11/16/2026-11-16_14-32-05_IMG_1234.jpg", CaptureTime.plannedPath(t!!, "IMG_1234.jpg"))
    }

    @Test fun exifWithoutZoneKeepsLocalTime() {
        assertEquals(Taken("2026-11-16T14:32:05", null, "exif"), CaptureTime.fromExif("2026:11:16 14:32:05", null))
        assertEquals(Taken("2026-11-16T14:32:05", null, "exif"), CaptureTime.fromExif("2026:11:16 14:32:05", "garbage"))
    }

    @Test fun invalidExifIsIgnored() {
        assertNull(CaptureTime.fromExif("0000:00:00 00:00:00", null))
        assertNull(CaptureTime.fromExif("    :  :     :  :  ", null))
        assertNull(CaptureTime.fromExif("2026:13:40 99:00:00", null))
        assertNull(CaptureTime.fromExif(null, null))
    }

    @Test fun videoDateIsUtcShownInThePhonesZone() {
        val t = CaptureTime.fromVideo("20261116T133205.000Z", berlin)
        assertEquals(Taken("2026-11-16T14:32:05", "+01:00", "video"), t)
        assertNull(CaptureTime.fromVideo("19040101T000000.000Z", berlin))      // no clock in the camera
        assertNull(CaptureTime.fromVideo("nonsense", berlin))
    }

    @Test fun mediaStoreAndModifiedTimeFallBack() {
        val ms = 1_763_300_000_000L       // 2025-11-16T13:33:20Z
        assertEquals(Taken("2025-11-16T22:33:20", "+09:00", "mediastore"), CaptureTime.fromMediaStore(ms, tokyo))
        assertNull(CaptureTime.fromMediaStore(0, tokyo))
        assertEquals("mtime", CaptureTime.fromModified(ms, tokyo).source)
    }

    @Test fun orderIsExifThenVideoThenMediaStoreThenModified() {
        val exif = CaptureTime.fromExif("2026:11:16 14:32:05", null)
        val ms = CaptureTime.fromMediaStore(1_763_300_000_000L, berlin)
        val mod = CaptureTime.fromModified(1_700_000_000_000L, berlin)
        assertEquals("exif", CaptureTime.best(exif, null, ms, mod).source)
        assertEquals("mediastore", CaptureTime.best(null, null, ms, mod).source)
        assertEquals("mtime", CaptureTime.best(null, null, null, mod).source)
    }
}
