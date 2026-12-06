package com.geckoharbor.photos.media

/**
 * Files that belong to a photo and are saved next to it on the NAS with the same name: the video of a motion or
 * live photo stored as its own file (IMG_1234.HEIC + IMG_1234.MOV), and sidecars the app can read (IMG_1234.xmp).
 * Motion photos that keep their video inside the JPEG (Google's MP.jpg, Samsung's) need nothing: the original file is
 * uploaded byte for byte, video included.
 *
 * A file is a companion when another file in the same album has the same name before the extension, and that one is
 * a photo while this one is a video or a sidecar. RAW + JPEG pairs (IMG_1234.DNG + IMG_1234.JPG) are both photos and
 * are backed up as photos of their own.
 */
object Companions {
    private val PHOTO = setOf("jpg", "jpeg", "heic", "heif", "png", "webp", "avif", "dng", "gif")
    private val VIDEO = setOf("mp4", "mov", "3gp", "m4v")
    private val SIDECAR = setOf("xmp", "aae")

    data class File(val key: String, val album: String, val name: String)

    fun stem(name: String): String = name.substringBeforeLast('.', name)
    private fun ext(name: String) = name.substringAfterLast('.', "").lowercase()
    fun isPhoto(name: String) = ext(name) in PHOTO

    /** For each companion's key: the key of the photo it belongs to. */
    fun find(files: List<File>): Map<String, String> {
        val photos = files.filter { isPhoto(it.name) }.groupBy { it.album to stem(it.name).lowercase() }
        val out = HashMap<String, String>()
        for (f in files) {
            val e = ext(f.name)
            if (e !in VIDEO && e !in SIDECAR) continue
            val owner = photos[f.album to stem(f.name).lowercase()]?.firstOrNull { it.key != f.key } ?: continue
            out[f.key] = owner.key
        }
        return out
    }
}
