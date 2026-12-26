package nz.ridgeline.nativeapp

import kotlin.math.*

/** A scripted camera flight for recording footage (capture builds only, see
 * CaptureMode): keyframe poses, evenly spaced in time, joined by a Catmull-Rom
 * curve so the camera never stops or kinks between them, with a gentle start and
 * finish ([ramp]: the share of the flight spent speeding up, and again slowing
 * down). The same flight gives the same pose at the same time on every run, so
 * one pass on aerial photos and one on NZ Topo line up for a cross-dissolve.
 * Pure Kotlin, unit tested. */
internal class CaptureFlight(val keys:List<CameraPose>,val seconds:Double,val ramp:Double=DEFAULT_RAMP){
    init{
        require(keys.size>=2){"A flight needs at least two keyframes"}
        require(seconds>0&&seconds.isFinite()){"A flight needs a duration"}
        require(ramp in 0.0..0.5){"The ramp is at most half the flight"}
    }
    // Centre in Mercator (straight lines on the map), bearing unwrapped so each
    // turn goes the short way round.
    private val xs=keys.map{(it.longitude+180)/360}
    private val ys=keys.map{CameraMath.mercatorY(it.latitude)}
    private val bearings=DoubleArray(keys.size).also{b->
        b[0]=keys[0].bearing.toDouble()
        for(i in 1 until keys.size){val turn=((keys[i].bearing-keys[i-1].bearing)%360f+540f)%360f-180f;b[i]=b[i-1]+turn}
    }
    val millis get()=(seconds*1000).roundToLong()

    /** Share of the path covered after [u] of the flight's time (both 0..1):
     * constant acceleration over [ramp], constant speed, then the mirror image. */
    fun progress(u:Double):Double{
        val t=u.coerceIn(0.0,1.0)
        if(ramp==0.0)return t
        val v=1/(1-ramp)
        return when{
            t<ramp->v*t*t/(2*ramp)
            t>1-ramp->1-v*(1-t)*(1-t)/(2*ramp)
            else->v*(t-ramp/2)
        }
    }
    /** The camera [elapsedMillis] into the flight (held at the ends outside it). */
    fun at(elapsedMillis:Double,maxZoom:Double=19.0):CameraPose{
        val s=progress(elapsedMillis/(seconds*1000))*(keys.size-1)
        val i=floor(s).toInt().coerceIn(0,keys.size-2);val f=s-i
        fun curve(v:(Int)->Double):Double{
            // Phantom points past the ends, mirrored, so the curve leaves the first
            // keyframe and reaches the last heading at their neighbours.
            fun p(k:Int)=when{k<0->2*v(0)-v(1);k>=keys.size->2*v(keys.size-1)-v(keys.size-2);else->v(k)}
            return catmullRom(p(i-1),p(i),p(i+1),p(i+2),f)
        }
        val bearing=curve{bearings[it]}
        return CameraPose(
            longitude=curve{xs[it]}*360-180,
            latitude=CameraMath.latitude(curve{ys[it]}),
            zoom=curve{keys[it].zoom}.coerceIn(4.0,maxZoom),
            bearing=(((bearing+180)%360+360)%360-180).toFloat(),
            pitch=curve{keys[it].pitch.toDouble()}.toFloat().coerceIn(0f,85f),
            elevation=curve{keys[it].elevation.toDouble()}.toFloat())
    }

    companion object{
        const val DEFAULT_RAMP=.25
        fun catmullRom(p0:Double,p1:Double,p2:Double,p3:Double,t:Double):Double{
            val t2=t*t;val t3=t2*t
            return .5*(2*p1+(p2-p0)*t+(2*p0-5*p1+4*p2-p3)*t2+(3*p1-p0-3*p2+p3)*t3)
        }
        /** "lon,lat,zoom,bearing,pitch,elevation" keyframes separated by ";" (what
         * [describe] writes for the current camera). */
        fun parse(text:String):List<CameraPose> = text.split(';').map{it.trim()}.filter{it.isNotEmpty()}.map{key->
            val v=key.split(',').map{it.trim().toDouble()}
            require(v.size==6){"A keyframe is lon,lat,zoom,bearing,pitch,elevation: \"$key\""}
            require(v[0] in 165.0..180.0&&v[1] in -49.0..-33.0){"Keyframe outside New Zealand: \"$key\""}
            require(v[2] in 4.0..19.0&&v[4] in 0.0..85.0&&v.all{it.isFinite()}){"Keyframe out of range: \"$key\""}
            CameraPose(v[0],v[1],v[2],v[3].toFloat(),v[4].toFloat(),v[5].toFloat())
        }
        fun describe(p:CameraPose)=String.format(java.util.Locale.ROOT,"%.6f,%.6f,%.3f,%.1f,%.1f,%.0f",p.longitude,p.latitude,p.zoom,p.bearing,p.pitch,p.elevation)

        /** Starting points for the ad's flyovers (brief section 6). Heights are the
         * camera's pivot (about the ground there); adjust by recording keyframes
         * with the "pose" command. */
        val PRESETS:Map<String,Pair<String,Double>> = mapOf(
            // Flyover A/B: low pass north along Aoraki/Mount Cook's summit ridge to
            // Mount Dampier and Mount Tasman. Same path for aerial and NZ Topo.
            "aoraki" to ("170.1180,-43.6250,13.6,18,74,2400;"+
                         "170.1340,-43.6030,13.9,20,76,3500;"+
                         "170.1418,-43.5950,14.0,24,76,3700;"+
                         "170.1480,-43.5870,13.9,28,75,3400;"+
                         "170.1590,-43.5660,13.4,34,68,3450" to 14.0),
            // Flyover C: high and slow down the South Island along the Southern Alps,
            // Nelson Lakes to Bluff (turn on the Te Araroa layer first).
            "south-island" to ("172.80,-41.85,8.0,215,50,800;"+
                               "171.60,-42.90,7.9,218,50,800;"+
                               "170.40,-43.80,7.9,222,50,800;"+
                               "168.90,-44.90,7.9,208,50,600;"+
                               "168.35,-46.20,8.0,190,50,200" to 24.0),
            // Track and hut: up from the Hooker valley to Mueller Hut on the Sealy Range.
            "mueller" to ("170.1000,-43.7350,13.8,300,70,800;"+
                          "170.0830,-43.7270,14.2,292,70,1300;"+
                          "170.0646,-43.7206,14.8,280,64,1800" to 12.0))
    }
}
