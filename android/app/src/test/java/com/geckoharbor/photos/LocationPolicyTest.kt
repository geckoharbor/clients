package com.geckoharbor.photos

import com.geckoharbor.photos.media.LocationPolicy
import com.geckoharbor.photos.media.LocationPolicy.Open
import org.junit.Assert.assertEquals
import org.junit.Test

class LocationPolicyTest {
    @Test fun photosFromMediaStoreNeedThePermissionForTheirLocation() {
        assertEquals(Open.ORIGINAL, LocationPolicy.decide(mediaStore = true, permission = true, allowWithoutLocation = false))
        assertEquals(Open.ORIGINAL, LocationPolicy.decide(mediaStore = true, permission = true, allowWithoutLocation = true))
    }

    @Test fun withoutThePermissionNothingIsUploadedUnlessThePersonChoseSo() {
        assertEquals(Open.BLOCKED, LocationPolicy.decide(mediaStore = true, permission = false, allowWithoutLocation = false))
        assertEquals(Open.WITHOUT_LOCATION, LocationPolicy.decide(mediaStore = true, permission = false, allowWithoutLocation = true))
    }

    @Test fun filesFromADocumentsProviderAreTheirOwnBytes() {
        assertEquals(Open.AS_IS, LocationPolicy.decide(mediaStore = false, permission = false, allowWithoutLocation = false))
    }
}
