package com.geckoharbor.photos.net

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.X509TrustManager

/** Something the NAS refused, with its message (shown to the person) and HTTP status. */
class NasError(val status: Int, message: String, val body: JSONObject? = null) : IOException(message)

fun sha256Hex(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

/**
 * Trusts exactly one certificate: the NAS's Phone Connect certificate, by its SHA-256 fingerprint, pinned when the
 * phone paired. Nothing else is accepted, also not certificates from public authorities, so nobody on the network
 * can pose as the NAS. With the certificate pinned, the host name doesn't matter (the NAS's address can change).
 */
class PinnedTrust(private val fingerprint: String) : X509TrustManager {
    override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = throw CertificateException("not used")
    override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
        val got = chain.firstOrNull()?.let { sha256Hex(it.encoded) }
        if (got == null || !MessageDigest.isEqual(got.toByteArray(), fingerprint.toByteArray()))
            throw CertificateException("This isn't your NAS's certificate (it changed, or someone is in between). Pair again if you renewed it.")
    }
    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

/** Only for the first look before pairing: takes the certificate the server shows, so the person can compare its fingerprint. */
private class CapturingTrust : X509TrustManager {
    var seen: X509Certificate? = null
    override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = throw CertificateException("not used")
    override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) { seen = chain.firstOrNull() }
    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

private fun factory(tm: X509TrustManager): SSLSocketFactory =
    SSLContext.getInstance("TLS").apply { init(null, arrayOf(tm), SecureRandom()) }.socketFactory

private val ANY_HOST = HostnameVerifier { _, _ -> true }     // safe only together with the pinned certificate

class NasApi(private val baseUrl: String, fingerprint: String, private val token: String? = null) {
    private val socketFactory = factory(PinnedTrust(fingerprint))

    companion object {
        const val CHUNK = 8 shl 20

        /** The NAS's name and its certificate fingerprint, before pairing (no secret is sent). */
        fun probe(baseUrl: String): Pair<String, String> {
            val trust = CapturingTrust()
            val c = (URL("$baseUrl/v1/info").openConnection() as HttpsURLConnection).apply {
                sslSocketFactory = factory(trust)
                hostnameVerifier = ANY_HOST
                connectTimeout = 10000
                readTimeout = 15000
            }
            try {
                val body = c.inputStream.use { it.readBytes() }.decodeToString()
                val j = JSONObject(body)
                if (j.optString("service") != "geckoharbor-photos") throw NasError(0, "That address isn't a GeckoHarbor Phone Connect service")
                val cert = trust.seen ?: throw NasError(0, "The NAS didn't show a certificate")
                return j.optString("name", "GeckoHarbor NAS") to sha256Hex(cert.encoded)
            } finally {
                c.disconnect()
            }
        }
    }

    private fun open(path: String, method: String): HttpsURLConnection =
        (URL(baseUrl + path).openConnection() as HttpsURLConnection).apply {
            sslSocketFactory = socketFactory
            hostnameVerifier = ANY_HOST
            requestMethod = method
            connectTimeout = 15000
            readTimeout = 120000
            useCaches = false
            token?.let { setRequestProperty("Authorization", "Bearer $it") }
        }

    private fun read(c: HttpURLConnection): JSONObject {
        val code = c.responseCode
        val stream = if (code >= 400) c.errorStream else c.inputStream
        val text = stream?.use { it.readBytes() }?.decodeToString() ?: ""
        val j = try { if (text.isBlank()) JSONObject() else JSONObject(text) } catch (e: Exception) { JSONObject() }
        if (code >= 400) throw NasError(code, j.optString("error").ifBlank { "The NAS answered $code" }, j)
        return j
    }

    fun call(method: String, path: String, body: JSONObject? = null): JSONObject {
        val c = open(path, method)
        try {
            if (body != null) {
                val bytes = body.toString().toByteArray()
                c.doOutput = true
                c.setRequestProperty("Content-Type", "application/json")
                c.setFixedLengthStreamingMode(bytes.size)
                c.outputStream.use { it.write(bytes) }
            }
            return read(c)
        } finally {
            c.disconnect()
        }
    }

    fun pair(code: String, deviceName: String) = call("POST", "/v1/pair", JSONObject().put("code", code).put("device_name", deviceName))
    fun status() = call("GET", "/v1/status")
    fun setShare(name: String) = call("POST", "/v1/share", JSONObject().put("share", name))

    fun check(hashes: List<String>): Map<String, String> {
        val items = JSONArray().apply { hashes.forEach { put(JSONObject().put("sha256", it)) } }
        val have = call("POST", "/v1/check", JSONObject().put("items", items)).optJSONObject("have") ?: return emptyMap()
        return have.keys().asSequence().associateWith { have.getString(it) }
    }

    /** Starts (or continues) an upload. Returns the NAS's answer: status "exists" (with path) or "open" (with id and offset). */
    fun create(name: String, size: Long, sha256: String, mtimeMs: Long?, takenLocal: String, takenOffset: String?, source: String,
               companionOf: String?): JSONObject {
        val taken = JSONObject().put("local", takenLocal).put("offset", takenOffset ?: JSONObject.NULL).put("source", source)
        val b = JSONObject().put("name", name).put("size", size).put("sha256", sha256).put("taken", taken)
        mtimeMs?.let { b.put("mtime_ms", it) }
        companionOf?.let { b.put("companion_of", it) }
        return call("POST", "/v1/uploads", b)
    }

    /** Sends [length] bytes from [input] at [offset]. Returns the NAS's offset afterwards. */
    fun put(id: String, offset: Long, input: InputStream, length: Int): Long {
        val c = open("/v1/uploads/$id", "PUT")
        try {
            c.doOutput = true
            c.setRequestProperty("Upload-Offset", offset.toString())
            c.setRequestProperty("Content-Type", "application/octet-stream")
            c.setFixedLengthStreamingMode(length)
            c.outputStream.use { out ->
                val buf = ByteArray(256 * 1024)
                var left = length
                while (left > 0) {
                    val n = input.read(buf, 0, minOf(buf.size, left))
                    if (n < 0) throw IOException("The photo became shorter while it was being sent")
                    out.write(buf, 0, n)
                    left -= n
                }
            }
            return read(c).getLong("offset")
        } catch (e: NasError) {
            if (e.status == 409 && e.body?.has("offset") == true) return e.body.getLong("offset")
            throw e
        } finally {
            c.disconnect()
        }
    }

    fun offset(id: String): Long = call("GET", "/v1/uploads/$id").getLong("offset")
    fun finish(id: String) = call("POST", "/v1/uploads/$id/finish", JSONObject())
}
