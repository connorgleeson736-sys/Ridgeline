package nz.ridgeline.nativeapp

import java.io.IOException
import org.junit.Assert.*
import org.junit.Test

class RecordingTest{
    private fun at(i:Int)=Coordinate(170.10+i*.001,-43.70) // about 80 m a step
    private fun fix(i:Int,seconds:Long,height:Double?=700.0+i,gap:Boolean=false)=TrackFix(at(i),height,1_700_000_000_000+seconds*1000,5f,gap)
    private fun log(fixes:List<TrackFix>,elapsed:Long=600_000)=TrackLog(1_700_000_000_000,elapsed,fixes,TrackLog.markOf(fixes.map{it.point}))
    @Test fun theDrawnLineStaysShortAndTrue(){
        val fixes=(0 until 5000).map{TrackFix(Coordinate(170.1+it*.00005,-43.7+Math.sin(it/40.0)*.0005),null,1000L+it,5f,false)}
        val line=RecordedLine();for(n in 1..fixes.size step 7)line.of(fixes.subList(0,n))
        val drawn=line.of(fixes)
        assertTrue(drawn.size<1900);assertEquals(fixes.first().point,drawn.first());assertEquals(fixes.last().point,drawn.last())
        fun length(l:List<Coordinate>)=l.zipWithNext{a,b->FieldGeo.meters(a,b)}.sum()
        assertEquals(length(fixes.map{it.point}),length(drawn),length(drawn)*.02)
        assertEquals(listOf(at(0),at(1)),line.of(listOf(fix(0,0),fix(1,60)))) // a new recording starts again
    }
    @Test fun movingTimeLeavesOutRests(){
        // 60 s a step (1.3 m/s), then a 20-minute rest over one step, then on.
        val l=log(listOf(fix(0,0),fix(1,60),fix(2,120),fix(3,1320),fix(4,1380)),1_380_000)
        assertEquals(180_000L,l.moving);assertEquals(4*FieldGeo.meters(at(0),at(1)),l.distance,.5);assertEquals("1 h 01 min",TrackLog.time(3_660_000))
    }
    @Test fun thePauseIsNotWalked(){
        val l=log(listOf(fix(0,0),fix(1,60),fix(5,90,gap=true),fix(6,150)))
        assertEquals(120_000L,l.moving);assertEquals(2*FieldGeo.meters(at(0),at(1)),l.distance,.5)
    }
    @Test fun fileKeepsEverythingAndSkipsACutOffLine(){
        val l=log(listOf(fix(0,0),fix(1,60,null),fix(2,120,gap=true)))
        val back=TrackLog.decode(l.encode()+"170.1,-43.")!!
        assertEquals(3,back.fixes.size);assertNull(back.fixes[1].altitude);assertTrue(back.fixes[2].gap);assertEquals(l.fixes[2].time,back.fixes[2].time)
        assertTrue(back.matches(l.fixes.map{it.point}));assertFalse(back.matches(listOf(at(0),at(1))));assertEquals(l.elapsed,back.elapsed)
        assertNull(TrackLog.decode("170.1,-43.7,,1,5"))
    }
    @Test fun gpxHasHeightsTimesAndASegmentAStretch(){
        val l=log(listOf(fix(0,0),fix(1,60),fix(2,120,gap=true),fix(3,180)))
        val text=String(l.gpx("A & B"),Charsets.UTF_8)
        assertTrue(text.contains("<ele>700.0</ele><time>2023-11-14T22:13:20Z</time>"));assertEquals(3,text.split("<trkseg>").size);assertTrue(text.contains("A &amp; B"))
        val back=GpxCodec.decode(text.toByteArray(),"x.gpx");assertEquals("A & B",back.name);assertEquals(l.fixes.map{it.point},back.points)
    }
    @Test fun theProfileKeepsTheRecordingsHeightsAndTimes(){
        val step=FieldGeo.meters(at(0),at(1))
        val l=log(listOf(fix(0,0),fix(1,60),fix(3,600,gap=true),fix(4,660)))
        // While recording: what was walked, without the way across the pause.
        val live=TrackLog.profile(l.fixes);assertEquals(2*step,live.last().distance,.5);assertEquals(704.0,live.last().height!!,.01)
        // Saved: along the route's own line, pause and all.
        val saved=l.profile(1000.0)!!;assertEquals(1000.0,saved.last().distance,.001);assertEquals(l.fixes.map{it.time},saved.map{it.time})
        val half=NativeGeo.profileAt(saved,saved[1].distance/2)!!;assertEquals(l.fixes[0].time+30_000.0,half.time!!.toDouble(),2.0);assertEquals(700.5,half.height!!,.01)
        assertNull(log(listOf(fix(0,0,null),fix(1,60,null),fix(2,120))).profile(100.0))
    }
    @Test fun heightsAreEvenedOutButASlopeStaysOne(){
        // 2 m a fix, climbing 1 in 5, the GPS a metre out either way.
        val fixes=(0..200).map{TrackFix(Coordinate(170.1,-43.7+it*.000018),500+it*.4+(if(it%2==0)1 else -1),1000L*it,5f)}
        val p=TrackLog.profile(fixes);assertEquals(501.0,p.first().height!!,.01);for(i in 20..180)assertEquals(500+i*.4,p[i].height!!,.2)
        assertEquals(80.0,TrackLog(0,1,fixes,0).ascent,6.0)
    }
    @Test fun speedIsEvenAndNeverAcrossAPause(){
        val step=FieldGeo.meters(at(0),at(1))
        // 80 m a minute; a 20-minute rest over one step; a pause; then 80 m in 10 s.
        val s=TrackLog.speeds(listOf(fix(0,0),fix(1,60),fix(2,1260),fix(3,1320),fix(9,1400,gap=true),fix(10,1410)))
        assertEquals(step/60,s[0]!!,.01);assertEquals(2*step/1260,s[1]!!,.01);assertEquals(step/60,s[3]!!,.01)
        assertEquals(step/10,s[4]!!,.01);assertEquals(step/10,s[5]!!,.01)
        assertNull(TrackLog.speeds(listOf(fix(0,0),fix(1,60,gap=true)))[1])
        // A fix a second at 1.5 m/s, the GPS 1 m out along the way: still about 1.5.
        val noisy=(0..300).map{TrackFix(Coordinate(170.1,-43.7+(it*1.5+(if(it%4<2)1 else -1)*.3)/111_195),700.0,1000L*it,5f)}
        for(v in TrackLog.speeds(noisy).drop(20).dropLast(20))assertEquals(1.5,v!!,.12)
        val p=TrackLog.profile(noisy);assertEquals(p[50].speed!!,NativeGeo.profileAt(p,p[50].distance)!!.speed!!,.001)
    }
    @Test fun climbsCountOnceTheyAreReal(){
        val l=log(listOf(fix(0,0,700.0),fix(1,60,703.0),fix(2,120,710.0),fix(3,180,708.0),fix(4,240,700.0)))
        assertEquals(10.0,l.ascent,.001);assertEquals(10.0,l.descent,.001);assertEquals(710.0,l.highest!!,.001)
    }
    @Test fun anEditedLineKeepsWhatWasRecordedThere(){
        val l=log(listOf(fix(0,0),fix(1,60),fix(2,120)));val moved=Coordinate(170.1015,-43.701)
        val text=String(l.gpx("Walk",listOf(at(0),moved,at(2)))!!,Charsets.UTF_8)
        assertEquals(2,text.split("<time>").size-1);assertTrue(text.contains("<ele>702.0</ele><time>2023-11-14T22:15:20Z</time>"));assertEquals(3,GpxCodec.decode(text.toByteArray(),"x.gpx").points.size)
        assertFalse(String(l.gpx("Back",listOf(at(2),at(1),at(0)))!!,Charsets.UTF_8).contains("<time>"));assertNull(l.gpx("Elsewhere",listOf(moved)))
    }
    @Test fun paceReads(){assertEquals("12:30 /km",TrackLog.pace(1000/750.0))}
    @Test fun downloadsWaitOutWhatPasses(){
        assertEquals(30_000L,DownloadRetry.wait(TileHttpException(429),0));assertEquals(300_000L,DownloadRetry.wait(TileHttpException(429),9))
        assertNull(DownloadRetry.wait(TileHttpException(404),0));assertNull(DownloadRetry.wait(TileHttpException(403),0))
        assertEquals(3_000L,DownloadRetry.wait(TileHttpException(503),0));assertNull(DownloadRetry.wait(TileHttpException(503),5))
        assertEquals(60_000L,DownloadRetry.wait(java.net.UnknownHostException("x"),20));assertNull(DownloadRetry.wait(IOException("x"),65))
        assertNull(DownloadRetry.wait(IOException("write failed: ENOSPC (No space left on device)"),0));assertTrue(DownloadRetry.storageFull(RuntimeException(IOException("No space left on device"))))
    }
    @Test fun roughFixesDoNotMoveTheDot(){
        assertFalse(LocationRules.better(5f,900f,1000,false));assertTrue(LocationRules.better(900f,5f,1000,false));assertTrue(LocationRules.better(5f,900f,20_000,false))
        assertTrue(LocationRules.better(5f,40f,1000,true));assertFalse(LocationRules.better(5f,5f,-500,true))
    }
    @Test fun axisNumbersAreRound(){
        assertEquals(listOf(0.0,1000.0,2000.0,3000.0),Axis.ticks(0.0,3940.0,4));assertEquals(listOf(2000.0,2250.0,2500.0),Axis.ticks(1900.0,2510.0,3).filter{it>=2000})
        assertEquals("1.5",Axis.kilometres(1500.0,500.0));assertEquals("2",Axis.kilometres(2000.0,1000.0));assertEquals("0.25",Axis.kilometres(250.0,250.0));assertTrue(Axis.ticks(5.0,5.0,3).isEmpty())
    }
    @Test fun paidTimeKeepsTheAppOpen(){
        val day=86_400_000L;val bought=1_700_000_000_000L
        val until=Entitlement.paidUntil(bought,bought+40*day,true);assertEquals(366.0,(until-bought)/day.toDouble(),1.0)
        assertTrue(Entitlement.trusted(Entitlement.Stored(true,bought+40*day,until),bought+100*day));assertFalse(Entitlement.trusted(Entitlement.Stored(true,bought+40*day,until),bought+400*day))
        assertEquals(61.0,(Entitlement.paidUntil(bought,bought+40*day,false)-bought)/day.toDouble(),1.5)
    }
}
