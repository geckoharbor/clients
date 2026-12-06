package com.geckoharbor.photos

import com.geckoharbor.photos.net.AlertKey
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The same bytes as the NAS (tests/test_phone_alerts.py): key 00..1f, nonce aa*16. */
class AlertKeyTest {
    private val key = AlertKey.b64e(ByteArray(32) { it.toByte() })
    private val blob = "AaqqqqqqqqqqqqqqqqqqqqpyZzi4v87-ffz-CwGu0lPGk3yP-pagDjHr5ZTTOOWlQ7ve2f8dFrYx5RLDvTboPrxuZ5wQQ9fE4fBr5cjZDBhF6U4M4BvFzK79CQT9rQ"

    @Test fun derivesLikeTheNas() {
        val k = AlertKey(key)
        assertEquals("228decd57c2ac99430abc9b43cb6b85e", k.box)
        assertEquals("WXHSlm3MIbzaAxj6Ed7BlKD5U-vfqexloLIDM4_sAqU", k.read)
    }

    @Test fun opensTheNasMessage() {
        val m = AlertKey(key).open(blob)!!
        assertEquals("Disk sdb is failing", m.getString("title"))
        assertEquals("bad", m.getString("level"))
    }

    @Test fun refusesTamperingAndOtherKeys() {
        val raw = AlertKey.b64d(blob); raw[20] = (raw[20].toInt() xor 1).toByte()
        assertNull(AlertKey(key).open(AlertKey.b64e(raw)))
        assertNull(AlertKey(AlertKey.b64e(ByteArray(32) { 7 })).open(blob))
        assertNull(AlertKey(key).open("not base64 !"))
    }
}
