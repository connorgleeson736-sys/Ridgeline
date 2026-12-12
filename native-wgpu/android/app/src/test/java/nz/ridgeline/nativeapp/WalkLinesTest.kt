package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.GZIPInputStream

/** The walk lines bundled for when DOC's live line service has none (WalkLines). */
class WalkLinesTest {
    private val lines=WalkLines.parse(GZIPInputStream(File("src/main/assets/${WalkLines.ASSET}").inputStream()).use{String(it.readBytes(),Charsets.UTF_8)})
    @Test fun routeburnTrackIsBundled(){
        // DOC's live service dropped the Routeburn Track's line; the app keeps it.
        val pieces=lines.getValue("69bc21c3-4b8b-4fb2-ac98-2ac21d38cc25").map{WalkRecords.decode(it)}
        assertEquals(3,pieces.size)
        val all=pieces.flatten()
        assertTrue(all.size>200)
        // Between Routeburn Shelter and The Divide, Mount Aspiring and Fiordland national parks.
        assertTrue(all.all{it.longitude in 168.0..168.4&&it.latitude in -44.9..-44.6})
        // DOC's pieces (as the walk summary takes them), together about 30 km.
        assertTrue(pieces.sumOf{DocTracks.length(it)}>25_000)
    }
    @Test fun aKeplerTileGetsTheGreatWalkBack(){
        // A data tile over the Kepler's Luxmore ridge, where DOC's live answer has only
        // the Kepler's section walks: the Great Walk (dropped by DOC) is added, the
        // sections DOC still serves are not duplicated.
        val kepler="f7da33e0-50a6-43e2-b253-65e2a5cd3413";val brodBay="5f3e0065-5e22-4752-b887-9529dd762f36"
        val box=doubleArrayOf(167.55,-45.50,167.72,-45.38)
        val added=WalkLines.crossing(lines,box,setOf(brodBay))
        assertTrue(added.any{it.guid==kepler&&it.meters>40_000})
        assertTrue(added.none{it.guid==brodBay})
        // Nothing from elsewhere in the country.
        assertTrue(added.all{w->w.paths.flatten().any{it.longitude in 167.4..167.9&&it.latitude in -45.6..-45.3}})
    }
    @Test fun almostEveryWalkHasALine(){
        assertTrue(lines.size>1300)
        for((guid,pieces) in lines){
            assertTrue(guid,Regex("^[0-9a-f-]{36}$").matches(guid))
            for(p in pieces){val line=WalkRecords.decode(p)
                // Mainland, Rakiura and the islands, or the Chatham Islands (east of 180°).
                assertTrue(guid,line.size>=2&&line.all{(it.longitude in 165.0..179.0&&it.latitude in -48.0..-34.0)||(it.longitude in -177.5..-175.5&&it.latitude in -44.8..-43.4)})}
        }
    }
}
