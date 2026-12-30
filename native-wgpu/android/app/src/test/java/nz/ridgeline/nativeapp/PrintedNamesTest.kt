package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

/** Taps on the names NZ Topo prints: a level hut name, and a track's word sloping up at 45°. */
class PrintedNamesTest{
    private val names=PrintedNames.parse("1000\t2000\t100\t20\t0\t1070\t2000\tMueller Hut\n1000\t2100\t100\t20\t-45\t1020\t2120\nbroken\n")
    private fun at(x:Double,y:Double,zoom:Double=14.0,margin:Double=6.0)=names.at(x/8388608,y/8388608,zoom,margin)
    @Test fun aNameIsTappedOnItsBox(){
        assertEquals("Mueller Hut",at(1045.0,2008.0)!!.hut);assertEquals("Mueller Hut",at(1055.0,2000.0)!!.hut)
        assertNull(at(1060.0,2000.0));assertNull(at(1000.0,2030.0))
        assertEquals(1070/8388608.0*360-180,at(1000.0,2000.0)!!.at.longitude,1e-9)
    }
    @Test fun aSlopingWordFollowsItsSlope(){
        assertNotNull(at(1032.0,2068.0));assertNull(at(1032.0,2068.0)!!.hut);assertNull(at(1032.0,2132.0))
    }
    @Test fun aFingerReachesFurtherOnTheGroundFromFurtherOut(){
        assertNull(at(1070.0,2000.0));assertNotNull(at(1070.0,2000.0,12.0))
    }
}
