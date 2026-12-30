package nz.ridgeline.nativeapp

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The route open when Record was pressed, followed while recording: how far along it the
 * walk is, and what is left to the next hut or its end. [line] is its elevation profile
 * (heights null when the map had none), [huts] their distances along it. Fed every fix in
 * order, so a recording read back from disk ends up at the same place. Pure Kotlin, unit tested. */
internal class RouteGuide(val id:String,val name:String,val line:List<NativeGeo.ProfilePoint>,val huts:List<Pair<Double,String>>){
    val length=line.lastOrNull()?.distance?:0.0
    // Local metres (equirectangular about the route).
    private val kx=METRES*cos(Math.toRadians(if(line.isEmpty())0.0 else line.sumOf{it.point.latitude}/line.size))
    private val xs=DoubleArray(line.size){line[it].point.longitude*kx}
    private val ys=DoubleArray(line.size){line[it].point.latitude*METRES}
    /** Metres along the line as drawn; null until the walk has reached it. */
    var along:Double?=null;private set
    /** Walked from its end to its start. */
    var back=false;private set
    /** Metres from the line at the last fix. */
    var away=0.0;private set
    private var furthest=0.0;private var px=0.0;private var py=0.0;private var moved=false
    /** Metres done in the direction walked. */
    val done get()=along?.let{if(back)length-it else it}
    /** It has heights to draw a graph from. */
    val measured=line.count{it.height!=null}>=2
    /** On the route at the last fix, not off to its side. */
    val on get()=along!=null&&away<=REACH
    fun move(p:Coordinate){
        if(line.size<2)return
        val x=p.longitude*kx;val y=p.latitude*METRES
        val step=if(moved)hypot(x-px,y-py) else 0.0;px=x;py=y;moved=true
        val was=along;val expected=was?.let{it+if(back)-step else step}
        var near=Double.MAX_VALUE;var best=Double.MAX_VALUE;var at=0.0
        for(i in 1 until line.size){
            val dx=xs[i]-xs[i-1];val dy=ys[i]-ys[i-1];val len=dx*dx+dy*dy
            val t=if(len>0)(((x-xs[i-1])*dx+(y-ys[i-1])*dy)/len).coerceIn(0.0,1.0) else 0.0
            val d=hypot(xs[i-1]+dx*t-x,ys[i-1]+dy*t-y);near=min(near,d)
            if(d>REACH)continue
            val m=line[i-1].distance+(line[i].distance-line[i-1].distance)*t
            // Where the line passes the same place twice (there and back, a switchback), the pass
            // that carries on from the last fix; at first, the earlier one.
            val cost=d+if(expected==null)m*.001 else min(abs(m-expected)*.5,JUMP)
            if(cost<best){best=cost;at=m}
        }
        away=near;if(best==Double.MAX_VALUE)return
        along=at
        if(was==null){back=ends(p,true)<ENDS&&ends(p,true)<ends(p,false);furthest=done!!;return}
        // Off a loop's start towards its end: the loop walked the other way round.
        if(!back&&was<REACH&&at>length-2*REACH&&length>6*REACH){back=true;furthest=done!!;return}
        val now=done!!
        if(abs(at-was)>step*3+REACH)furthest=now // a short cut, or back on the line further along
        furthest=max(furthest,now)
        // Turned round: what is ahead now is the way back.
        if(furthest-now>TURN){back=!back;furthest=done!!}
    }
    private fun ends(p:Coordinate,last:Boolean)=FieldGeo.meters(p,(if(last)line.last() else line.first()).point)
    /** What the card says is ahead: a hut or the end ([name]), and how far ([note]). */
    data class Ahead(val name:String,val note:String)
    fun ahead():Ahead{
        val at=done
        if(at==null)return Ahead(name,if(moved)"${short(away)} to the route" else "Finding GPS…")
        val stops=huts.map{(if(back)length-it.first else it.first) to it.second}.sortedBy{it.first}
        // A hut at the end is the end.
        val end=stops.lastOrNull{length-it.first<=END_HUT}?.second?:name
        val next=stops.firstOrNull{it.first>at+PASSED&&length-it.first>END_HUT}
        val to=next?.first?:length;val title=next?.second?:end
        if(away>REACH)return Ahead(title,"${short(away)} off the route")
        if(to-at<=ARRIVED)return Ahead(title,"You’re there")
        val section=NativeGeo.section(line,along!!,if(back)length-to else to)
        val climb=section?.takeIf{it.complete}?.let{((if(back)it.descent else it.ascent)/10).roundToInt()*10}?:0
        return Ahead(title,if(climb>0)"${short(to-at)} · ${FieldGeo.height(climb.toDouble())} up to go" else "${short(to-at)} to go")
    }
    /** Its profile in the direction walked. */
    fun walked()=if(!back)line else line.asReversed().map{it.copy(distance=length-it.distance)}
    /** The line still ahead, from the nearest place on it; all of it until the walk reaches it. */
    fun rest():List<Coordinate>{
        val at=done?:return line.map{it.point};val way=walked();val i=way.indexOfFirst{it.distance>at};if(i<=0)return if(i<0)emptyList() else way.map{it.point}
        val a=way[i-1];val b=way[i];val k=(at-a.distance)/(b.distance-a.distance)
        return listOf(Coordinate(a.point.longitude+(b.point.longitude-a.point.longitude)*k,a.point.latitude+(b.point.latitude-a.point.latitude)*k))+way.drop(i).map{it.point}
    }
    fun encode()=buildString{append("#1\n$id\n${name.replace('\n',' ')}\n")
        append(huts.joinToString("\t"){"${it.first}|${it.second.replace('\t',' ').replace('\n',' ')}"});append('\n')
        for(p in line)append("${p.point.longitude},${p.point.latitude},${p.distance},${p.height?:""}\n")}
    companion object{
        private const val METRES=111_320.0
        /** On the route: tracks on the map can be a good way from where they are walked. */
        const val REACH=150.0
        /** The most a break in the way along the line counts against it, in metres off the line. */
        private const val JUMP=60.0
        private const val TURN=300.0;private const val ENDS=500.0;private const val END_HUT=300.0
        private const val PASSED=100.0;private const val ARRIVED=50.0
        /** "4.6 km", "320 m" (to 10 m: it is read at a glance). */
        fun short(m:Double)=if(m<995)"${(m/10).roundToInt()*10} m" else String.format(java.util.Locale.ROOT,"%.1f km",m/1000)
        /** A route whose heights are not to hand: its line alone. */
        fun flat(points:List<Coordinate>):List<NativeGeo.ProfilePoint>{var d=0.0
            return points.mapIndexed{i,p->if(i>0)d+=NativeGeo.distance(points[i-1],p);NativeGeo.ProfilePoint(p,d)}}
        fun decode(text:String):RouteGuide?{
            val rows=text.split('\n');if(rows.size<6||rows[0]!="#1")return null
            val huts=rows[3].split('\t').mapNotNull{h->val k=h.indexOf('|');if(k<0)null else h.substring(0,k).toDoubleOrNull()?.let{it to h.substring(k+1)}}
            val line=rows.drop(4).mapNotNull{r->val v=r.split(',');if(v.size<4)return@mapNotNull null
                NativeGeo.ProfilePoint(Coordinate(v[0].toDoubleOrNull()?:return@mapNotNull null,v[1].toDoubleOrNull()?:return@mapNotNull null),v[2].toDoubleOrNull()?:return@mapNotNull null,v[3].toDoubleOrNull())}
            return if(line.size<2)null else RouteGuide(rows[1],rows[2],line,huts)
        }
    }
}

