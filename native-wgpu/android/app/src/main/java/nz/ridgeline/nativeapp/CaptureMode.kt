package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.util.Log
import android.view.Choreographer
import android.view.View
import android.view.ViewGroup
import kotlin.math.roundToInt

/** Scripted flyovers for recording ad footage, driven by adb broadcasts. Only in
 * debuggable builds and builds made with -PridgelineCapture=true (BuildConfig.CAPTURE);
 * never in a store build. Record the screen (adb shell screenrecord, scrcpy) and run:
 *
 *   adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path aoraki
 *
 * Extras: path (a preset in [CaptureFlight.PRESETS], "pose" to log the current
 * camera as a keyframe, or "stop"); keys ("lon,lat,zoom,bearing,pitch,elevation;…",
 * in place of a preset); seconds; ramp (0..0.5); rehearse (default true: fly the
 * path once first so its tiles are loaded); hold (seconds on the first frame before
 * the take, default 3); chrome (default false: buttons, sheets and system bars hidden).
 * Progress is logged under the tag RazorbackCapture; "take start" marks the take. */
internal class CaptureMode(private val activity:Activity,private val root:ViewGroup,private val terrain:TerrainView):Choreographer.FrameCallback{
    private enum class Phase{REHEARSE,HOLD,TAKE,END}
    private var flight:CaptureFlight?=null
    private var phase=Phase.REHEARSE
    private var phaseStart=-1L
    private var holdNanos=0L
    private val hidden=ArrayList<Pair<View,Int>>()
    private var oldShift=0.0
    private var oldUiFlags=0

    private val receiver=object:BroadcastReceiver(){
        override fun onReceive(context:Context,intent:Intent){runCatching{command(intent)}.onFailure{Log.w(TAG,"Capture refused: ${it.message}")}}
    }
    fun register(){
        val filter=IntentFilter(ACTION)
        // The three-argument form exists from API 26 (minSdk); the flag matters from 33.
        activity.registerReceiver(receiver,filter,Context.RECEIVER_EXPORTED)
        Log.i(TAG,"Capture mode ready: adb shell am broadcast -a $ACTION --es path ${CaptureFlight.PRESETS.keys.joinToString("|")}|pose|stop")
    }
    fun close(){stop();runCatching{activity.unregisterReceiver(receiver)}}

