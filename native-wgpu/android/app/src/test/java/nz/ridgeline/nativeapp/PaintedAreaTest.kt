package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

class PaintedAreaTest {
    private val cell=1.0/PaintedArea.GRID
    // Mount Cook village area, in Mercator.
    private val mx=(170.1+180)/360;private val my=CameraMath.mercatorY(-43.73)
    @Test fun strokesPaintOverwriteEraseAndUndo(){
        val a=PaintedArea()
        a.begin();a.dab(mx,my,cell*3,0);a.end()
        val painted=a.size;assertTrue(painted in 20..40)
        a.begin();a.dab(mx,my,cell*1.2,3);a.end()
        assertEquals(painted,a.size);assertTrue(a.snapshot().values.count{it==3} in 3..9)
        a.begin();a.dab(mx,my,cell*1.2,-1);a.end()
        assertTrue(a.size<painted)
        assertTrue(a.undo());assertEquals(painted,a.size)
        assertTrue(a.undo());assertTrue(a.snapshot().values.all{it==0})
        assertTrue(a.undo());assertTrue(a.isEmpty());assertFalse(a.undo())
    }
    @Test fun aCancelledStrokeLeavesNoTraceAndATinyBrushStillPaints(){
        val a=PaintedArea()
        a.begin();a.dab(mx,my,cell*5,2);a.cancel()
        assertTrue(a.isEmpty());assertFalse(a.canUndo())
        a.begin();a.dab(mx,my,cell*.01,2);a.end();assertEquals(1,a.size)
    }
    @Test fun tilesCoverEveryPaintedCellDownToItsDetail(){
        val a=PaintedArea();a.begin();a.dab(mx,my,cell*.01,5);a.end()  // one cell at Maximum (z18)
        val tiles=a.tiles()
        // Zooms 0..16 one tile each, then the cell's four z17 and sixteen z18 children.
        assertEquals(17+4+16,tiles.size);assertEquals((0..18).toList(),tiles.map{it.z}.distinct())
        val c=tiles.single{it.z==16}
        assertEquals(setOf(c.x*2 to c.y*2,c.x*2+1 to c.y*2,c.x*2 to c.y*2+1,c.x*2+1 to c.y*2+1),tiles.filter{it.z==17}.map{it.x to it.y}.toSet())
        val b=PaintedArea();b.begin();b.dab(mx,my,cell*3,0);b.end()  // z13 only
        // NZ Topo alone has nothing finer than 17.
        assertEquals(17+4,PaintedArea.tilesOf(a.snapshot(),TileLoader.finestOf(listOf(MapSettings.Base.TOPO))).size)
        assertEquals(37,PaintedArea.tilesOf(a.snapshot(),TileLoader.finestOf(listOf(MapSettings.Base.TOPO,MapSettings.Base.LINZ))).size)
        assertTrue(b.tiles().all{it.z<=13});assertTrue(b.tiles().count{it.z==13}<=4)
    }
    @Test fun encodeRoundTripsAndRejectsGarbage(){
        val a=PaintedArea();a.begin();a.dab(mx,my,cell*6,1);a.dab(mx+cell*20,my,cell*2,3);a.end()
        val text=a.encode();assertEquals(a.snapshot(),PaintedArea.decode(text))
        assertTrue(text.length<a.size*3)
        assertNull(PaintedArea.decode("not base64 gzip"))
    }
    @Test fun corridorFollowsARouteAsOneUndoableStroke(){
        val a=PaintedArea()
        val route=listOf(Coordinate(170.10,-43.73),Coordinate(170.14,-43.70),Coordinate(170.18,-43.69))
        a.corridor(route,500.0,2)
        // About 8 km long and 1 km wide, in cells about 440 m square: roughly 40-60.
        assertTrue("${a.size} cells",a.size in 30..120);assertTrue(a.snapshot().values.all{it==2})
        val b=a.bounds()!!;assertTrue(b.west<170.10&&b.east>170.18&&b.south<-43.73&&b.north>-43.69)
        assertTrue(a.undo());assertTrue(a.isEmpty())
    }
    @Test fun storedZoomsMapToTheSamePaintColours(){
        assertEquals(-1,PaintedArea.detailForZoom(12));assertEquals(0,PaintedArea.detailForZoom(13))
        for(z in 13..18)assertEquals(z,PaintedArea.DETAILS[PaintedArea.detailForZoom(z)])
        assertEquals(5,PaintedArea.detailForZoom(19))
    }
    @Test fun fourDetailsAreOfferedAndOlderOnesTakeTheirNames(){
        assertEquals(listOf("Overview" to 14,"Standard" to 16,"Detailed" to 17,"Maximum" to 18),PaintedArea.CHOICES.map{PaintedArea.NAMES[it] to PaintedArea.DETAILS[it]})
        assertEquals(listOf(1,1,3,3,4,5),PaintedArea.DETAILS.indices.map{PaintedArea.choice(it)})
        assertEquals("Standard",PaintedArea.NAMES[PaintedArea.STANDARD]);assertTrue(PaintedArea.STANDARD in PaintedArea.CHOICES)
    }
    /** Areas saved by 1.0.4 and earlier (version 1: zooms 13, 14, 15, 17) keep exactly the zooms they were saved at. */
    @Test fun anAreaSavedBeforeKeepsItsZooms(){
        val old=PaintedArea.decode("H4sIAAAAAAAC/2Nk5GJcw8T4YRELEysjAObPCzsNAAAA")!!
        assertEquals(mapOf(10 to 13,300 to 14,70000 to 15,5 to 17,6 to 17),old.mapValues{PaintedArea.DETAILS[it.value]})
        assertEquals(old,PaintedArea.decode(PaintedArea.encode(old)))
    }
    @Test fun aRoutePaintedAgainTakesTheNewColour(){
        val line=listOf(Coordinate(170.10,-43.73),Coordinate(170.13,-43.71))
        val keys=PaintedArea.corridorKeys(line,1000.0)
        val a=PaintedArea();a.corridor(line,1000.0,1)
        assertEquals(keys,a.snapshot().keys)
        a.begin();a.dab(mx,my,cell*1.2,3);val brushed=a.openKeys();a.end()
        assertTrue(brushed.isNotEmpty())
        a.corridor(line,1000.0,0)
        val cells=a.snapshot()
        assertTrue(keys.all{cells[it]==0})
        assertTrue(a.undo());assertTrue(brushed.all{a.detailAt(it)==3});assertTrue((keys-brushed).all{a.detailAt(it)==1})
    }
}
