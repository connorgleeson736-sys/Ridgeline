package nz.ridgeline.nativeapp

import java.nio.charset.StandardCharsets
import kotlin.math.max
import kotlin.math.min

/** One GPS fix of a recording. [gap]: the first one after a pause (the way to it was not recorded). */
internal class TrackFix(val point:Coordinate,val altitude:Double?,val time:Long,val accuracy:Float,val gap:Boolean=false){
    fun line()="${point.longitude},${point.latitude},${altitude?:""},$time,$accuracy${if(gap)",1" else ""}"
    companion object{
        /** A line of the recording file; null for one cut short (the phone went off part way). */
        fun parse(line:String):TrackFix?{
            val v=line.split(',');if(v.size<5)return null
            return TrackFix(Coordinate(v[0].toDoubleOrNull()?:return null,v[1].toDoubleOrNull()?:return null),v[2].toDoubleOrNull(),v[3].toLongOrNull()?:return null,v[4].toFloatOrNull()?:return null,v.getOrNull(5)=="1")
        }
    }
}

/** Metres climbed and dropped, counting a climb only once it passes [STEP] (GPS heights wander by metres). */
internal class Climb{
    var up=0.0;private set
    var down=0.0;private set
    private var base:Double?=null
    /** A break in the line: the height across it was not walked. */
    fun rest(){base=null}
    fun add(h:Double){val b=base
        if(b==null)base=h else if(h-b>=STEP){up+=h-b;base=h}else if(b-h>=STEP){down+=b-h;base=h}}
    private companion object{const val STEP=4.0}
}

/** A saved recording as the GPS gave it: every fix with its time and height, kept beside the
 * route made from it (a route holds its line only). [elapsed]: without the pauses. [mark]:
 * the route's line as it was saved, so the times are not shown for a line since edited. */
