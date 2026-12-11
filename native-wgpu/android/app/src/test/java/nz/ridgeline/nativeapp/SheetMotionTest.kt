package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Test

/** Where every bottom bar settles when let go (SheetMotion.release), in dp at density 1. */
class SheetMotionTest {
    private val stops=intArrayOf(150,450,700) // compact, middle, full
    private fun release(shown:Float,speed:Float,moved:Float,level:Int,closable:Boolean=true)=SheetMotion.release(stops,shown,speed,moved,level,1f,closable)

    @Test fun aSlowReleaseSettlesAtTheNearestStop(){
        assertEquals(0,release(170f,0f,20f,0))
        assertEquals(1,release(430f,0f,-20f,1))
    }
    @Test fun aPullOf32DpMovesAtLeastOneStop(){
        assertEquals(1,release(200f,0f,50f,0))
        assertEquals(0,release(410f,0f,-40f,1))
    }
    @Test fun aHardFlingSkipsAStop(){
        assertEquals(2,release(200f,3000f,50f,0))
        assertEquals(0,release(680f,-2600f,-20f,2))
    }
    @Test fun aShortPullDownFromCompactSpringsBack(){
        assertEquals(0,release(130f,0f,-20f,0))
    }
    @Test fun aFirmPullOrFlingDownFromCompactCloses(){
        assertEquals(-1,release(95f,0f,-55f,0))
        assertEquals(-1,release(130f,-1500f,-20f,0))
        assertEquals(-1,release(60f,0f,-400f,1))
    }
    @Test fun aBarThatCannotCloseStaysAtCompact(){
        assertEquals(0,release(60f,0f,-90f,0,closable=false))
    }
}
