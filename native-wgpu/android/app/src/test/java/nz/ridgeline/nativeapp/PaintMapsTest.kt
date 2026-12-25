package nz.ridgeline.nativeapp

import nz.ridgeline.nativeapp.MapSettings.Base.LINZ
import nz.ridgeline.nativeapp.MapSettings.Base.SATELLITE
import nz.ridgeline.nativeapp.MapSettings.Base.TOPO
import org.junit.Assert.*
import org.junit.Test

class PaintMapsTest {
    private val both=listOf(LINZ,TOPO)
    @Test fun followsTheMapOnShowUntilPicked(){
        assertEquals(listOf(TOPO),PaintMaps.following(TOPO,true))
        assertEquals(both,PaintMaps.following(LINZ,true))
        assertEquals(listOf(LINZ),PaintMaps.following(LINZ,false))
        assertEquals(both,PaintMaps.of(SATELLITE,true))
    }
    @Test fun theMapSwitchesToWhatWasPicked(){
        // NZ Topo only: the aerial map goes. The aerial ticked again: it comes back.
        assertEquals(TOPO,PaintMaps.show(LINZ,both,listOf(TOPO)))
        assertEquals(LINZ,PaintMaps.show(TOPO,listOf(TOPO),both))
        // Both ticked already: the map on show stays, either way.
        assertEquals(TOPO,PaintMaps.show(TOPO,both,both));assertEquals(LINZ,PaintMaps.show(LINZ,both,both))
        assertEquals(LINZ,PaintMaps.show(TOPO,both,listOf(LINZ)))
    }
    @Test fun theMapOnShowIsAlwaysSaved(){
        assertEquals(both,PaintMaps.with(listOf(TOPO),LINZ));assertEquals(both,PaintMaps.with(listOf(LINZ),TOPO))
        assertEquals(listOf(TOPO),PaintMaps.with(listOf(TOPO),TOPO));assertEquals(listOf(LINZ),PaintMaps.with(listOf(LINZ),SATELLITE))
    }
    @Test fun namesAndDrafts(){
        assertEquals("Aerial + Topo",PaintMaps.name(both));assertEquals("NZ Topo",PaintMaps.name(listOf(TOPO)));assertEquals("Aerial",PaintMaps.name(listOf(LINZ)))
        for(m in listOf(both,listOf(LINZ),listOf(TOPO)))assertEquals(m,PaintMaps.decode(PaintMaps.encode(m)))
        // Drafts saved before the choice have none.
        assertNull(PaintMaps.decode(null));assertNull(PaintMaps.decode(""));assertNull(PaintMaps.decode("x"))
    }
}
