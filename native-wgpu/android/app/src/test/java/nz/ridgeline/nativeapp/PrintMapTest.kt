package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test
import kotlin.math.*

class PrintMapTest {
    // About 12 x 16 km around Aoraki / Mount Cook.
    private val area=TileLoader.Bounds(170.05,-43.70,170.20,-43.56)
    @Test fun a4MapReachesPrintResolutionWithinTheTileBudget(){
        val mapWidthPt=595.0-60
        val plan=PrintMap.plan(area,mapWidthPt,TOPO_MAX_ZOOM)
        val dpi=plan.width/(mapWidthPt/72)
        // A screen capture of the frame gave about 75 dpi.
        assertTrue("$dpi dpi",dpi>=150)
        assertTrue(plan.tiles.size<=480);assertTrue(plan.zoom<=TOPO_MAX_ZOOM)
        // Never finer than the tiles: at most 256 px per tile width.
        assertTrue(plan.width<=(plan.x1-plan.x0)*256*(1 shl plan.zoom)+1)
        // The map keeps the area's shape.
        assertEquals((plan.y1-plan.y0)/(plan.x1-plan.x0),plan.height.toDouble()/plan.width,.01)
        // Every tile overlaps the area.
        val n=(1 shl plan.zoom).toDouble()
        assertTrue(plan.tiles.all{(it.x+1)/n>plan.x0&&it.x/n<plan.x1&&(it.y+1)/n>plan.y0&&it.y/n<plan.y1})
    }
    @Test fun hugeAreasDropZoomToStayWithinBudget(){
        val big=TileLoader.Bounds(168.0,-46.0,172.0,-42.0)
        val plan=PrintMap.plan(big,535.0,19)
        assertTrue(plan.tiles.size<=480);assertTrue(plan.width.toLong()*plan.height<=12_000_000)
    }
    @Test fun pdfMapsAre400DpiInPiecesThatCoverEveryPixelAndTile(){
        val mapWidthPt=595.0
        val plan=PrintMap.plan(area,mapWidthPt,19,dpi=PrintMap.PDF_DPI,maxTiles=1600,maxPixels=64_000_000)
        assertTrue("${plan.width/(mapWidthPt/72)} dpi",plan.width/(mapWidthPt/72)>=399)
        val chunks=PrintMap.chunks(plan)
        assertTrue(chunks.size>1)
        // Every pixel is in a piece; pieces overlap only by the seam margin.
        val covered=Array(plan.height){BooleanArray(plan.width)}
        for(c in chunks){
            assertTrue(c.width<=PrintMap.CHUNK_TILES*256+PrintMap.OVERLAP+1&&c.height<=PrintMap.CHUNK_TILES*256+PrintMap.OVERLAP+1)
            for(y in c.top until c.bottom)for(x in c.left until c.right)covered[y][x]=true
            // The piece's tiles reach every corner of it.
            val n=(1 shl plan.zoom).toDouble()
            fun mx(p:Int)=plan.x0+p.toDouble()/plan.width*(plan.x1-plan.x0)
            fun my(p:Int)=plan.y0+p.toDouble()/plan.height*(plan.y1-plan.y0)
            for((x,y)in listOf(c.left to c.top,c.right-1 to c.bottom-1))
                assertTrue(c.tiles.any{floor(mx(x)*n).toInt()==it.x&&floor(my(y)*n).toInt()==it.y})
        }
        assertTrue(covered.all{row->row.all{it}})
        assertEquals(plan.tiles.toSet(),chunks.flatMap{it.tiles}.toSet())
    }
}
