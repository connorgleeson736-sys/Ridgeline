package nz.ridgeline.nativeapp

import java.nio.charset.StandardCharsets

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

/** A saved recording as the GPS gave it: every fix with its time and height, kept beside the
 * route made from it (a route holds its line only). [elapsed]: without the pauses. [mark]:
 * the route's line as it was saved, so the times are not shown for a line since edited. */
internal class TrackLog(val started:Long,val elapsed:Long,val fixes:List<TrackFix>,val mark:Long){
    /** Time on the move: legs slower than about 1 km/h (a rest, or the GPS wandering) are left out. */
    val moving:Long;val distance:Double
    init{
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
    fun encode()=buildString{append("#1,$started,$elapsed,$mark\n");for(f in fixes){append(f.line());append('\n')}}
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
        /** The GPX of a saved route: its recording with heights and times while the line is as recorded. */
        fun gpxOf(context:android.content.Context,route:String?,name:String,points:List<Coordinate>):ByteArray =
            route?.let{read(context,it)}?.takeIf{it.matches(points)&&it.fixes.size>=2}?.gpx(name.trim().ifEmpty{"Mountain route"})?:GpxCodec.encode(name,points)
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
