package com.geckoharbor.photos.media

/**
 * Where a photo was taken is part of the photo: GPS latitude, longitude, altitude, direction and the GPS time in its
 * EXIF data (and a video's location in its metadata). Android hides it from apps: a photo read from MediaStore
 * without the ACCESS_MEDIA_LOCATION permission comes with its location removed. The app reads the original
 * (MediaStore.setRequireOriginal) only with that permission, and never uploads a copy without location by itself:
 * without the permission it stops and asks, unless the person chose "Back up without location".
 */
object LocationPolicy {
    enum class Open { ORIGINAL, AS_IS, BLOCKED, WITHOUT_LOCATION }

    /**
     * How to open a file: [mediaStore] files need the permission for their original; other files (picked from a
     * folder through a documents provider) are their own bytes already.
     */
    fun decide(mediaStore: Boolean, permission: Boolean, allowWithoutLocation: Boolean): Open = when {
        !mediaStore -> Open.AS_IS
        permission -> Open.ORIGINAL
        allowWithoutLocation -> Open.WITHOUT_LOCATION
        else -> Open.BLOCKED
    }
}

/** Android won't give GeckoHarbor the photos' locations: the backup waits for the permission (or the person's choice). */
class LocationAccessDenied : java.io.IOException(
    "Android hides where your photos were taken from GeckoHarbor. Allow access to photo locations so the backups keep them, " +
        "or choose to back up without location.")
