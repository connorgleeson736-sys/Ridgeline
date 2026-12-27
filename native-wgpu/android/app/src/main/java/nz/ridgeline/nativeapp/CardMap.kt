package nz.ridgeline.nativeapp

import kotlin.math.PI
import kotlin.math.asinh
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong
import kotlin.math.tan

/** The small NZ Topo map on the recording's card (the lock screen): what it shows. Drawn by
 * CardMapImage here and by LiveCard on iPhone. Pure Kotlin, unit tested. */
internal object CardMap{
    /** How far the card's zoom button shows: about 1 km, about 2.5 km, the whole route. */
    const val STEPS=3
    private const val AROUND=40_075_016.686
    /** Metres over the map's height at the first two. */
    private val SPAN=doubleArrayOf(1000.0,2500.0)
    /** The whole route, at most this far over the map's height (then about where you are). */
    private const val FARTHEST=60_000.0
    /** What is ahead of you is given this much of the map's height and width, from its middle:
     * little enough that a shallower cut of the same picture (the Dynamic Island) keeps the dot. */
    private const val LEAN=.2
    const val TOPO_ZOOM=17;private const val LEAST_ZOOM=5
    fun x(p:Coordinate)=(p.longitude+180)/360
    fun y(p:Coordinate)=(1-asinh(tan(Math.toRadians(p.latitude)))/PI)/2
    fun label(step:Int,guided:Boolean)=when(step){0->"1 km";1->"2.5 km";else->if(guided)"Route" else "Walk"}

    /** [x],[y]: the map's middle in the world square (0–1); [scale]: world units to one point
     * (dp) of a map [w] × [h] points. */
    class View(val x:Double,val y:Double,val scale:Double,val w:Double,val h:Double){
        fun px(p:Coordinate)=(x(p)-x)/scale+w/2
        fun py(p:Coordinate)=(y(p)-y)/scale+h/2
        /** The tile zoom with at least about a tile pixel to each of the picture's ([density] to a point). */
        fun zoom(density:Double)=ceil(ln(density/(256*scale))/ln(2.0)-.35).toInt().coerceIn(LEAST_ZOOM,TOPO_ZOOM)
        /** The tiles under it at [z], the one with [at] first. */
        fun tiles(z:Int,at:Coordinate):List<Pair<Int,Int>>{
            val n=(1 shl z).toDouble();fun t(v:Double)=floor(v*n).toInt()
            val first=t(x(at)) to t(y(at))
            return (t(y-h/2*scale)..t(y+h/2*scale)).flatMap{b->(t(x-w/2*scale)..t(x+w/2*scale)).map{a->a to b}}.sortedBy{if(it==first)0 else 1}
        }
    }
    /** [ahead]: the route left, from about where you are ([whole]: all of it; empty with none).
     * [walked]: the walk so far. */
    fun view(at:Coordinate,ahead:List<Coordinate>,whole:List<Coordinate>,walked:List<Coordinate>,step:Int,w:Double,h:Double):View{
        val metre=1/(AROUND*cos(Math.toRadians(at.latitude)))
        val x=x(at);val y=y(at)
        if(step>=SPAN.size){
            // All of the route and where you are; with no route, the walk so far.
            val all=whole.ifEmpty{walked}+at
            val west=all.minOf{x(it)};val east=all.maxOf{x(it)};val north=all.minOf{y(it)};val south=all.maxOf{y(it)}
            val scale=max((east-west)/(w*.86),(south-north)/(h*.82)).coerceAtLeast(SPAN[0]*metre/h)
            if(scale<=FARTHEST*metre/h)return View((west+east)/2,(north+south)/2,scale,w,h)
            return View(x,y,FARTHEST*metre/h,w,h)
        }
        val scale=SPAN[step]*metre/h
        // Leaning towards the route ahead, a third of the map's height on.
        var left=SPAN[step]*.4;var tx=x;var ty=y;var last=at
        for(p in ahead){val d=FieldGeo.meters(last,p);tx=x(p);ty=y(p)
            if(d>=left){val k=left/d;tx=x(last)+(x(p)-x(last))*k;ty=y(last)+(y(p)-y(last))*k;break}
            left-=d;last=p}
        val dx=((tx-x)/scale*.6).coerceIn(-w*LEAN,w*LEAN);val dy=((ty-y)/scale*.6).coerceIn(-h*LEAN,h*LEAN)
        return View(x+dx*scale,y+dy*scale,scale,w,h)
    }
    /** The zoom button goes in the map's bottom right corner, not its left: less of the route
     * ahead (or you) is under it there. */
    fun buttonRight(view:View,at:Coordinate,ahead:List<Coordinate>):Boolean{
        var left=0.0;var right=0.0
        fun add(x:Double,y:Double,weight:Double){if(y<view.h-BUTTON_H||y>view.h)return;if(x in 0.0..BUTTON_W)left+=weight;if(x in view.w-BUTTON_W..view.w)right+=weight}
        for(i in 1 until ahead.size){
            val ax=view.px(ahead[i-1]);val ay=view.py(ahead[i-1]);val bx=view.px(ahead[i]);val by=view.py(ahead[i])
            if(max(ay,by)<view.h-BUTTON_H||min(ay,by)>view.h||max(ax,bx)<0||min(ax,bx)>view.w)continue
            val length=kotlin.math.hypot(bx-ax,by-ay);val n=ceil(length/4).toInt().coerceIn(1,500)
            for(k in 0 until n)add(ax+(bx-ax)*(k+.5)/n,ay+(by-ay)*(k+.5)/n,length/n)
        }
        // You count for more than any line.
        add(view.px(at),view.py(at),1e6)
        return left>right
    }
    private const val BUTTON_W=92.0;private const val BUTTON_H=48.0
    /** The same for as long as the picture need not be drawn again: a few points' walk. */
    fun signature(at:Coordinate,guide:RouteGuide?,step:Int,view:View):String{
        fun cell(v:Double)=(v/(view.scale*MOVE)).roundToLong()
        return "$step|${guide?.id}|${guide?.line?.size}|${guide?.back}|${cell(x(at))}|${cell(y(at))}|${view.w.toInt()}x${view.h.toInt()}"
    }
    /** How far the dot moves before the map is drawn again, in points (about 50 m at the closest). */
    private const val MOVE=8.0
}
