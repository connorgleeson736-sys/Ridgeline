package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

/** The recording card's small map: what it shows (CardMap). */
class CardMapTest{
    private val here=Coordinate(169.05,-44.18)
    private val none=emptyList<Coordinate>()
    /** Metres over the map's height. */
    private fun CardMap.View.span()=h*scale*40_075_016.686*Math.cos(Math.toRadians(here.latitude))
    @Test fun showsAboutAKilometreThenMore(){
        for((step,m) in listOf(0 to 1000.0,1 to 2500.0)){val v=CardMap.view(here,none,none,none,step,190.0,190.0)
            assertEquals(m,v.span(),m*.01);assertEquals(95.0,v.px(here),1e-6);assertEquals(95.0,v.py(here),1e-6)}
    }
    @Test fun makesRoomForWhatIsAhead(){
        val east=listOf(here,Coordinate(169.10,-44.18));val v=CardMap.view(here,east,east,none,0,190.0,190.0)
        assertEquals(190*.3,v.px(here),2.0);assertEquals(95.0,v.py(here),1.0)
        // A turn close by: towards where the route goes, not where it ends.
        val bend=listOf(here,Coordinate(169.05,-44.176),Coordinate(169.20,-44.176));val b=CardMap.view(here,bend,bend,none,0,190.0,190.0)
        assertTrue(b.py(here)>95+20);assertEquals(95.0,b.px(here),2.0)
        // Never so far that a shallower cut of the picture loses the dot.
        assertTrue(b.py(here)<=190*.7+.01)
    }
    @Test fun showsTheWholeRouteAndYou(){
        val route=listOf(Coordinate(169.0,-44.25),Coordinate(169.1,-44.15));val v=CardMap.view(here,route,route,none,2,190.0,190.0)
        for(p in route+here){assertTrue(v.px(p) in 5.0..185.0);assertTrue(v.py(p) in 5.0..185.0)}
        // No route: the walk so far. A short one is not shown closer than the first step.
        val s=CardMap.view(here,none,none,listOf(here,Coordinate(169.0501,-44.18)),2,190.0,190.0);assertEquals(1000.0,s.span(),20.0)
        // Te Araroa: about where you are.
        val long=listOf(Coordinate(172.7,-34.4),Coordinate(168.3,-46.6));val t=CardMap.view(here,long,long,none,2,190.0,190.0)
        assertEquals(60_000.0,t.span(),700.0);assertEquals(95.0,t.px(here),1e-6)
    }
    @Test fun readsTheTilesUnderItYoursFirst(){
        val v=CardMap.view(here,none,none,none,0,190.0,190.0);assertEquals(16,v.zoom(3.0));assertEquals(16,v.zoom(2.75));assertEquals(15,CardMap.view(here,none,none,none,1,190.0,190.0).zoom(3.0))
        val n=1 shl 16;val t=v.tiles(16,here)
        assertEquals((CardMap.x(here)*n).toInt() to (CardMap.y(here)*n).toInt(),t.first())
        assertEquals(t.size,t.toSet().size);assertTrue(t.size in 4..16)
        assertTrue(t.minOf{it.first}<=(v.x-95*v.scale)*n&&t.maxOf{it.first}+1>=(v.x+95*v.scale)*n)
        assertTrue(t.minOf{it.second}<=(v.y-95*v.scale)*n&&t.maxOf{it.second}+1>=(v.y+95*v.scale)*n)
    }
    @Test fun theZoomButtonKeepsOffTheRoute(){
        val v=CardMap.view(here,none,none,none,0,190.0,190.0);fun p(x:Double,y:Double)=Coordinate((v.x+(x-95)*v.scale)*360-180,Math.toDegrees(Math.atan(Math.sinh(Math.PI*(1-2*(v.y+(y-95)*v.scale))))))
        assertFalse(CardMap.buttonRight(v,here,none));assertFalse(CardMap.buttonRight(v,here,listOf(here,p(180.0,189.0))));assertTrue(CardMap.buttonRight(v,here,listOf(here,p(10.0,189.0))))
        assertTrue(CardMap.buttonRight(v,p(20.0,180.0),listOf(p(20.0,180.0),p(180.0,180.0))))
    }
    @Test fun drawnAgainOnlyAfterAShortWalk(){
        fun sign(p:Coordinate,step:Int=0)=CardMap.signature(p,null,step,CardMap.view(p,none,none,none,step,190.0,190.0))
        val seen=(0..100).map{sign(Coordinate(169.05+it*.0000125,-44.18))}.toSet().size // 100 m
        assertTrue("$seen",seen in 2..4);assertNotEquals(sign(here),sign(here,1))
    }
    @Test fun theLineStillAhead(){
        val line=RouteGuide.flat((0..10).map{Coordinate(169.0+it*.001,-44.18)});val g=RouteGuide("r","R",line,emptyList())
        assertEquals(11,g.rest().size)
        g.move(Coordinate(169.0,-44.18));g.move(Coordinate(169.0025,-44.18));val left=g.rest()
        assertEquals(169.0025,left.first().longitude,1e-6);assertEquals(169.003,left[1].longitude,1e-9);assertEquals(9,left.size)
        for(i in 3..10)g.move(Coordinate(169.0+i*.001,-44.18));assertTrue(g.rest().size<=1)
        val back=RouteGuide("r","R",line,emptyList());back.move(Coordinate(169.01,-44.18));back.move(Coordinate(169.0075,-44.18))
        assertEquals(169.0,back.rest().last().longitude,1e-9);assertEquals(169.0075,back.rest().first().longitude,1e-6)
    }
}
