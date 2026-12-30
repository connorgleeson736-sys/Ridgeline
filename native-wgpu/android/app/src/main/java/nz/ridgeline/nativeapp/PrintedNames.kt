package nz.ridgeline.nativeapp

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/** The hut and track names of LINZ's Topo50 picture, where they are printed, and what each
 * names (assets search/printed-names.txt, made by website/tools/topo-print). The names are part
 * of the picture, so a tap on one is matched here. Pure Kotlin, unit tested. */
internal class PrintedNames(private val rows:List<Name>){
    /** A printed name's middle, half its width and height and its slope, in zoom-15 pixels; the
     * hut, or the point on the track nearest the word; and the hut's name (null: a track). */
    class Name(val x:Double,val y:Double,val w:Double,val h:Double,turn:Double,val at:Coordinate,val hut:String?){
        private val c=cos(Math.toRadians(turn));private val s=sin(Math.toRadians(turn))
        /** How far a place is outside the name's box (0 inside). */
        fun outside(px:Double,py:Double):Double{val dx=px-x;val dy=py-y
            return hypot(max(0.0,abs(dx*c+dy*s)-w),max(0.0,abs(dy*c-dx*s)-h))}
    }
    /** The name at a place on the map (0–1 across the world), within [margin] pixels at [zoom]. */
    fun at(mx:Double,my:Double,zoom:Double,margin:Double):Name?{
        val x=mx*WORLD;val y=my*WORLD;val reach=margin*WORLD/(512.0*2.0.pow(zoom))
        var best:Name?=null;var bestAway=0.0;var bestMiddle=0.0
        for(n in rows){
            if(abs(n.y-y)>n.w+n.h+reach||abs(n.x-x)>n.w+n.h+reach)continue
            val away=n.outside(x,y);if(away>reach)continue
            val middle=hypot(n.x-x,n.y-y)
            if(best==null||away<bestAway||away==bestAway&&middle<bestMiddle){best=n;bestAway=away;bestMiddle=middle}
        }
        return best
    }
    companion object{
        private const val WORLD=8388608.0
        /** Names can be read, and so tapped, from this map zoom. */
        const val MIN_ZOOM=12.0
        /** A tap this close (dp) to a name is on it. */
        const val TAP_DP=6.0
        fun parse(text:String)=PrintedNames(text.lineSequence().mapNotNull{line->
            val f=line.split('\t');if(f.size<7)return@mapNotNull null
            val n=DoubleArray(7){f[it].toDoubleOrNull()?:return@mapNotNull null}
            Name(n[0],n[1],n[2]/2,n[3]/2,n[4],Coordinate(n[5]/WORLD*360-180,CameraMath.latitude(n[6]/WORLD)),f.getOrNull(7)?.takeIf{it.isNotBlank()})}.toList())
    }
}
