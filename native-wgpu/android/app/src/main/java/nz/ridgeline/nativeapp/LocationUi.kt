package nz.ridgeline.nativeapp
import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.*
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.*
import kotlin.math.*

/** Which of two position reports to believe. */
internal object LocationRules{
    /** A fix shown this long is replaced by whatever comes next. */
    const val STALE=12_000L
    /** [next] over [last] (accuracy in metres, age in milliseconds between them, [same]: the same
     * source): a rough network position does not pull the dot off a recent good GPS one. */
    fun better(lastAccuracy:Float,nextAccuracy:Float,age:Long,same:Boolean)=age>=0&&(same||age>STALE||nextAccuracy<=max(15f,lastAccuracy*1.3f))
    /** The map no longer sits on the location: moved this far off ([dp] on screen), by hand or by opening something. */
    const val LEFT=36.0
}

/** The location button and the dot on the map: where you are, how sure the GPS is, and which way
 * the phone faces. The first tap turns it on and the map follows you; move the map and it stays
 * where you put it; tap again to come back. Press and hold turns it off. */
class LocationUi(private val activity:Activity,private val terrain:TerrainView):LocationListener,SensorEventListener{
    private val manager=activity.getSystemService(LocationManager::class.java)
    private val sensors=activity.getSystemService(SensorManager::class.java)
    private val main=Handler(Looper.getMainLooper())
    /** Turned on (it stays on while the app is away; the GPS itself rests until the return). */
    private var on=false
    private var listening=false
    private var following=false
    private var last:Location?=null
    private var glideUntil=0L
    /** The zoom last centred at, until the map is moved by hand. */
    private var aimed:Double?=null
    private val icon=MapControls.LocateIcon(activity)
    private val others=ArrayList<Pair<View,MapControls.LocateIcon>>()
    private val hold=View.OnLongClickListener{if(on){stop();Popups.toast(activity,"Location off",false)};true}
    /** The same button again, for another place on the screen. */
    fun another():View{val i=MapControls.LocateIcon(activity);val b=MapControls.iconButton(activity,i,"Show my location"){tapped()}.apply{setOnLongClickListener(hold)};others.add(b to i);show();return b}
    val view=LocationView(activity)
    val button=MapControls.iconButton(activity,icon,"Show my location"){tapped()}.apply{setOnLongClickListener(hold)}
    private val slow=Runnable{if(on&&last==null)Popups.toast(activity,"Still looking for your location. It is quicker outside, with location services on.",true)}
    init{terrain.onSettle={settled()};terrain.onMe={at->view.place(at,terrain.topExtra);watch()}}
    /** Found and followed, as the button does. */
    fun here()=tapped()
    /** Where the phone is, if that is known now: a good position no more than 20 seconds old. */
    fun now():Coordinate?=last?.takeIf{on&&it.accuracy<=50f&&(android.os.SystemClock.elapsedRealtimeNanos()-it.elapsedRealtimeNanos)<20_000_000_000L}?.let{runCatching{Coordinate(it.longitude,it.latitude)}.getOrNull()}
    private fun tapped(){
        if(!on){locate();return}
        following=true;show();last?.let{centre(it,true)}
    }
    private fun show(){
        icon.color=if(on)0xff277ad4.toInt() else NativeUi.ink;icon.filled=on&&following;button.isSelected=on
        button.contentDescription=when{!on->"Show my location";following->"Following my location. Press and hold to turn off.";else->"Centre on my location. Press and hold to turn off."}
        for((b,i) in others){i.color=icon.color;i.filled=icon.filled;b.isSelected=on;b.contentDescription=button.contentDescription}
    }
    private fun locate(){
        if(activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)!=PackageManager.PERMISSION_GRANTED){activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION,Manifest.permission.ACCESS_COARSE_LOCATION),4201);return}
        on=true;following=true;last=null;show()
        if(!listen()){stop();return}
        if(last==null)main.postDelayed(slow,30_000)
    }
    private fun listen():Boolean{
        if(listening)return true
        try{
            val fine=activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)==PackageManager.PERMISSION_GRANTED
            val providers=manager.getProviders(true).filter{it==LocationManager.NETWORK_PROVIDER||(fine&&it==LocationManager.GPS_PROVIDER)}
            if(providers.isEmpty()){Popups.toast(activity,if(fine)"Enable location services to locate yourself."else"Allow precise location or enable network location.",true);return false}
            listening=true
            providers.mapNotNull{manager.getLastKnownLocation(it)}.filter{System.currentTimeMillis()-it.time<60_000&&it.accuracy<100}.minByOrNull{it.accuracy}?.let(::onLocationChanged)
            for(provider in providers)manager.requestLocationUpdates(provider,1000,0f,this,Looper.getMainLooper())
            sensors?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let{sensors.registerListener(this,it,SensorManager.SENSOR_DELAY_UI)}
            return on
        }catch(_:SecurityException){Popups.toast(activity,"Location permission is needed.",true);return false}
    }
    private fun rest(){listening=false;main.removeCallbacks(slow);runCatching{manager.removeUpdates(this)};sensors?.unregisterListener(this)}
    fun permission(request:Int){if(request==4201)locate()}
    override fun onLocationChanged(location:Location){
        if(!on)return
        val p=runCatching{Coordinate(location.longitude,location.latitude)}.getOrNull()?:return
        if(!p.inNewZealand()){stop();Popups.toast(activity,"Your location is outside the New Zealand map area.",true);return}
        last?.let{if(!LocationRules.better(it.accuracy,location.accuracy,(location.elapsedRealtimeNanos-it.elapsedRealtimeNanos)/1_000_000,it.provider==location.provider))return}
        // Standing still: the position is as fresh, and nothing on the map moves for it.
        last?.let{if(it.accuracy==location.accuracy&&it.distanceTo(location)<1f){location.latitude=it.latitude;location.longitude=it.longitude;last=location;return}}
        val first=last==null;main.removeCallbacks(slow);last=location
        view.accuracy=if(location.hasAccuracy())location.accuracy.toDouble() else 0.0;view.latitude=p.latitude
        terrain.me(p)
        if(following&&!terrain.gestureInProgress)centre(location,first)
        show()
    }
    /** The map onto [at]; [near]: no farther out than a walk's view of it. */
    private fun centre(at:Location,near:Boolean,to:Double?=null){
        val pose=terrain.cameraPose;val zoom=to?:if(near)max(pose.zoom,13.0).coerceAtMost(terrain.maxZoom) else pose.zoom
        glideUntil=android.os.SystemClock.uptimeMillis()+750;aimed=zoom
        terrain.glideTo(pose.copy(longitude=at.longitude,latitude=at.latitude,zoom=zoom))
    }
    /** The ground's height came in after centring (from high country down to a valley, the centre
     * moves by kilometres): onto the location again, not taken for the map having been moved. */
    private fun settled(){
        val at=last?:return;if(!following||terrain.gestureInProgress||terrain.gliding)return
        val zoom=aimed?:terrain.cameraPose.zoom
        if(off(at)<LocationRules.LEFT/3&&abs(zoom-terrain.cameraPose.zoom)<.05)return
        centre(at,false,zoom)
    }
    /** How far the middle of the map is from [at], in dp on a level map. */
    private fun off(at:Location):Double{
        val pose=terrain.cameraPose;val world=512*2.0.pow(pose.zoom)
        return hypot((at.longitude-pose.longitude)/360*world,(CameraMath.mercatorY(at.latitude)-CameraMath.mercatorY(pose.latitude))*world)
    }
    /** Follows no longer once the map is somewhere else (panned, or a route or hut opened). */
    private fun watch(){
        if(terrain.gestureInProgress)aimed=null else if(terrain.gliding||android.os.SystemClock.uptimeMillis()<glideUntil)return
        if(!following)return
        val at=last?:return
        if(off(at)>LocationRules.LEFT){following=false;show()}
    }
    private val rotation=FloatArray(9);private val turned=FloatArray(9);private val angles=FloatArray(3)
    override fun onSensorChanged(event:SensorEvent){
        val at=last?:return
        runCatching{SensorManager.getRotationMatrixFromVector(rotation,event.values)}.getOrElse{return}
        @Suppress("DEPRECATION") val turnedBy=activity.windowManager.defaultDisplay.rotation
        val (x,y)=when(turnedBy){
            android.view.Surface.ROTATION_90->SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            android.view.Surface.ROTATION_180->SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            android.view.Surface.ROTATION_270->SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else->SensorManager.AXIS_X to SensorManager.AXIS_Y}
        SensorManager.remapCoordinateSystem(rotation,x,y,turned);SensorManager.getOrientation(turned,angles)
        val declination=GeomagneticField(at.latitude.toFloat(),at.longitude.toFloat(),at.altitude.toFloat(),at.time).declination
        view.heading=(Math.toDegrees(angles[0].toDouble())+declination+360)%360
        view.turn(terrain.bearing.toDouble(),terrain.pitch.toDouble(),terrain.zoom)
    }
    override fun onAccuracyChanged(sensor:Sensor?,accuracy:Int){}
    override fun onProviderDisabled(provider:String){}
    override fun onProviderEnabled(provider:String){}
    @Deprecated("Deprecated in Java") override fun onStatusChanged(provider:String?,status:Int,extras:Bundle?){}
    fun camera(){if(on){view.turn(terrain.bearing.toDouble(),terrain.pitch.toDouble(),terrain.zoom);watch()}}
    /** The app left the screen: the GPS and compass rest; [resume] picks up where it was. */
    fun pause(){if(on)rest()}
    fun resume(){if(on&&!listening&&!listen())stop()}
    fun stop(){on=false;following=false;last=null;rest();terrain.me(null);view.heading=null;show()}
}