/** What the lock screen says while recording: the notification here, the Live Activity on
 * iPhone. [graph]: heights as 0–100 of the card's graph (empty: none yet), walked up to [done]. */
internal class RecordingCard(val title:String,val note:String,val graph:IntArray,val done:Float){
    companion object{
        const val COLUMNS=80
        /** Ground flatter than this is not drawn as mountains. */
        private const val LEAST=120.0
        /** [position]: the grid reference may show (Map layers > Advanced). */
        fun of(paused:Boolean,fixes:List<TrackFix>,guide:RouteGuide?,position:Boolean):RecordingCard{
            val ahead=guide?.ahead()
            val planned=if(guide!=null&&guide.done!=null)graph(guide.walked()) else IntArray(0)
            val title=ahead?.name?:if(paused)"Recording paused" else "Recording"
            val note=when{ahead!=null->if(paused)"Paused · ${ahead.note}" else ahead.note
                fixes.isEmpty()->"Finding GPS…"
                position->NzGrid.topo50(fixes.last().point)?:""
                else->""}
            if(planned.isNotEmpty())return RecordingCard(title,note,planned,(guide!!.done!!/guide.length).toFloat().coerceIn(0f,1f))
            return RecordingCard(title,note,graph(TrackLog.profile(fixes)),1f)
        }
        /** [profile] evenly spaced over the card's width; empty with too little to draw. */
        fun graph(profile:List<NativeGeo.ProfilePoint>):IntArray{
            val known=profile.filter{it.height!=null};val length=(profile.lastOrNull()?.distance?:0.0)-(profile.firstOrNull()?.distance?:0.0)
            if(length<50||known.size<2||known.size<profile.size*8/10)return IntArray(0)
            val first=profile.first().distance
            val heights=DoubleArray(COLUMNS){NativeGeo.profileAt(known,first+length*it/(COLUMNS-1))!!.height!!}
            val low=heights.min();val span=max(heights.max()-low,LEAST)
            return IntArray(COLUMNS){floor((heights[it]-low)/span*100+.5).toInt()}
        }
    }
}
