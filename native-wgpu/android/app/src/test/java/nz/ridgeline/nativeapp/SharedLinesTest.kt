package nz.ridgeline.nativeapp

import kotlin.math.*
import org.junit.Assert.*
import org.junit.Test

class SharedLinesTest{
    private val y0=CameraMath.mercatorY(-44.0);private val m=DocWalks.worldMeters(1.0,y0)
    /** East along 44° S: a point every 100 m, [north] metres north of it. */
    private fun east(from:Int,to:Int,north:Double=0.0)=(from..to).map{VectorTile.Point(.97+it*100*m,y0-north*m)}
    private fun length(p:List<VectorTile.Point>)=p.zipWithNext{a,b->hypot(b.x-a.x,b.y-a.y)}.sum()/m
    private fun walk(guid:String,vararg paths:List<VectorTile.Point>)=DocWalks.Line(guid,paths.sumOf{length(it)},paths.toList())
    private fun draw(vararg lines:DocWalks.Line)=SharedLines.drawnOnce(lines.toList()){listOf(it)}

    @Test fun aSectionOfALongerWalkIsDrawnOnce(){
        val great=east(0,100);assertEquals(listOf(great),draw(walk("section",east(20,50,8.0)),walk("great",great)))
    }
    @Test fun aWalkLeavingASharedPathKeepsItsOwnPart(){
        val branch=east(0,30,5.0)+(1..30).map{VectorTile.Point(.97+3000*m,y0-it*100*m)}
        val out=draw(walk("long",east(0,100)),walk("branch",branch))
        assertEquals(2,out.size);assertTrue("${length(out[1])} m",length(out[1]) in 2900.0..3060.0)
        assertTrue("starts beside the shared path",(y0-out[1][0].y)/m<60)
    }
    @Test fun crossingAndSeparateWalksAreUntouched(){
        val across=listOf(VectorTile.Point(.97+4000*m,y0+2000*m),VectorTile.Point(.97+4000*m,y0-2000*m));val away=east(0,40,300.0);val long=east(0,100)
        assertEquals(setOf(long,across,away),draw(walk("a",long),walk("b",across),walk("c",away)).toSet())
    }
    @Test fun twoPathsOfOneWalkOverEachOtherAreDrawnOnce(){assertEquals(1,draw(walk("a",east(0,50),east(10,40,6.0))).size)}
}
