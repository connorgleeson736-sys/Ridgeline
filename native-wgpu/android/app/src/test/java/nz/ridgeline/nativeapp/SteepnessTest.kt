package nz.ridgeline.nativeapp

import kotlin.math.sin
import org.junit.Assert.*
import org.junit.Test

/** The gradient's colours along a line, the same as the website's (core/steepness.js gave the figures here). */
class SteepnessTest{
    private fun at(i:Int)=Coordinate(170.0+i*.0003,-44.5)
    private val line=(0..80).map(::at)
    private val samples=(0..80).map{NativeGeo.ProfilePoint(at(it),it*25.0,if(it==50)null else 500+80*sin(it/9.0)+it*it*.03)}
    @Test fun gradesAndRunsAreTheWebsites(){
        val g=Steepness.grades(samples)
        assertEquals(listOf(50,30),g.map{it.size})
        assertEquals(35.38220330561793,g[0][0].g,1e-9);assertEquals(-16.493184589444734,g[0][20].g,1e-9);assertEquals(45.55012705963463,g[1][10].g,1e-9)
        val r=Steepness.runs(g)
        assertEquals(247,r.size);assertEquals(5514,r.sumOf{it.level})
        assertEquals(145.799266361481,r[0].to,1e-9);assertEquals(47,r[0].level)
        assertEquals(1999.5680816912177,r.last().from,1e-9);assertEquals(14,r.last().level)
    }
    @Test fun coloursAreTheWebsites(){
        fun rgb(r:Int,g:Int,b:Int)=(255 shl 24)or(r shl 16)or(g shl 8)or b
        assertEquals(listOf(rgb(64,214,84),rgb(160,217,67),rgb(255,220,50),rgb(255,163,29),rgb(220,30,30)),listOf(0.0,5.0,-10.0,17.0,44.0).map(Steepness::colour))
        assertEquals(listOf(rgb(70,214,83),rgb(255,146,23),rgb(221,33,30)),listOf(0,30,47).map{Steepness.levelColour(it)})
    }
    @Test fun paintedLineKeepsItsBendsAndGaps(){
        val p=Steepness.paint(line,samples)!!
        assertEquals(p.points.size,p.colors.size)
        assertEquals(line.first(),p.points.first());assertEquals(line.last(),p.points.last())
        assertTrue("every bend",p.points.containsAll(line))
        // The missing height at sample 50: nothing between its neighbours.
        val from=p.points.indexOf(at(49));val to=p.points.indexOf(at(51))
        assertTrue((from until to).all{p.colors[it]==0})
        assertTrue((0 until from).all{p.colors[it] ushr 24==255})
        assertEquals(Steepness.levelColour(47),p.colors[0])
    }
    @Test fun outsideThePartIsDimmed(){
        // Metres as the recording counted them: half the line's own.
        val p=Steepness.paint(line,samples,listOf(500.0 to 1000.0))!!
        val a=p.points.indexOf(at(20));val b=p.points.indexOf(at(40))
        assertTrue((0 until a-3).all{p.colors[it] ushr 24==0x80})
        assertTrue((a+3 until b-3).all{p.colors[it] ushr 24==255})
    }
    @Test fun noHeightsNoGradient(){
        assertNull(Steepness.paint(line,samples.map{it.copy(height=null)}));assertNull(Steepness.paint(line,emptyList()))
    }
}
