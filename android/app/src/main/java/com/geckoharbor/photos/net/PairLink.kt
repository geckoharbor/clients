package com.geckoharbor.photos.net

import java.net.URI
import java.net.URLDecoder

/**
 * The pairing link in the QR code the NAS shows (GeckoHarbor → Phone Connect → Pair a phone):
 * geckoharbor-photos://pair?u=https://192.168.1.20:8743&c=K7QM-2X9D&f=<SHA-256 of the certificate>&n=<NAS name>
 */
data class PairLink(val url: String, val code: String, val fingerprint: String?, val name: String?) {
    companion object {
        private val CODE = Regex("^[A-Za-z0-9]{4}-?[A-Za-z0-9]{4}$")
        private val FP = Regex("^[0-9a-f]{64}$")

        fun parse(text: String?): PairLink? {
            var t = text?.trim() ?: return null
            // the QR code holds Android's intent link (so a phone camera opens the app through Chrome):
            // intent://pair?u=…&c=…#Intent;scheme=geckoharbor-photos;…;end. The app's own link works too.
            if (t.startsWith("intent://pair?") && t.contains("#Intent;") && t.contains(";scheme=geckoharbor-photos;"))
                t = "geckoharbor-photos://pair?" + t.substringAfter("intent://pair?").substringBefore("#Intent;")
            // the QR code's web address (opens the app as an App Link): https://geckoharbor.com/portal/pair.html#u=…&c=…
            // (and /pair#…, the address of RC6's codes)
            if (listOf("https://geckoharbor.com/portal/pair.html#", "https://geckoharbor.com/pair#", "https://geckoharbor.com/pair/#").any { t.startsWith(it) })
                t = "geckoharbor-photos://pair?" + t.substringAfter('#')
            if (!t.startsWith("geckoharbor-photos://pair")) return null
            val query = t.substringAfter('?', "")
            val q = query.split('&').filter { '=' in it }.associate {
                val (k, v) = it.split('=', limit = 2)
                k to URLDecoder.decode(v, "UTF-8")
            }
            val url = normalizeUrl(q["u"]) ?: return null
            val code = q["c"]?.takeIf { CODE.matches(it) } ?: return null
            val fp = q["f"]?.lowercase()?.takeIf { FP.matches(it) }
            return PairLink(url, code, fp, q["n"]?.take(60))
        }

        /** https://host[:port] (the Phone Connect service, port 8743 unless given); null when it isn't an https address. */
        fun normalizeUrl(text: String?): String? {
            var t = text?.trim()?.trimEnd('/') ?: return null
            if (t.isEmpty()) return null
            if (!t.contains("://")) t = "https://$t"
            val u = try {
                URI(t)
            } catch (e: Exception) {
                return null
            }
            if (u.scheme != "https" || u.host.isNullOrBlank() || (u.path ?: "").isNotEmpty() && u.path != "/") return null
            val port = if (u.port > 0) u.port else 8743
            if (port > 65535) return null
            val host = if (u.host.contains(':') && !u.host.startsWith("[")) "[${u.host}]" else u.host
            return "https://$host:$port"
        }
    }
}

/** A certificate fingerprint as people compare it: groups of four hex digits. */
fun groupFingerprint(fp: String): String = fp.chunked(4).joinToString(" ")
