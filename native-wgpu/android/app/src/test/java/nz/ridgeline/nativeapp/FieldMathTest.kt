package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class FieldMathTest {
    @Test fun nztmMatchesKnownPositions(){
        // Aoraki/Mount Cook's summit (LINZ: about 1,369,290 E 5,169,140 N).
        val g=NzGrid.nztm(-43.5950,170.1418)
        assertEquals(1369289.0,g.easting,2.0);assertEquals(5169138.0,g.northing,2.0)
    }
    @Test fun topo50Sheets(){
        assertEquals("BX15",NzGrid.sheet(NzGrid.nztm(-43.5950,170.1418)))   // Aoraki/Mt Cook
        assertEquals("BQ31",NzGrid.sheet(NzGrid.nztm(-41.2784,174.7767)))   // Wellington
        assertEquals("BJ29",NzGrid.sheet(NzGrid.nztm(-39.2968,174.0634)))   // Taranaki/Egmont
        assertEquals(42,NzGrid.ROWS.size);assertEquals("AS",NzGrid.ROWS.first());assertEquals("CK",NzGrid.ROWS.last())
        assertNull(NzGrid.sheet(NzGrid.Grid(500_000.0,5_000_000.0)))
    }
    @Test fun gridReferenceTo100Metres(){
        assertEquals("BX15 692 691",NzGrid.topo50(NzGrid.Grid(1_369_289.0,5_169_138.0)))
        assertEquals("1369 289 E  5169 138 N",NzGrid.nztmText(NzGrid.Grid(1_369_289.4,5_169_138.9)))
    }
    @Test fun bearingsAndDistances(){
        val a=Coordinate(170.0,-43.0);val b=Coordinate(170.0,-42.99)
        assertEquals(0.0,FieldGeo.bearing(a,b),0.01);assertEquals(1112.0,FieldGeo.meters(a,b),2.0)
        assertEquals(90.0,FieldGeo.bearing(Coordinate(170.0,-43.0),Coordinate(170.01,-43.0)),0.1)
        assertEquals("1.11 km",FieldGeo.distance(1112.0));assertEquals("640 m",FieldGeo.distance(640.2))
        assertEquals("1:24:05",FieldGeo.duration(5045_000));assertEquals("24:05",FieldGeo.duration(1445_000))
    }
}
