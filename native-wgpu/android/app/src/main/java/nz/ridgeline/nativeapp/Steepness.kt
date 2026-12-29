package nz.ridgeline.nativeapp

import kotlin.math.*

/** How steep a line is along its way (the website's steepness.js): one colour that runs from
 * green (flat) through yellow and orange to red (steep), up or down alike. The grade over
 * [WINDOW] metres about each sample, then evened over [SMOOTH], so a height that is a little
 * off (a track drawn a few metres from where it runs on a steep hillside) is not a pinch. */
internal object Steepness{
    /** Green at 0%, yellow at 10%, orange at 20%, red from 30%. */
    val STOPS=listOf(0 to intArrayOf(64,214,84),10 to intArrayOf(255,220,50),20 to intArrayOf(255,138,20),30 to intArrayOf(220,30,30))
    const val FULL=30.0
    /** Colours the map draws between the two ends: too close together to tell apart. */
    const val LEVELS=48
    private const val WINDOW=200.0;private const val SMOOTH=100.0
    /** What a dimmed part of the line is mixed half with. */
    private val DIM=intArrayOf(0x6f,0x67,0x5c)
    class At(val d:Double,val g:Double)
    class Run(val from:Double,var to:Double,val level:Int)
    /** A line to draw: [colors] (ARGB) is of the way from each point to the next. Alpha 0:
     * nothing there; 0x80: a dimmed part (the renderer draws it solid, without its edge). */
    class Painted(val points:List<Coordinate>,val colors:IntArray)

    private fun mix(grade:Double):IntArray{
        val g=min(FULL,abs(grade));val i=max(1,STOPS.indexOfFirst{it.first>=g});val (a,from)=STOPS[i-1];val (b,to)=STOPS[i]
        return IntArray(3){(from[it]+(to[it]-from[it])*(g-a)/(b-a)).roundToInt()}
    }
    private fun argb(alpha:Int,c:IntArray)=(alpha shl 24)or(c[0] shl 16)or(c[1] shl 8)or c[2]
    fun colour(grade:Double)=argb(255,mix(grade))
    fun levelColour(level:Int,dim:Boolean=false):Int{
        val c=mix((level+.5)/LEVELS*FULL)
        return if(dim)argb(0x80,IntArray(3){(c[it]+DIM[it])/2})else argb(255,c)
    }

    /** The samples in stretches without a missing height, each with its grade in per cent (up +, down -). */
    fun grades(samples:List<NativeGeo.ProfilePoint>):List<List<At>>{
        val out=ArrayList<List<At>>();var i=0
        while(i<samples.size){
            if(samples[i].height==null){i++;continue}
            var j=i;while(j<samples.size&&samples[j].height!=null)j++
            if(j-i>1)out.add(stretch(samples.subList(i,j)))
            i=j
        }
        return out
    }
    private fun stretch(s:List<NativeGeo.ProfilePoint>):List<At>{
        val first=s.first().distance;val last=s.last().distance
        /** The height at d between the points about it; asked for ever larger d. */
        class Reader{var i=1
            fun at(d:Double):Double{
                while(i<s.size-1&&s[i].distance<d)i++
                val a=s[i-1];val b=s[i];val t=((d-a.distance)/max(1e-9,b.distance-a.distance)).coerceIn(0.0,1.0)
                return a.height!!+(b.height!!-a.height)*t}}
        val behind=Reader();val ahead=Reader()
        val raw=DoubleArray(s.size){val d=s[it].distance;val lo=max(first,d-WINDOW/2);val hi=min(last,d+WINDOW/2);(ahead.at(hi)-behind.at(lo))/max(1e-9,hi-lo)*100}
        var a=0;var b=0;var sum=0.0
        return s.map{p->
            while(b<s.size&&s[b].distance<=p.distance+SMOOTH/2)sum+=raw[b++]
            while(s[a].distance<p.distance-SMOOTH/2)sum-=raw[a++]
            At(p.distance,sum/(b-a))
        }
    }

    /** Metres along the line and the colour there: cut where the colour changes, also between samples. */
    fun runs(list:List<List<At>>):List<Run>{
        val out=ArrayList<Run>();val step=FULL/LEVELS
        fun add(from:Double,to:Double,g:Double){
            if(to<=from)return
            val level=min(LEVELS-1,floor(abs(g)/FULL*LEVELS).toInt());val p=out.lastOrNull()
            if(p!=null&&p.level==level&&p.to==from)p.to=to else out.add(Run(from,to,level))
        }
        for(s in list)for(i in 1 until s.size){
            val a=s[i-1];val b=s[i];val cuts=arrayListOf(0.0,1.0)
            if(a.g!=b.g){
                val lo=max(-FULL,min(a.g,b.g));val hi=min(FULL,max(a.g,b.g));var n=ceil(lo/step)
                while(n*step<=hi){val t=(n*step-a.g)/(b.g-a.g);if(t>0&&t<1)cuts.add(t);n++}
                cuts.sort()
            }
            fun d(t:Double)=if(t==1.0)b.d else a.d+(b.d-a.d)*t
            for(c in 1 until cuts.size)add(d(cuts[c-1]),d(cuts[c]),a.g+(b.g-a.g)*(cuts[c-1]+cuts[c])/2)
        }
        return out
    }

    /** [line] in the colours of its [samples] (heights along it), cut where they change;
     * [spans]: the parts brought out, the rest dimmed (none: all of it). Null without heights. */
    fun paint(line:List<Coordinate>,samples:List<NativeGeo.ProfilePoint>,spans:List<Pair<Double,Double>> = emptyList()):Painted?{
        val runs=runs(grades(samples));if(runs.isEmpty()||line.size<2)return null
        // The bends to draw, each at its metres along the whole line.
        val bends=DocTracks.simplify(line);val along=DoubleArray(bends.size);var total=0.0;var k=0
        for(i in line.indices){if(i>0)total+=NativeGeo.distance(line[i-1],line[i]);if(k<bends.size&&line[i]==bends[k])along[k++]=total}
        if(k<bends.size||total<=0)return null
        // A recording's metres are its own (its small steps are not counted): stretched to the line.
        val scale=total/max(1e-9,samples.last().distance)
        val cuts=ArrayList<Double>(runs.size*2+spans.size*2)
        for(r in runs){cuts.add(r.from*scale);cuts.add(r.to*scale)}
        for((a,b) in spans){cuts.add(a*scale);cuts.add(b*scale)}
        cuts.sort()
        val points=ArrayList<Coordinate>();val at=ArrayList<Double>()
        fun put(p:Coordinate,d:Double){if(at.isEmpty()||d-at.last()>.05){points.add(p);at.add(d)}}
        var c=0
        for(i in bends.indices){
            if(i>0){val a=bends[i-1];val b=bends[i];val from=along[i-1];val to=along[i]
                while(c<cuts.size&&cuts[c]<to-.05){val d=cuts[c++];if(d<=from+.05)continue
                    val t=(d-from)/(to-from);put(Coordinate(a.longitude+(b.longitude-a.longitude)*t,a.latitude+(b.latitude-a.latitude)*t),d)}}
            put(bends[i],along[i])
        }
        if(points.size<2)return null
        var r=0
        val colors=IntArray(points.size){i->
            if(i==points.size-1)return@IntArray 0
            val d=(at[i]+at[i+1])/2/scale
            while(r<runs.size&&runs[r].to<d)r++
            if(r==runs.size||runs[r].from>d)0 else levelColour(runs[r].level,spans.isNotEmpty()&&spans.none{d>=it.first&&d<=it.second})
        }
        return Painted(points,colors)
    }
}
