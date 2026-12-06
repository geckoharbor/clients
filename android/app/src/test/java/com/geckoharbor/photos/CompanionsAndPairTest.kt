package com.geckoharbor.photos

import com.geckoharbor.photos.media.Companions
import com.geckoharbor.photos.net.PairLink
import com.geckoharbor.photos.net.groupFingerprint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CompanionsAndPairTest {
    private fun f(key: String, name: String, album: String = "cam") = Companions.File(key, album, name)

    @Test fun liveVideoAndSidecarBelongToTheirPhoto() {
        val m = Companions.find(listOf(f("1", "IMG_1234.HEIC"), f("2", "IMG_1234.MOV"), f("3", "IMG_1234.xmp"),
            f("4", "IMG_9999.mp4"), f("5", "IMG_1234.MOV", album = "other")))
        assertEquals(mapOf("2" to "1", "3" to "1"), m)      // a lone video, or one in another album, is its own file
    }

    @Test fun rawAndJpegAreBothPhotos() {
        assertEquals(emptyMap<String, String>(), Companions.find(listOf(f("1", "IMG_1.DNG"), f("2", "IMG_1.JPG"))))
    }

    @Test fun embeddedMotionPhotosNeedNothing() {
        assertEquals(emptyMap<String, String>(), Companions.find(listOf(f("1", "PXL_20261116_143205123.MP.jpg"))))
    }

    @Test fun pairLinkFromTheQrCode() {
        val fp = "ab".repeat(32)
        val l = PairLink.parse("geckoharbor-photos://pair?u=https%3A%2F%2F192.168.1.20%3A8743&c=K7QM-2X9D&f=$fp&n=nas1")
        assertEquals(PairLink("https://192.168.1.20:8743", "K7QM-2X9D", fp, "nas1"), l)
        val intent = "intent://pair?u=https%3A%2F%2F192.168.1.20%3A8743&c=K7QM-2X9D&f=$fp&n=nas1#Intent;scheme=geckoharbor-photos;" +
            "package=com.geckoharbor.photos;S.browser_fallback_url=https%3A%2F%2Fgeckoharbor.com%2Fdocs%2F%23photo-backup;end"
        assertEquals(l, PairLink.parse(intent))
        assertNull(PairLink.parse("intent://pair?u=https%3A%2F%2Fx&c=K7QM-2X9D#Intent;scheme=https;end"))
        assertEquals(l, PairLink.parse("https://geckoharbor.com/pair#u=https%3A%2F%2F192.168.1.20%3A8743&c=K7QM-2X9D&f=$fp&n=nas1"))
        assertEquals(l, PairLink.parse("https://geckoharbor.com/portal/pair.html#u=https%3A%2F%2F192.168.1.20%3A8743&c=K7QM-2X9D&f=$fp&n=nas1"))
        assertNull(PairLink.parse("https://evil.example/pair#u=https%3A%2F%2F192.168.1.20%3A8743&c=K7QM-2X9D"))
        assertNull(PairLink.parse("https://evil.example/pair?u=x"))
        assertNull(PairLink.parse("geckoharbor-photos://pair?u=http%3A%2F%2F192.168.1.20&c=K7QM-2X9D"))   // not https
        assertNull(PairLink.parse("geckoharbor-photos://pair?u=https%3A%2F%2Fnas&c=bad"))
    }

    @Test fun addressesTypedByHand() {
        assertEquals("https://192.168.1.20:8743", PairLink.normalizeUrl("192.168.1.20"))
        assertEquals("https://nas.local:9000", PairLink.normalizeUrl("https://nas.local:9000/"))
        assertNull(PairLink.normalizeUrl("http://192.168.1.20"))
        assertNull(PairLink.normalizeUrl("https://nas/some/path"))
        assertNull(PairLink.normalizeUrl(""))
        assertEquals("abcd abcd", groupFingerprint("abcdabcd"))
    }
}
