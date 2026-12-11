package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Test

/** Where every bottom bar settles when let go (SheetMotion.release), in dp at density 1. */
class SheetMotionTest {
    private val stops=intArrayOf(28,150,450,700) // tab, compact, middle, full
    private fun release(shown:Float,speed:Float,moved:Float,level:Int,closable:Boolean=true)=SheetMotion.release(stops,shown,speed,moved,level,1f,closable)

    @Test fun aSlowReleaseSettlesAtTheNearestStop(){
        assertEquals(1,release(170f,0f,20f,1))
        assertEquals(2,release(430f,0f,-20f,2))
    }
    @Test fun aPullOf32DpMovesAtLeastOneStop(){
        assertEquals(2,release(200f,0f,50f,1))
        assertEquals(0,release(110f,0f,-40f,1))
    }
    @Test fun aHardFlingSkipsAStop(){
        assertEquals(3,release(200f,3000f,50f,1))
        assertEquals(1,release(680f,-2600f,-20f,3))
    }
    @Test fun belowTheTabTheBarCloses(){
        assertEquals(-1,release(10f,0f,-140f,1))
        assertEquals(-1,release(20f,-50f,-20f,0))
        assertEquals(-1,release(28f,-1500f,-5f,0))
    }
    @Test fun aBarThatCannotCloseStopsAtTheTab(){
        assertEquals(0,release(10f,0f,-140f,1,closable=false))
    }
    @Test fun fromCompactAFlingDownLandsOnTheTabNotClosed(){
        assertEquals(0,release(120f,-1200f,-30f,1))
    }
}
