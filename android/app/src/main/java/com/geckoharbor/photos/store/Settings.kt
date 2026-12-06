package com.geckoharbor.photos.store

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The pairing (NAS address, its certificate fingerprint, the token) and the backup settings.
 * The token is encrypted with an AES-256-GCM key in the Android Keystore: the key can't be read out of the phone
 * (hardware-backed where the phone has it) and isn't part of any backup, so a copy of the app's files is useless.
 */
class Settings(context: Context) {
    private val prefs: SharedPreferences = context.getSharedPreferences("geckoharbor", Context.MODE_PRIVATE)

    var url: String?
        get() = prefs.getString("url", null)
        set(v) = prefs.edit().putString("url", v).apply()
    var fingerprint: String?
        get() = prefs.getString("fingerprint", null)
        set(v) = prefs.edit().putString("fingerprint", v).apply()
    var nasName: String?
        get() = prefs.getString("nas_name", null)
        set(v) = prefs.edit().putString("nas_name", v).apply()
    var deviceId: String?
        get() = prefs.getString("device_id", null)
        set(v) = prefs.edit().putString("device_id", v).apply()
    var share: String?
        get() = prefs.getString("share", null)
        set(v) = prefs.edit().putString("share", v).apply()
    /** The phone's own folder in the shared folder (given by the NAS when it paired: "Pixel 9", "Phone 1"). */
    var folder: String?
        get() = prefs.getString("folder", null)
        set(v) = prefs.edit().putString("folder", v).apply()
    var shares: List<String>
        get() = prefs.getString("shares", "")!!.split('\n').filter { it.isNotBlank() }
        set(v) = prefs.edit().putString("shares", v.joinToString("\n")).apply()

    /** Albums (MediaStore bucket IDs) to back up automatically. */
    var albums: Set<String>
        get() = prefs.getStringSet("albums", emptySet())!!.toSet()
        set(v) = prefs.edit().putStringSet("albums", v).apply()
    var albumsChosen: Boolean
        get() = prefs.getBoolean("albums_chosen", false)
        set(v) = prefs.edit().putBoolean("albums_chosen", v).apply()
    var autoBackup: Boolean
        get() = prefs.getBoolean("auto", true)
        set(v) = prefs.edit().putBoolean("auto", v).apply()
    /** Upload over mobile data too (off: Wi-Fi and other unmetered networks only). */
    var useCellular: Boolean
        get() = prefs.getBoolean("cellular", false)
        set(v) = prefs.edit().putBoolean("cellular", v).apply()
    var chargingOnly: Boolean
        get() = prefs.getBoolean("charging", false)
        set(v) = prefs.edit().putBoolean("charging", v).apply()
    var includeVideos: Boolean
        get() = prefs.getBoolean("videos", true)
        set(v) = prefs.edit().putBoolean("videos", v).apply()
    /** Back up photos without their location when Android won't give it (the person's explicit choice; off by default). */
    var allowWithoutLocation: Boolean
        get() = prefs.getBoolean("without_location", false)
        set(v) = prefs.edit().putBoolean("without_location", v).apply()
    /** The location permission was asked for once (after "Don't allow" twice, Android's settings page is the way). */
    var askedLocation: Boolean
        get() = prefs.getBoolean("asked_location", false)
        set(v) = prefs.edit().putBoolean("asked_location", v).apply()
    var lastSuccess: Long
        get() = prefs.getLong("last_success", 0)
        set(v) = prefs.edit().putLong("last_success", v).apply()
    var lastError: String?
        get() = prefs.getString("last_error", null)
        set(v) = prefs.edit().putString("last_error", v).apply()

    /** NAS alerts: on unless turned off; the relay (the portal) and the last alert shown. */
    var alertsOn: Boolean
        get() = prefs.getBoolean("alerts_on", true)
        set(v) = prefs.edit().putBoolean("alerts_on", v).apply()
    var alertRelay: String?
        get() = prefs.getString("alert_relay", null)
        set(v) = prefs.edit().putString("alert_relay", v).apply()
    var lastAlertId: Long
        get() = prefs.getLong("last_alert", 0)
        set(v) = prefs.edit().putLong("last_alert", v).apply()
    /** The phone's alert key from the NAS (encrypted like the token). */
    var alertKey: String?
        get() = prefs.getString("alert_key", null)?.let { decrypt(it) }
        set(v) {
            if (v == null) prefs.edit().remove("alert_key").apply() else prefs.edit().putString("alert_key", encrypt(v)).apply()
        }

    val paired: Boolean get() = url != null && fingerprint != null && token != null

    var token: String?
        get() = prefs.getString("token", null)?.let { decrypt(it) }
        set(v) {
            if (v == null) prefs.edit().remove("token").apply() else prefs.edit().putString("token", encrypt(v)).apply()
        }

    fun forget() {
        prefs.edit().remove("token").remove("url").remove("fingerprint").remove("nas_name").remove("device_id")
            .remove("share").remove("shares").remove("folder").remove("last_error")
            .remove("alert_key").remove("alert_relay").remove("last_alert").apply()
    }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build())
        return gen.generateKey()
    }

    private fun encrypt(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray())
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun decrypt(stored: String): String? = try {
        val all = Base64.decode(stored, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
        String(c.doFinal(all, 12, all.size - 12))
    } catch (e: Exception) {
        null                                       // the key is gone (for example after a restore): pair again
    }

    companion object {
        private const val ALIAS = "geckoharbor-nas-token"
    }
}
