package nz.ridgeline.nativeapp
import org.junit.Assert.*
import org.junit.Test
import kotlin.math.*
class SavedDetailTest {
    private fun tile(lon:Double,lat:Double,z:Int):Triple<Int,Int,Int>{val n=1 shl z
        return Triple(floor((lon+180)/360*n).toInt(),floor((1-asinh(tan(Math.toRadians(lat)))/PI)/2*n).toInt(),z)}
    // Around Arthur's Pass.
    private val box=TileLoader.Bounds(171.50,-42.98,171.62,-42.90)
    @Test fun aRegionAtMaximumStandsInForFinerTilesAtOnce(){
        val d=SavedDetail.of(listOf(OfflineStore.Metadata(box,17,"LINZ",overlays=true,topo=true)))
        val (x,y,z)=tile(171.56,-42.94,19)
        assertEquals(Triple(17,x shr 2,y shr 2),d.standIn(z,x,y,SavedDetail.Kind.AERIAL))
        // Saved tiles need no stand-in.
        val (x17,y17)=tile(171.56,-42.94,17)
        assertNull(d.standIn(17,x17,y17,SavedDetail.Kind.AERIAL))
        // Terrain: elevation to 17 holds geometry tiles to 18.
        assertNull(d.standIn(18,x shr 1,y shr 1,SavedDetail.Kind.ELEVATION))
        assertEquals(Triple(18,x shr 1,y shr 1),d.standIn(19,x,y,SavedDetail.Kind.ELEVATION))
        // NZ Topo saved with it to 17.
        assertEquals(17,d.finest(19,x,y,SavedDetail.Kind.TOPO))
        // Outside the region: nothing.
        val (ox,oy)=tile(172.5,-43.5,19)
        assertNull(d.standIn(19,ox,oy,SavedDetail.Kind.AERIAL))
    }
    @Test fun theNewMaximumKeepsPhotosTo18AndTheTerrainTheyAreDrawnOn(){
        val d=SavedDetail.of(listOf(OfflineStore.Metadata(box,18,"LINZ",overlays=true,topo=true)))
        val (x,y,z)=tile(171.56,-42.94,19)
        assertEquals(Triple(18,x shr 1,y shr 1),d.standIn(z,x,y,SavedDetail.Kind.AERIAL))
        // Terrain under a zoom-18 photo reads elevation at 17, the finest kept.
        assertEquals(PaintedArea.ELEVATION_ZOOM,DemSampling.terrainSourceZoom(18))
        assertNull(d.standIn(18,x shr 1,y shr 1,SavedDetail.Kind.ELEVATION))
        assertEquals(17,d.finest(z,x,y,SavedDetail.Kind.TOPO))
    }
    @Test fun kindsFollowWhatTheDownloadKept(){
        // An NZ Topo region keeps no photos and no elevation (NZ Topo is always flat).
        val topo=SavedDetail.of(listOf(OfflineStore.Metadata(box,15,"TOPO",overlays=false)))
        val (x,y,z)=tile(171.56,-42.94,17)
        assertEquals(Triple(15,x shr 2,y shr 2),topo.standIn(z,x,y,SavedDetail.Kind.TOPO))
        assertNull(topo.standIn(z,x,y,SavedDetail.Kind.AERIAL))
        assertNull(topo.standIn(z,x,y,SavedDetail.Kind.ELEVATION))
        // Aerial without NZ Topo or overlays.
        val aerial=SavedDetail.of(listOf(OfflineStore.Metadata(box,16,"LINZ",overlays=false,topo=false)))
        assertEquals(-1,aerial.finest(z,x,y,SavedDetail.Kind.TOPO))
        assertEquals(16,aerial.finest(z,x,y,SavedDetail.Kind.AERIAL))
        // The deepest of overlapping regions wins.
        val both=SavedDetail.of(listOf(OfflineStore.Metadata(box,14,"LINZ"),OfflineStore.Metadata(box,17,"LINZ")))
        assertEquals(17,both.finest(19,x shl 2,y shl 2,SavedDetail.Kind.AERIAL))
    }
    @Test fun paintedCellsKeepTheirOwnDetail(){
        val (cx,cy)=tile(171.56,-42.94,PaintedArea.CELL_ZOOM)
        val cells=mapOf(PaintedArea.key(cx,cy) to 4,PaintedArea.key(cx+1,cy) to 1)
        val d=SavedDetail.of(listOf(OfflineStore.Metadata(box,17,"LINZ",cells=PaintedArea.encode(cells))))
        assertEquals(17,d.finest(19,cx*8,cy*8,SavedDetail.Kind.AERIAL))
        assertEquals(14,d.finest(19,(cx+1)*8,cy*8,SavedDetail.Kind.AERIAL))
        assertEquals(15,d.finest(19,(cx+1)*8,cy*8,SavedDetail.Kind.ELEVATION))
        assertEquals(-1,d.finest(19,(cx+2)*8,cy*8,SavedDetail.Kind.AERIAL))
    }
}
