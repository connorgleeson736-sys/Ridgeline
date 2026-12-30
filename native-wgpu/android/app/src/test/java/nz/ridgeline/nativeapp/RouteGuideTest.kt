package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

class RouteGuideTest{
    private val step=NativeGeo.distance(at(0.0),at(1.0))
    /** About 80.5 m a unit along; [off] metres to the side. */
    private fun at(i:Double,off:Double=0.0)=Coordinate(170.10+i*.001,-43.70+off/111_320)
    private fun line(vararg way:Pair<Double,Double>):List<NativeGeo.ProfilePoint>{ // (place, height) corners, 10 pieces a unit
        val p=ArrayList<Pair<Coordinate,Double>>()
        for((a,b) in way.toList().zipWithNext()){val n=Math.abs((b.first-a.first)*10).toInt();for(k in 0 until n)p.add(at(a.first+(b.first-a.first)*k/n) to a.second+(b.second-a.second)*k/n)}
        p.add(at(way.last().first) to way.last().second);val d=RouteGuide.flat(p.map{it.first})
        return d.mapIndexed{i,q->q.copy(height=p[i].second)}
    }
    /** 100 units (8 km): up 1,000 m to the middle, down 800, with a hut at 30 and one just short of the end. */
    private fun pass()=RouteGuide("r","The Pass",line(0.0 to 500.0,50.0 to 1500.0,100.0 to 700.0),listOf(30*step to "Mid Hut",99*step to "End Hut"))
    private fun RouteGuide.walk(from:Double,to:Double,off:Double=0.0){var i=from;while(if(to>from)i<=to else i>=to){move(at(i,off));i+=if(to>from).25 else -.25}}
    @Test fun saysWhatIsLeftToTheNextHutThenTheEnd(){
        val g=pass();assertEquals(RouteGuide.Ahead("The Pass","Finding GPS…"),g.ahead())
        g.walk(0.0,10.0,40.0);assertEquals(10*step,g.done!!,3.0);assertEquals(RouteGuide.Ahead("Mid Hut","1.6 km · 400 m up to go"),g.ahead())
        g.walk(10.25,40.0);assertEquals(RouteGuide.Ahead("End Hut","4.8 km · 200 m up to go"),g.ahead())
        g.walk(40.25,60.0);assertEquals("3.2 km to go",g.ahead().note)
        g.walk(60.25,100.0);assertEquals(RouteGuide.Ahead("End Hut","You’re there"),g.ahead())
    }
    @Test fun walkedFromItsEnd(){
        val g=pass();g.walk(100.0,80.0);assertTrue(g.back);assertEquals(20*step,g.done!!,1.0)
        assertEquals(RouteGuide.Ahead("Mid Hut","4.0 km · 480 m up to go"),g.ahead())
        assertEquals(700.0,g.walked().first().height!!,1e-6);assertEquals(0.0,g.walked().first().distance,1e-6);assertEquals(g.length,g.walked().last().distance,1e-6)
        g.walk(79.75,20.0);assertEquals(RouteGuide.Ahead("The Pass","1.6 km to go"),g.ahead())
    }
    @Test fun turningRoundPointsBack(){
        val g=pass();g.walk(0.0,40.0);g.walk(39.75,37.0);assertFalse(g.back) // a few steps back is not turning round
        g.walk(36.75,34.0);assertTrue(g.back);assertEquals(RouteGuide.Ahead("Mid Hut","320 m to go"),g.ahead())
    }
    @Test fun thereAndBackKeepsItsPlace(){
        val g=RouteGuide("r","Hut and back",line(0.0 to 500.0,40.0 to 900.0,0.0 to 500.0),listOf(40*step to "Hut"))
        g.walk(0.0,20.0);assertEquals(20*step,g.done!!,2.0);assertEquals("Hut",g.ahead().name)
        g.walk(20.25,40.0);g.walk(39.75,20.0);assertFalse(g.back);assertEquals(60*step,g.done!!,2.0);assertEquals(RouteGuide.Ahead("Hut and back","1.6 km to go"),g.ahead())
    }
    @Test fun loopTheOtherWayRound(){
        val ring=(0..200).map{val a=it/200.0*2*Math.PI;Coordinate(170.1+.01*Math.sin(a),-43.7+.0075*Math.cos(a))}
        val g=RouteGuide("r","Loop",RouteGuide.flat(ring),emptyList());for(i in 0..50)g.move(ring[i]);assertFalse(g.back);assertEquals(.25,g.done!!/g.length,.02)
        val h=RouteGuide("r","Loop",RouteGuide.flat(ring),emptyList());for(i in 0..50)h.move(ring[200-i]);assertTrue(h.back);assertEquals(.25,h.done!!/h.length,.02)
        assertEquals("${RouteGuide.short(h.length-h.done!!)} to go",h.ahead().note) // no heights: distance alone
    }
    @Test fun beforeAndOffTheRoute(){
        val g=pass();assertTrue(g.measured);assertFalse(RouteGuide("r","n",RouteGuide.flat(listOf(at(0.0),at(1.0))),emptyList()).measured)
        g.move(at(10.0,1200.0));assertNull(g.done);assertFalse(g.on);assertEquals("1.2 km to the route",g.ahead().note)
        g.walk(10.0,20.0);g.move(at(21.0,320.0));assertEquals(RouteGuide.Ahead("Mid Hut","320 m off the route"),g.ahead());assertFalse(g.on);assertEquals(20*step,g.done!!,2.0)
        g.move(at(60.0));assertTrue(g.on);assertEquals(60*step,g.done!!,2.0);assertFalse(g.back) // back on it further along
    }
    @Test fun keptOnDisk(){
        val g=pass();val h=RouteGuide.decode(g.encode())!!
        assertEquals(g.line,h.line);assertEquals(g.huts,h.huts);assertEquals("The Pass",h.name);assertEquals("r",h.id)
        assertNull(RouteGuide.decode(""));assertNull(RouteGuide.decode("#1\nr\nThe Pass\n"))
        assertEquals(emptyList<Any>(),RouteGuide.decode(RouteGuide("r","n",RouteGuide.flat(listOf(at(0.0),at(1.0))),emptyList()).encode())!!.huts)
    }
    @Test fun theCard(){
        fun fix(i:Double,h:Double?=700.0+i)=TrackFix(at(i),h,1_700_000_000_000+(i*60_000).toLong(),5f)
        val fixes=(0..40).map{fix(it/2.0)}
        val g=pass();for(f in fixes)g.move(f.point)
        val c=RecordingCard.of(false,fixes,g,true)
        assertEquals("Mid Hut",c.title);assertEquals(.2f,c.done,.001f);assertEquals(RecordingCard.COLUMNS,c.graph.size)
        assertEquals(0,c.graph.first());assertTrue(c.graph.max() in 99..100);assertEquals(20,c.graph.last())
        assertTrue(RecordingCard.of(true,fixes,g,true).note.startsWith("Paused · "))
        val plain=RecordingCard.of(false,fixes,null,true);assertEquals("Recording",plain.title);assertEquals(NzGrid.topo50(fixes.last().point),plain.note);assertEquals(1f,plain.done,0f)
        assertTrue(plain.graph.last()<25) // 20 m of climb is not a mountain
        assertEquals("",RecordingCard.of(false,fixes,null,false).note);assertEquals("Finding GPS…",RecordingCard.of(false,emptyList(),null,true).note)
        assertEquals(0,RecordingCard.of(false,(0..5).map{fix(it.toDouble(),null)},null,true).graph.size)
    }
}
