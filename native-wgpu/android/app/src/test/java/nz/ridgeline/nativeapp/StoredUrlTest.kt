package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Test

/** Offline files are keyed without the API key (storedUrl), so changing the app's
 * LINZ key keeps saved regions readable. */
class StoredUrlTest {
    private val base="https://basemaps.linz.govt.nz/v1/tiles"
    @Test fun dropsTheKeyWhereverItIs(){
        assertEquals("$base/aerial/WebMercatorQuad/14/1/2.webp",storedUrl("$base/aerial/WebMercatorQuad/14/1/2.webp?api=OLDKEY"))
        assertEquals("$base/elevation/WebMercatorQuad/13/1/2.png?pipeline=terrain-rgb",storedUrl("$base/elevation/WebMercatorQuad/13/1/2.png?pipeline=terrain-rgb&api=OLDKEY"))
        assertEquals("$base/x.png?a=1&b=2",storedUrl("$base/x.png?a=1&api=K&b=2"))
        assertEquals("$base/x.png?b=2",storedUrl("$base/x.png?api=K&b=2"))
    }
    @Test fun twoKeysGiveTheSameStoredAddress(){
        val u={k:String->"$base/topographic-v2/3857/12/3/4.pbf?api=$k"}
        assertEquals(storedUrl(u("old-key")),storedUrl(u("new_key-2")))
    }
    @Test fun addressesWithoutAKeyAreUnchanged(){
        for(u in listOf("https://tiles.razorbackmaps.co.nz/ctiles-q95/a/12.webp","https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/9/1/2","https://example.org/x?apiary=1"))
            assertEquals(u,storedUrl(u))
    }
}