    private fun command(intent:Intent){
        val path=intent.getStringExtra("path")
        when(path){
            "stop"->{stop();return}
            "pose"->{Log.i(TAG,"Keyframe: ${CaptureFlight.describe(terrain.cameraPose)}");return}
            // Ad capture (offline painting): put the camera on a pose at once, and find where
            // ground points are on screen, so a scripted finger can paint along a route.
            "place"->{terrain.place(CaptureFlight.parse(intent.getStringExtra("keys")?:error("Give keys")).first());Log.i(TAG,"placed ${CaptureFlight.describe(terrain.cameraPose)}");return}
            "ready"->{Log.i(TAG,"ready ${terrain.frameReady()} ${CaptureFlight.describe(terrain.cameraPose)} ${terrain.width}x${terrain.height}");return}
            "project"->{project(intent.getStringExtra("points")?:error("Give points"));return}
            // Filmed footage credits LINZ only: World Imagery is not fetched for the rest of the run.
            "noesri"->{EsriImagery.blocked=true;Log.i(TAG,"esri blocked");return}
            // A GPX from the app's own files folder (adb push to Android/data/<id>/files), opened
            // as the planner's Import GPX opens a picked file.
            "route"->{val f=java.io.File(activity.getExternalFilesDir(null),intent.getStringExtra("file")?:"ad-route.gpx")
                val route=f.inputStream().use{GpxCodec.decode(it,f.name)};(activity as MainActivity).captureImport(route);Log.i(TAG,"route ${route.name} ${route.points.size} points");return}
        }
        val preset=path?.let{CaptureFlight.PRESETS[it]?:error("No preset \"$it\"; presets: ${CaptureFlight.PRESETS.keys}")}
        val keys=intent.getStringExtra("keys")?.let(CaptureFlight::parse)?:preset?.let{CaptureFlight.parse(it.first)}?:error("Give a path or keys")
        val seconds=if(intent.hasExtra("seconds"))number(intent,"seconds") else preset?.second?:15.0
        val ramp=if(intent.hasExtra("ramp"))number(intent,"ramp") else CaptureFlight.DEFAULT_RAMP
        val f=CaptureFlight(keys,seconds,ramp)
        stop()
        flight=f;holdNanos=(1e9*(if(intent.hasExtra("hold"))number(intent,"hold") else 3.0)).toLong()
        phase=if(intent.getBooleanExtra("rehearse",true))Phase.REHEARSE else Phase.HOLD;phaseStart=-1L
        if(!intent.getBooleanExtra("chrome",false))hideChrome()
        terrain.place(f.at(0.0,terrain.maxZoom))
        if(terrain.powerSaving)Log.w(TAG,"Power saving is on: the map is drawn at 60% resolution. Turn it off for footage.")
        if(terrain.motionResolution)Log.w(TAG,"\"Lower resolution while moving\" is on: turn it off for the sharpest footage.")
        Log.i(TAG,"Flight ${path?:"(keys)"}: ${keys.size} keyframes, ${seconds}s, ${phase.name.lowercase()} first")
        Choreographer.getInstance().postFrameCallback(this)
    }
    /** "lon,lat,elevation;…" to screen pixels: CameraMath's perspective inverted (Newton), then
     * corrected with the renderer's own ground pick until the pick lands on the point. One log
     * line a point: "project i x y err_m" (err_m: the pick's distance from the point, metres). */
    private fun project(text:String){
        val pts=text.split(';').map{it.trim()}.filter{it.isNotEmpty()}.map{p->p.split(',').map{it.trim().toDouble()}}
        val pose=terrain.cameraPose;val w=terrain.width;val h=terrain.height
        fun jac(x:Double,y:Double,e:Double):DoubleArray?{
            val a=CameraMath.anchor(pose,w,h,1.0,x,y,e)?:return null
            val ax=CameraMath.anchor(pose,w,h,1.0,x+1,y,e)?:return null
            val ay=CameraMath.anchor(pose,w,h,1.0,x,y+1,e)?:return null
            return doubleArrayOf(a.mx,a.my,ax.mx-a.mx,ax.my-a.my,ay.mx-a.mx,ay.my-a.my)
        }
        fun step(x:Double,y:Double,e:Double,mx:Double,my:Double,fromX:Double,fromY:Double):DoubleArray?{
            val j=jac(x,y,e)?:return null;val det=j[2]*j[5]-j[4]*j[3];if(kotlin.math.abs(det)<1e-30)return null
            val ex=mx-fromX;val ey=my-fromY
            return doubleArrayOf(x+(j[5]*ex-j[4]*ey)/det,y+(-j[3]*ex+j[2]*ey)/det)
        }
        val metres=40030228.88407185*kotlin.math.cos(Math.toRadians(pose.latitude))
        pts.forEachIndexed{i,p->
            val mx=(p[0]+180)/360;val my=CameraMath.mercatorY(p[1]);val e=p.getOrElse(2){0.0}
            var x=w*.5;var y=h*.5
            repeat(10){val a=CameraMath.anchor(pose,w,h,1.0,x,y,e);if(a!=null){step(x,y,e,mx,my,a.mx,a.my)?.let{x=it[0];y=it[1]}}}
            fun refine(n:Int,x:Double,y:Double){
                terrain.pick(x,y){hit->
                    if(hit==null){Log.i(TAG,"project $i ${"%.1f".format(java.util.Locale.ROOT,x)} ${"%.1f".format(java.util.Locale.ROOT,y)} nohit");return@pick}
                    val hx=(hit[0]+180)/360;val hy=CameraMath.mercatorY(hit[1])
                    val err=kotlin.math.hypot(hx-mx,hy-my)*metres
                    if(n==0||err<2.0){Log.i(TAG,"project $i ${"%.1f".format(java.util.Locale.ROOT,x)} ${"%.1f".format(java.util.Locale.ROOT,y)} ${"%.1f".format(java.util.Locale.ROOT,err)}");return@pick}
                    val next=step(x,y,e,mx,my,hx,hy)?:run{Log.i(TAG,"project $i ${"%.1f".format(java.util.Locale.ROOT,x)} ${"%.1f".format(java.util.Locale.ROOT,y)} ${"%.1f".format(java.util.Locale.ROOT,err)}");return@pick}
                    refine(n-1,next[0],next[1])
                }
            }
            refine(6,x,y)
        }
    }
    // adb's --ef sends a float, --ei an int and --es a string: take any of them.
    @Suppress("DEPRECATION") private fun number(intent:Intent,key:String):Double=when(val v=intent.extras?.get(key)){is Number->v.toDouble();is String->v.toDouble();else->error("$key is not a number")}