/** The location dot, drawn over the map where the renderer says the point is: a circle as wide
 * as the GPS is unsure, a beam the way the phone points, and the dot. */
class LocationView(context:android.content.Context):View(context){
    private val dp=resources.displayMetrics.density
    var accuracy=0.0;var latitude=-43.0
    var heading:Double?=null
    private var x=0f;private var y=0f;private var shown=false
    private var bearing=0.0;private var pitch=0.0;private var zoom=12.0;private var drawnHeading=0.0
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG)
    private val beam=Path()
    init{isClickable=false;isFocusable=false;importantForAccessibility=IMPORTANT_FOR_ACCESSIBILITY_NO;visibility=GONE}
    fun place(at:FloatArray,top:Int){
        shown=at.size>=3&&at[2]>0f;val v=if(shown)VISIBLE else GONE;if(visibility!=v)visibility=v
        if(shown){x=at[0];y=at[1]-top;invalidate()}
    }
    fun turn(bearing:Double,pitch:Double,zoom:Double){
        val h=heading;val moved=h!=null&&abs(((h-drawnHeading)+540)%360-180)>1.5
        if(!moved&&this.bearing==bearing&&this.pitch==pitch&&this.zoom==zoom)return
        this.bearing=bearing;this.pitch=pitch;this.zoom=zoom;if(shown)invalidate()
    }
    override fun onDraw(canvas:Canvas){
        if(!shown)return
        // Laid on the ground: flattened as the map is tilted.
        val flat=cos(Math.toRadians(pitch)).toFloat().coerceAtLeast(.25f)
        val metres=40_075_016.7*cos(Math.toRadians(latitude))/(512*2.0.pow(zoom))
        val r=min(accuracy/metres*dp,3000.0).toFloat()
        canvas.save();canvas.translate(x,y);canvas.scale(1f,flat)
        if(r>12*dp){
            paint.shader=null;paint.style=Paint.Style.FILL;paint.color=0x26277ad4;canvas.drawCircle(0f,0f,r,paint)
            paint.style=Paint.Style.STROKE;paint.strokeWidth=1.2f*dp;paint.color=0x80277ad4.toInt();canvas.drawCircle(0f,0f,r,paint)
        }
        heading?.let{h->drawnHeading=h
            canvas.save();canvas.rotate((h-bearing).toFloat())
            val reach=46*dp
            beam.reset();beam.moveTo(0f,0f);beam.arcTo(-reach,-reach,reach,reach,-120f,60f,false);beam.close()
            paint.style=Paint.Style.FILL;paint.color=Color.WHITE
            paint.shader=RadialGradient(0f,0f,reach,intArrayOf(0xD0277ad4.toInt(),0x00277ad4),null,Shader.TileMode.CLAMP);canvas.drawPath(beam,paint);paint.shader=null
            canvas.restore()}
        canvas.restore()
        paint.style=Paint.Style.FILL
        paint.color=0x40000000;canvas.drawCircle(x,y+dp,10.5f*dp,paint)
        paint.color=Color.WHITE;canvas.drawCircle(x,y,10*dp,paint)
        paint.color=0xff277ad4.toInt();canvas.drawCircle(x,y,7*dp,paint)
    }
}
