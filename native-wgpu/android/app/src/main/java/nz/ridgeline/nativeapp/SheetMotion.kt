package nz.ridgeline.nativeapp

import android.view.View
import kotlin.math.abs

/** How every bottom bar moves (track, route, offline and tool bars): the finger's speed,
 * where a release settles, the slide to a stop, and a firm swipe down from the lowest stop
 * that closes the bar. */
internal object SheetMotion {
    /** The slide to a stop: as the track bar always did. */
    const val SLIDE_MS=220L
    const val CLOSE_MS=180L
    /** The grip row every bar starts with. */
    const val GRIP_DP=28
    /** The lowest stop of every bar: a strip with the grab handle only (dragged or tapped up again). */
    const val STRIP_DP=22
    /** At the lowest stop a bar's header (name, ×, back) fades away, leaving the handle; back up, it returns. */
    fun stripHeader(views:List<View>,hidden:Boolean){
        for(v in views){
            if(hidden){if(v.visibility==View.VISIBLE&&v.alpha>0f)v.animate().alpha(0f).setDuration(140).withEndAction{if(v.alpha==0f)v.visibility=View.INVISIBLE}.start()}
            else if(v.visibility==View.INVISIBLE||v.alpha<1f){if(v.visibility==View.INVISIBLE)v.visibility=View.VISIBLE;v.animate().alpha(1f).setDuration(140).withEndAction(null).start()}
        }
    }
    fun interpolator()=android.view.animation.DecelerateInterpolator(1.6f)

    /** Recent finger positions (time, rawY), for the release speed over the last tenth of a second. */
    class Tracker{
        private val trail=ArrayDeque<Pair<Long,Float>>()
        fun clear(){trail.clear()}
        fun add(rawY:Float){val now=android.os.SystemClock.uptimeMillis();trail.addLast(now to rawY);while(trail.size>2&&now-trail.first().first>100)trail.removeFirst()}
        /** Upward speed in pixels a second (negative: down). */
        fun speed():Float{val a=trail.firstOrNull()?:return 0f;val b=trail.last();val dt=b.first-a.first;return if(dt<8)0f else (a.second-b.second)*1000f/dt}
    }

    /** The stop a release settles at, as an index into [stops] (heights shown, lowest first),
     * or -1 to close. [shown]: the height showing at release; [speed]: upward px/s;
     * [moved]: how far the finger went up (px, negative down); [level]: the stop the drag
     * began at; [dp]: one dp in px. A fling is projected to where it would coast to (the
     * speed times a short deceleration); a hard one can skip a stop; a pull of 32 dp moves
     * at least one stop. From the lowest stop, pulled down 48 dp (or flung down, or let go
     * below 60% of it) the bar closes. */
    fun release(stops:IntArray,shown:Float,speed:Float,moved:Float,level:Int,dp:Float,closable:Boolean):Int{
        if(stops.isEmpty())return -1
        val last=stops.size-1
        if(closable&&(shown<stops[0]*.6f||(level==0&&moved< -48*dp)||(level==0&&speed< -900*dp&&moved< -16*dp)))return -1
        fun nearestTo(h:Float)=stops.indices.minByOrNull{abs(stops[it]-h)}!!
        val nearest=nearestTo(shown)
        val far=nearestTo(shown+speed*.3f)
        val hard=abs(speed)>2200*dp
        val next=when{
            hard&&abs(far-level)>=2&&(far>level)==(speed>0)->far
            moved>32*dp&&nearest<=level->level+1
            moved< -32*dp&&nearest>=level->level-1
            else->nearest}
        return next.coerceIn(0,last)
    }

    /** Slides [panel] to [translation]; [update] each frame, [end] when it arrives. */
    fun slide(panel:View,translation:Float,duration:Long=SLIDE_MS,update:()->Unit,end:()->Unit={}){
        panel.animate().cancel()
        if(abs(panel.translationY-translation)<.5f){panel.translationY=translation;update();end();return}
        panel.animate().translationY(translation).setDuration(duration).setInterpolator(interpolator())
            .setUpdateListener{update()}.withEndAction{update();end()}.start()
    }
}
