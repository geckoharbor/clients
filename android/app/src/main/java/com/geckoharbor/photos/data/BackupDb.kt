package com.geckoharbor.photos.data

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

/**
 * The backup queue: one row per photo or video found in the chosen albums (or picked by hand).
 * status: pending → uploading → done (only after the NAS confirmed the file with the same SHA-256), or failed
 * (retried later, up to MAX_ATTEMPTS, then waits for "Retry"). A photo that is edited (new size or date) is backed
 * up again as a new version; a photo deleted from the phone just disappears from the list: nothing is deleted on the NAS.
 */
class BackupDb(context: Context) : SQLiteOpenHelper(context, "backup.db", null, 2) {

    data class Item(
        val id: Long, val mediaId: Long, val uri: String, val album: String, val name: String, val mime: String,
        val size: Long, val modifiedMs: Long, val takenMs: Long?, val sha256: String?, val status: String,
        val nasPath: String?, val uploadId: String?, val offset: Long, val error: String?, val attempts: Int,
        val companionOf: Long?, val updated: Long,
    )

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""CREATE TABLE items (
            id INTEGER PRIMARY KEY, media_id INTEGER NOT NULL, uri TEXT NOT NULL, album TEXT NOT NULL, name TEXT NOT NULL,
            mime TEXT NOT NULL, size INTEGER NOT NULL, modified_ms INTEGER NOT NULL, taken_ms INTEGER, sha256 TEXT,
            status TEXT NOT NULL DEFAULT 'pending', nas_path TEXT, upload_id TEXT, offset INTEGER NOT NULL DEFAULT 0,
            error TEXT, attempts INTEGER NOT NULL DEFAULT 0, companion_of INTEGER, manual INTEGER NOT NULL DEFAULT 0,
            updated INTEGER NOT NULL, no_location INTEGER NOT NULL DEFAULT 0, UNIQUE(media_id, size, modified_ms))""")
        db.execSQL("CREATE INDEX items_status ON items(status)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // 2: no_location, files uploaded without their location because the person chose so
        if (oldVersion < 2) db.execSQL("ALTER TABLE items ADD COLUMN no_location INTEGER NOT NULL DEFAULT 0")
    }

    fun markWithoutLocation(id: Long) = writableDatabase.execSQL("UPDATE items SET no_location=1 WHERE id=?", arrayOf<Any?>(id))
    fun withoutLocationCount(): Int = readableDatabase.rawQuery("SELECT COUNT(*) FROM items WHERE status='done' AND no_location=1", null)
        .use { it.moveToFirst(); it.getInt(0) }

    /** A file found on the phone; known files (same media, size and date) are left as they are. Returns its row id. */
    fun upsert(mediaId: Long, uri: String, album: String, name: String, mime: String, size: Long, modifiedMs: Long,
               takenMs: Long?, manual: Boolean = false): Long {
        val db = writableDatabase
        db.rawQuery("SELECT id FROM items WHERE media_id=? AND size=? AND modified_ms=?",
            arrayOf(mediaId.toString(), size.toString(), modifiedMs.toString())).use { c ->
            if (c.moveToFirst()) {
                val id = c.getLong(0)
                if (manual) db.execSQL("UPDATE items SET manual=1, attempts=0, status=CASE status WHEN 'failed' THEN 'pending' ELSE status END WHERE id=?", arrayOf(id))
                return id
            }
        }
        val v = ContentValues().apply {
            put("media_id", mediaId); put("uri", uri); put("album", album); put("name", name); put("mime", mime)
            put("size", size); put("modified_ms", modifiedMs); takenMs?.let { put("taken_ms", it) }
            put("manual", if (manual) 1 else 0); put("updated", System.currentTimeMillis())
        }
        return db.insert("items", null, v)
    }

    fun setCompanion(id: Long, ownerId: Long) = writableDatabase.execSQL("UPDATE items SET companion_of=? WHERE id=?", arrayOf(ownerId, id))

    /** What to upload next: photos before their companions, oldest first; failed ones while they have attempts left. */
    fun next(limit: Int = 50): List<Item> = query("""SELECT * FROM items WHERE status IN ('pending','uploading')
        OR (status='failed' AND attempts<$MAX_ATTEMPTS) ORDER BY companion_of IS NOT NULL, modified_ms LIMIT $limit""")

    fun get(id: Long): Item? = query("SELECT * FROM items WHERE id=$id").firstOrNull()

    fun failed(): List<Item> = query("SELECT * FROM items WHERE status='failed' ORDER BY updated DESC LIMIT 200")
    fun recent(): List<Item> = query("SELECT * FROM items WHERE status='done' ORDER BY updated DESC LIMIT 30")

    data class Counts(val pending: Int, val done: Int, val failed: Int, val pendingBytes: Long)

    fun counts(): Counts {
        readableDatabase.rawQuery("""SELECT
            SUM(status IN ('pending','uploading') OR (status='failed' AND attempts<$MAX_ATTEMPTS)),
            SUM(status='done'), SUM(status='failed'),
            SUM(CASE WHEN status<>'done' THEN size ELSE 0 END) FROM items""", null).use { c ->
            c.moveToFirst()
            return Counts(c.getInt(0), c.getInt(1), c.getInt(2), c.getLong(3))
        }
    }

    fun mark(id: Long, status: String, nasPath: String? = null, error: String? = null) {
        writableDatabase.execSQL("UPDATE items SET status=?, nas_path=COALESCE(?, nas_path), error=?, updated=?" +
            (if (status == "failed") ", attempts=attempts+1" else "") + " WHERE id=?",
            arrayOf<Any?>(status, nasPath, error, System.currentTimeMillis(), id))
    }

    fun progress(id: Long, uploadId: String?, offset: Long, sha256: String?) =
        writableDatabase.execSQL("UPDATE items SET upload_id=?, offset=?, sha256=COALESCE(?, sha256), status='uploading', updated=? WHERE id=?",
            arrayOf<Any?>(uploadId, offset, sha256, System.currentTimeMillis(), id))

    fun retryFailed() = writableDatabase.execSQL("UPDATE items SET status='pending', attempts=0, error=NULL WHERE status='failed'")

    /** The NAS path of the photo a companion belongs to, once that photo is backed up. */
    fun ownerPath(companionOf: Long): String? = get(companionOf)?.takeIf { it.status == "done" }?.nasPath

    /** Rows of photos no longer on the phone (deleted there): forgotten here. Their NAS copies stay. */
    fun forgetMissing(present: Set<Long>, albums: Set<String>) {
        val db = writableDatabase
        val gone = ArrayList<Long>()
        db.rawQuery("SELECT id, media_id, album, manual FROM items", null).use { c ->
            while (c.moveToNext()) if (c.getInt(3) == 0 && c.getString(2) in albums && c.getLong(1) !in present) gone += c.getLong(0)
        }
        gone.forEach { db.execSQL("DELETE FROM items WHERE id=? AND status<>'uploading'", arrayOf(it)) }
    }

    private fun query(sql: String): List<Item> {
        val out = ArrayList<Item>()
        readableDatabase.rawQuery(sql, null).use { c ->
            fun s(n: String) = c.getString(c.getColumnIndexOrThrow(n))
            fun l(n: String) = c.getLong(c.getColumnIndexOrThrow(n))
            fun nl(n: String) = c.getColumnIndexOrThrow(n).let { if (c.isNull(it)) null else c.getLong(it) }
            while (c.moveToNext()) out += Item(l("id"), l("media_id"), s("uri"), s("album"), s("name"), s("mime"), l("size"),
                l("modified_ms"), nl("taken_ms"), s("sha256"), s("status"), s("nas_path"), s("upload_id"), l("offset"), s("error"),
                l("attempts").toInt(), nl("companion_of"), l("updated"))
        }
        return out
    }

    companion object {
        const val MAX_ATTEMPTS = 5
    }
}