    override fun doFrame(frameNanos:Long){
        val f=flight?:return
        if(terrain.gestureInProgress){Log.i(TAG,"Touched: flight stopped");stop();return}
        if(phaseStart<0)phaseStart=frameNanos
        val elapsed=(frameNanos-phaseStart)/1e6
        when(phase){
            Phase.REHEARSE,Phase.TAKE->{
                terrain.place(f.at(elapsed,terrain.maxZoom))
                if(elapsed>=f.millis){
                    if(phase==Phase.TAKE){Log.i(TAG,"take end");next(Phase.END)}
                    else{terrain.place(f.at(0.0,terrain.maxZoom));Log.i(TAG,"Rehearsal done, holding the first frame");next(Phase.HOLD)}
                }
            }
            // On the first frame until the hold is over and that frame is drawn.
            Phase.HOLD->if(frameNanos-phaseStart>=holdNanos&&terrain.frameReady()){Log.i(TAG,"take start");next(Phase.TAKE)}
            // A still second on the last frame, for the edit.
            Phase.END->if(elapsed>=1000){Log.i(TAG,"Flight done");stop();return}
        }
        Choreographer.getInstance().postFrameCallback(this)
    }
    private fun next(p:Phase){phase=p;phaseStart=-1L}
    fun stop(){
        if(flight==null)return
        flight=null;Choreographer.getInstance().removeFrameCallback(this);restoreChrome()
    }

    /** Everything over the map hidden, and the system bars, for full-bleed footage. */
    private fun hideChrome(){
        fun walk(group:ViewGroup){for(i in 0 until group.childCount){val v=group.getChildAt(i)
            if(v===terrain)continue
            if(v is ViewGroup&&contains(v,terrain))walk(v)else{hidden.add(v to v.visibility);v.visibility=View.INVISIBLE}}}
        walk(root)
        oldShift=CameraMath.shift;terrain.cover(0)
        val window=activity.window
        if(android.os.Build.VERSION.SDK_INT>=30)window.insetsController?.let{
            it.systemBarsBehavior=android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            it.hide(android.view.WindowInsets.Type.systemBars())
        }else @Suppress("DEPRECATION") run{
            oldUiFlags=window.decorView.systemUiVisibility
            window.decorView.systemUiVisibility=oldUiFlags or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
        }
    }
    private fun restoreChrome(){
        if(hidden.isEmpty())return
        for((v,visibility) in hidden)v.visibility=visibility
        hidden.clear()
        terrain.cover((oldShift*terrain.height).roundToInt())
        val window=activity.window
        if(android.os.Build.VERSION.SDK_INT>=30)window.insetsController?.show(android.view.WindowInsets.Type.systemBars())
        else @Suppress("DEPRECATION") run{window.decorView.systemUiVisibility=oldUiFlags}
    }
    private fun contains(group:ViewGroup,target:View):Boolean{var p=target.parent;while(p!=null){if(p===group)return true;p=p.parent};return false}

    companion object{
        const val TAG="RazorbackCapture"
        const val ACTION="nz.ridgeline.nativeapp.CAPTURE"
        fun enabled(activity:Activity)=BuildConfig.CAPTURE||(activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE)!=0
    }
}
