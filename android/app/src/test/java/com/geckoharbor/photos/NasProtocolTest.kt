package com.geckoharbor.photos

import com.geckoharbor.photos.net.NasApi
import com.geckoharbor.photos.net.NasError
import com.geckoharbor.photos.net.sha256Hex
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import javax.net.ssl.SSLException

/**
 * The app's client (NasApi, with the pinned certificate) against the NAS's real upload service (addons/photobackup/
 * server.py) over HTTPS on this computer: probe, pairing, an upload in pieces, the NAS's checks, duplicates, and a
 * wrong certificate refused. Skipped where python3 or openssl isn't installed.
 */
class NasProtocolTest {
    companion object {
        private lateinit var dir: File
        private var proc: Process? = null
        private var port = 0
        private lateinit var fp: String
        private lateinit var url: String

        private fun has(cmd: String) = System.getenv("PATH")!!.split(':').any { File(it, cmd).canExecute() }

        @BeforeClass @JvmStatic fun start() {
            val server = File("../../../addons/photobackup/server.py").canonicalFile
            assumeTrue(server.exists() && has("python3") && has("openssl"))
            dir = Files.createTempDirectory("gh-proto").toFile()
            val data = File(dir, "data").apply { mkdirs() }
            File(data, "tls").mkdirs()
            val share = File(dir, "Photos").apply { mkdirs() }
            ProcessBuilder("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2",
                "-subj", "/CN=test", "-keyout", "$data/tls/key.pem", "-out", "$data/tls/cert.pem").redirectErrorStream(true).start().waitFor()
            File(data, "config.json").writeText(JSONObject().put("nas_name", "Test NAS").put("default", "Photos").put("reserve_bytes", 1000)
                .put("account", "owner@example.test")
                .put("shares", org.json.JSONArray().put(JSONObject().put("name", "Photos").put("mount", share.path))).toString())
            File(data, "admin.key").writeText("adminsecret")
            port = ServerSocket(0).use { it.localPort }
            proc = ProcessBuilder("python3", server.path).apply {
                environment()["PHOTOS_DATA"] = data.path
                environment()["PHOTOS_PORT"] = port.toString()
                redirectErrorStream(true)
                redirectOutput(File(dir, "server.log"))
            }.start()
            repeat(100) { try { Socket("127.0.0.1", port).close(); return@repeat } catch (e: Exception) { Thread.sleep(100) } }
            val cert = CertificateFactory.getInstance("X.509").generateCertificate(File(data, "tls/cert.pem").inputStream()) as X509Certificate
            fp = sha256Hex(cert.encoded)
            url = "https://127.0.0.1:$port"
        }

        @AfterClass @JvmStatic fun stop() {
            proc?.destroy()
            if (::dir.isInitialized) dir.deleteRecursively()
        }
    }

    private fun pairCode(): String {
        val c = java.net.URL("$url/admin/pair-code").openConnection() as javax.net.ssl.HttpsURLConnection
        c.sslSocketFactory = javax.net.ssl.SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(com.geckoharbor.photos.net.PinnedTrust(fp)), null)
        }.socketFactory
        c.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        c.requestMethod = "POST"; c.doOutput = true
        c.setRequestProperty("X-Admin-Key", "adminsecret")
        c.outputStream.use { it.write("{}".toByteArray()) }
        return JSONObject(c.inputStream.readBytes().decodeToString()).getString("code")
    }

    @Test fun pairUploadVerifyAndDuplicates() {
        val (name, seen) = NasApi.probe(url)
        assertEquals("Test NAS", name)
        assertEquals("the fingerprint the person compares is the server's", fp, seen)

        val p = NasApi(url, fp).pair(pairCode(), "Pixel 9")
        val api = NasApi(url, fp, p.getString("token"))
        assertEquals("Photos", api.status().getString("share"))

        val bytes = ByteArray(20 * 1024 * 1024 + 123) { (it * 31 % 251).toByte() }      // more than two pieces
        val hash = sha256Hex(bytes)
        val start = api.create("IMG_1234.jpg", bytes.size.toLong(), hash, 1763300000123, "2026-11-16T14:32:05", "+01:00", "exif", null)
        assertEquals("open", start.getString("status"))
        val id = start.getString("id")
        var off = 0L
        val input = ByteArrayInputStream(bytes)
        while (off < bytes.size) {
            val n = minOf(NasApi.CHUNK.toLong(), bytes.size - off).toInt()
            off = api.put(id, off, input, n)
        }
        val done = api.finish(id)
        assertEquals("done", done.getString("status"))
        assertEquals(hash, done.getString("sha256"))
        assertEquals("Pixel 9/2026/11/16/2026-11-16_14-32-05_IMG_1234.jpg", done.getString("path"))
        assertTrue(File(dir, "Photos/Pixel 9/2026/11/16/2026-11-16_14-32-05_IMG_1234.jpg").readBytes().contentEquals(bytes))

        val again = api.create("IMG_1234.jpg", bytes.size.toLong(), hash, null, "2026-11-16T14:32:05", null, "exif", null)
        assertEquals("exists", again.getString("status"))
        assertEquals(mapOf(hash to done.getString("path")), api.check(listOf(hash, "0".repeat(64))))
    }

    @Test fun wrongOffsetTellsWhereToContinue() {
        val api = NasApi(url, fp, NasApi(url, fp).pair(pairCode(), "Phone").getString("token"))
        val bytes = ByteArray(1000) { it.toByte() }
        val id = api.create("b.jpg", 1000, sha256Hex(bytes), null, "2026-01-01T00:00:00", null, "mtime", null).getString("id")
        assertEquals(400L, api.put(id, 0, ByteArrayInputStream(bytes, 0, 400), 400))
        assertEquals("the NAS answers with its offset", 400L, api.put(id, 100, ByteArrayInputStream(bytes, 100, 50), 50))
        assertEquals(1000L, api.put(id, 400, ByteArrayInputStream(bytes, 400, 600), 600))
        assertEquals("done", api.finish(id).getString("status"))
    }

    @Test(expected = SSLException::class) fun anotherCertificateIsRefused() {
        NasApi(url, "0".repeat(64)).status()
    }

    @Test fun noTokenNoAccess() {
        try {
            NasApi(url, fp, "made-up").status()
            throw AssertionError("accepted")
        } catch (e: NasError) {
            assertEquals(401, e.status)
        }
    }
}
