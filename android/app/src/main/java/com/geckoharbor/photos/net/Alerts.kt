package com.geckoharbor.photos.net

import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * NAS alerts (Health: a failing disk, a degraded pool, a failed backup) through the GeckoHarbor portal.
 *
 * The NAS gave this phone a random 32-byte key when it paired (or in /v1/status). Everything comes from that key with
 * HMAC-SHA256, exactly as on the NAS (addons/photobackup/backend.py):
 *   mailbox = hex(HMAC(key, "geckoharbor-alerts box"))[:32], read = base64url(HMAC(key, "geckoharbor-alerts read")),
 *   enc/mac = HMAC(key, "geckoharbor-alerts enc" / "... mac").
 * A message is 0x01 | nonce (16) | ciphertext | tag (32), base64url; the tag is checked before anything is decrypted.
 * The portal only stores the messages: it can't read them or make ones this phone accepts.
 */
class AlertKey(key: String) {
    private val k = b64d(key)
    private fun h(label: String) = hmac(k, "geckoharbor-alerts $label".toByteArray())
    val box: String = h("box").joinToString("") { "%02x".format(it) }.take(32)
    val read: String = b64e(h("read"))
    private val enc = h("enc")
    private val mac = h("mac")

    /** The alert's JSON, or null when it isn't one this key made (tampered with, or for another phone). */
    fun open(blob: String): JSONObject? {
        val raw = try { b64d(blob) } catch (e: IllegalArgumentException) { return null }
        if (raw.size < 49 || raw[0] != 1.toByte()) return null
        val nonce = raw.copyOfRange(1, 17)
        val ct = raw.copyOfRange(17, raw.size - 32)
        val tag = raw.copyOfRange(raw.size - 32, raw.size)
        if (!MessageDigest.isEqual(tag, hmac(mac, raw.copyOfRange(0, raw.size - 32)))) return null
        val pt = ByteArray(ct.size)
        var i = 0
        while (i * 32 < ct.size) {
            val block = hmac(enc, nonce + byteArrayOf((i ushr 24).toByte(), (i ushr 16).toByte(), (i ushr 8).toByte(), i.toByte()))
            for (j in 0 until minOf(32, ct.size - i * 32)) pt[i * 32 + j] = (ct[i * 32 + j].toInt() xor block[j].toInt()).toByte()
            i++
        }
        return try { JSONObject(String(pt, Charsets.UTF_8)) } catch (e: Exception) { null }
    }

    companion object {
        fun hmac(key: ByteArray, data: ByteArray): ByteArray =
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)
        fun b64d(s: String): ByteArray = Base64.getUrlDecoder().decode(s)
        fun b64e(b: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(b)
    }
}

data class Alert(val id: Long, val level: String, val title: String, val detail: String, val nas: String, val time: Long)

/** The portal's mailbox for this phone: HTTPS with the phone's normal certificate checks. */
object AlertRelay {
    /**
     * Alerts after [after] (the last one shown; the portal deletes up to it). Messages that don't open with the key are
     * skipped. Throws [NasError] with status 404 when the NAS hasn't set up the mailbox yet (no alert sent so far).
     */
    fun fetch(relay: String, key: AlertKey, after: Long): List<Alert> {
        val c = URL("$relay/api/phone/alerts").openConnection() as HttpURLConnection
        c.connectTimeout = 15000; c.readTimeout = 20000
        c.requestMethod = "POST"; c.doOutput = true
        c.setRequestProperty("Content-Type", "application/json")
        c.outputStream.use { it.write(JSONObject().put("box", key.box).put("read", key.read).put("after", after).toString().toByteArray()) }
        val code = c.responseCode
        val text = (if (code < 400) c.inputStream else c.errorStream)?.use { it.readBytes().toString(Charsets.UTF_8) } ?: ""
        if (code != 200) throw NasError(code, try { JSONObject(text).optString("error") } catch (e: Exception) { "" }.ifBlank { "The portal answered $code" })
        val arr = try { JSONObject(text).getJSONArray("messages") } catch (e: Exception) { throw IOException("Unexpected answer from the portal") }
        return (0 until arr.length()).mapNotNull { i ->
            val m = arr.getJSONObject(i)
            val a = key.open(m.getString("blob")) ?: return@mapNotNull Alert(m.getLong("id"), "skip", "", "", "", 0)
            Alert(m.getLong("id"), a.optString("level", "warn"), a.optString("title"), a.optString("detail"), a.optString("nas"), a.optLong("t"))
        }
    }
}