internal class TrackLog(val started:Long,val elapsed:Long,val fixes:List<TrackFix>,val mark:Long){
    /** Time on the move: legs slower than about 1 km/h (a rest, or the GPS wandering) are left out. */
    val moving:Long;val distance:Double
    /** Climbed, dropped and the highest point, as recorded (null: no heights). */
    val ascent:Double;val descent:Double;val highest:Double?=fixes.mapNotNull{it.altitude}.maxOrNull()
    init{
        val climb=Climb();for((i,f) in fixes.withIndex()){if(i>0&&(f.gap||jump(fixes[i-1],f)))climb.rest();f.altitude?.let(climb::add)}
        ascent=climb.up;descent=climb.down
        var time=0L;var metres=0.0
        for(i in 1 until fixes.size){val a=fixes[i-1];val b=fixes[i]
            if(b.gap||jump(a,b))continue
            val m=FieldGeo.meters(a.point,b.point);val t=b.time-a.time;metres+=m
            if(t>0&&m/(t/1000.0)>=MOVING)time+=t}
        distance=metres;moving=minOf(time,elapsed)
    }
    /** Metres a second while moving, or null when there is too little to say. */
    val speed:Double? get()=if(moving>=10_000&&distance>=20)distance/(moving/1000.0) else null
    fun matches(points:List<Coordinate>)=mark==markOf(points)
    /** Its elevation profile along the saved line ([length] metres), or null when the GPS gave too few heights. */
    fun profile(length:Double):List<NativeGeo.ProfilePoint>?{
        val inside=fixes.filter{it.point.inNewZealand()}
        if(inside.size<2||inside.count{it.altitude!=null}<max(2,inside.size*8/10))return null
        return profile(inside,length)
    }
    /** "7 Dec 2026, 14:05–16:20". */
    fun dates():String{val day=java.text.SimpleDateFormat("d MMM yyyy",java.util.Locale.getDefault());val end=fixes.lastOrNull()?.time?:(started+elapsed)
        val a=java.util.Date(started);val b=java.util.Date(end)
        return "${day.format(a)}, ${clock(started)}–${if(day.format(a)!=day.format(b))day.format(b)+", " else ""}${clock(end)}"}
    fun encode()=buildString{append("#1,$started,$elapsed,$mark\n");for(f in fixes){append(f.line());append('\n')}}
    /** The GPX of its line since edited: each point still where a fix was keeps that fix's height
     * and time (no times when the line now runs another way); null when none is. */
    fun gpx(name:String,points:List<Coordinate>):ByteArray?{
        val at=HashMap<Coordinate,TrackFix>();for(f in fixes)at.putIfAbsent(f.point,f)
        val found=points.map{at[it]};val known=found.filterNotNull();if(known.isEmpty())return null
        val timed=known.zipWithNext().all{(a,b)->b.time>=a.time}
        val time=java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'",java.util.Locale.ROOT).apply{timeZone=java.util.TimeZone.getTimeZone("UTC")}
        val title=GpxCodec.escape(name)
        return buildString{
            append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>$title</name></metadata><trk><name>$title</name><trkseg>")
            for((p,f) in points.zip(found)){append("<trkpt lat=\"${p.latitude}\" lon=\"${p.longitude}\">")
                f?.altitude?.let{append("<ele>${String.format(java.util.Locale.ROOT,"%.1f",it)}</ele>")}
                if(f!=null&&timed)append("<time>${time.format(java.util.Date(f.time))}</time>")
                append("</trkpt>")}
            append("</trkseg></trk></gpx>")
        }.toByteArray(StandardCharsets.UTF_8)
    }
    /** The recording as GPX: a segment for each stretch between pauses, with heights and times. */
    fun gpx(name:String):ByteArray{
        val time=java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'",java.util.Locale.ROOT).apply{timeZone=java.util.TimeZone.getTimeZone("UTC")}
        fun stamp(t:Long)=time.format(java.util.Date(t))
        return buildString{
            append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>")
            append(GpxCodec.escape(name));append("</name><time>${stamp(started)}</time></metadata><trk><name>");append(GpxCodec.escape(name));append("</name><trkseg>")
            var last:TrackFix?=null
            for(f in fixes){if(!f.point.inNewZealand())continue
                last?.let{if(f.gap||jump(it,f))append("</trkseg><trkseg>")};last=f
                append("<trkpt lat=\"${f.point.latitude}\" lon=\"${f.point.longitude}\">")
                f.altitude?.let{append("<ele>${String.format(java.util.Locale.ROOT,"%.1f",it)}</ele>")}
                append("<time>${stamp(f.time)}</time></trkpt>")}
            append("</trkseg></trk></gpx>")
        }.toByteArray(StandardCharsets.UTF_8)
    }
    companion object{
        private const val MOVING=0.27
        /** Heights are evened out over this far either way: a GPS height wanders a metre or two a fix. */
        private const val EVEN=20.0
        /** The elevation profile of [fixes], with their times. Its distance is what was walked (no
         * pauses), or, given [length], the whole line's, fitted to it. */
        fun profile(fixes:List<TrackFix>,length:Double?=null):List<NativeGeo.ProfilePoint>{
            val n=fixes.size;val d=DoubleArray(n);val sum=DoubleArray(n+1);val count=IntArray(n+1)
            for(i in 0 until n){val f=fixes[i]
                if(i>0){val a=fixes[i-1];d[i]=d[i-1]+if(length==null&&(f.gap||jump(a,f)))0.0 else FieldGeo.meters(a.point,f.point)}
                sum[i+1]=sum[i]+(f.altitude?:0.0);count[i+1]=count[i]+if(f.altitude==null)0 else 1}
            val fit=if(length!=null&&n>0&&d[n-1]>0)length/d[n-1] else 1.0
            val speed=speeds(fixes);var lo=0;var hi=0
            return List(n){i->
                while(d[i]-d[lo]>EVEN)lo++;while(hi<n&&d[hi]-d[i]<=EVEN)hi++
                // As far either way, so that a steady slope stays itself right to its ends.
                val reach=min(i-lo,hi-1-i);val from=i-reach;val to=i+reach+1
                NativeGeo.ProfilePoint(fixes[i].point,d[i]*fit,if(fixes[i].altitude==null)null else (sum[to]-sum[from])/(count[to]-count[from]),fixes[i].time,speed[i])}
        }
        /** Speed is taken over this long either side of a fix (or to the fixes beside it when they
         * are further apart): from one fix to the next it is mostly the GPS wandering. */
        private const val SPEED_MILLIS=20_000L
        /** Metres a second at each fix, never across a pause; null where there is nothing to go by. */
        fun speeds(fixes:List<TrackFix>):List<Double?>{
            val n=fixes.size;val d=DoubleArray(n);val run=IntArray(n)
            for(i in 1 until n){val broken=fixes[i].gap||jump(fixes[i-1],fixes[i])
                run[i]=run[i-1]+if(broken)1 else 0;d[i]=d[i-1]+if(broken)0.0 else FieldGeo.meters(fixes[i-1].point,fixes[i].point)}
            var lo=0;var hi=0
            return List(n){i->
                while(lo<i&&(run[lo]!=run[i]||fixes[i].time-fixes[lo].time>SPEED_MILLIS))lo++
                hi=max(hi,i);while(hi+1<n&&run[hi+1]==run[i]&&fixes[hi+1].time-fixes[i].time<=SPEED_MILLIS)hi++
                val a=if(lo==i&&i>0&&run[i-1]==run[i])i-1 else lo;val b=if(hi==i&&i+1<n&&run[i+1]==run[i])i+1 else hi
                val t=fixes[b].time-fixes[a].time
                if(t>0)(d[b]-d[a])/(t/1000.0) else null}
        }
        /** "14:05". */
        fun clock(t:Long):String=java.text.SimpleDateFormat("HH:mm",java.util.Locale.ROOT).format(java.util.Date(t))
        /** Over a kilometre at more than 250 km/h: no one walked it. */
        fun jump(a:TrackFix,b:TrackFix):Boolean{
            val m=FieldGeo.meters(a.point,b.point);if(m<1000)return false
            val s=(b.time-a.time)/1000.0
            return s<=0||m/s>70
        }
        fun markOf(points:List<Coordinate>)=points.fold(points.size.toLong()){h,p->(h*31+p.longitude.toRawBits())*31+p.latitude.toRawBits()}
        fun decode(text:String):TrackLog?{
            val lines=text.lineSequence().iterator();if(!lines.hasNext())return null
            val head=lines.next().split(',');if(head.size<4||head[0]!="#1")return null
            return TrackLog(head[1].toLongOrNull()?:return null,head[2].toLongOrNull()?:return null,lines.asSequence().mapNotNull(TrackFix::parse).toList(),head[3].toLongOrNull()?:return null)
        }
        /** "14:38 /km". */
        fun pace(metresPerSecond:Double):String{val s=Math.round(1000/metresPerSecond);return String.format(java.util.Locale.ROOT,"%d:%02d /km",s/60,s%60)}
        /** "2 h 05 min" / "48 min". */
        fun time(millis:Long):String{val m=millis/60_000;return if(m>=60)String.format(java.util.Locale.ROOT,"%d h %02d min",m/60,m%60) else "$m min"}
        fun file(context:android.content.Context,route:String)=java.io.File(java.io.File(context.filesDir,"tracks"),"$route.csv")
        fun read(context:android.content.Context,route:String)=runCatching{file(context,route).takeIf{it.exists()}?.readText()?.let(::decode)}.getOrNull()
        /** The GPX of a saved route: its recording with heights and times (after an edit, for the points still as recorded). */
        fun gpxOf(context:android.content.Context,route:String?,name:String,points:List<Coordinate>):ByteArray =
            route?.let{read(context,it)}?.takeIf{it.fixes.size>=2}?.let{log->val title=name.trim().ifEmpty{"Mountain route"};if(log.matches(points))log.gpx(title) else log.gpx(title,points)}?:GpxCodec.encode(name,points)
    }
}

/** The recording's line for drawing, kept as it grows: what is behind is thinned once, a
 * stretch at a time, so a long day costs no more to draw than a short one. The saved route
 * keeps every fix. */
internal class RecordedLine{
    private var settled:List<Coordinate> = emptyList();private var upTo=0;private var first=0L
    fun of(fixes:List<TrackFix>):List<Coordinate>{
        val start=fixes.firstOrNull()?.time?:0L
        if(fixes.size<upTo||start!=first){settled=emptyList();upTo=0;first=start}
        while(fixes.size-upTo>STRETCH+LIVE){
            // Each stretch ends on the next one's first point, which that one adds.
            settled=settled+DocTracks.thin(fixes.subList(upTo,upTo+STRETCH+1).map{it.point},1.0).dropLast(1);upTo+=STRETCH
            if(settled.size>MOST)settled=DocTracks.simplify(settled,MOST/2)
        }
        return settled+fixes.subList(upTo,fixes.size).map{it.point}
    }
    private companion object{const val STRETCH=200;const val LIVE=50;const val MOST=1600}
}
