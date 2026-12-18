package nz.ridgeline.nativeapp

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import kotlin.math.abs
import kotlin.math.max

/** GPS track recording: the fixes, time, distance, ascent and speed. Kept on disk as it
 * goes (a fix a line), so a recording survives the app or phone closing it. One at a time. */
internal object Recorder {
    class Fix(val point:Coordinate,val altitude:Double?,val time:Long,val accuracy:Float)
    enum class State{IDLE,RECORDING,PAUSED}
    var state=State.IDLE;private set
    val fixes=ArrayList<Fix>()
    /** When recording started, and time spent while paused (for the elapsed time). */
    var started=0L;private set
    private var pausedAt=0L;private var pausedTotal=0L
    var distance=0.0;private set
    var ascent=0.0;private set
    var descent=0.0;private set
    /** Speed now (m/s): GPS's own where it gives one, else over the last fixes. */
    var speed=0.0;private set
    var accuracy:Float?=null;private set
    var altitude:Double?=null;private set
    /** Ascent counts a climb only once it passes this (GPS heights wander by metres). */
    private const val CLIMB_STEP=4.0
    /** Over a kilometre at more than 250 km/h: no one walked it. */
    fun jump(a:Fix,b:Fix):Boolean{
        val m=FieldGeo.meters(a.point,b.point);if(m<1000)return false
        val s=(b.time-a.time)/1000.0
        return s<=0||m/s>70
    }
    private var climbBase:Double?=null
    private val listeners=ArrayList<()->Unit>()
    private val main=Handler(Looper.getMainLooper())
    fun listen(l:()->Unit){listeners.add(l)}
    fun unlisten(l:()->Unit){listeners.remove(l)}
    private fun changed(){main.post{for(l in listeners.toList())l()}}
    fun elapsed(now:Long=System.currentTimeMillis())=if(state==State.IDLE)0L else (if(state==State.PAUSED)pausedAt else now)-started-pausedTotal

    private fun file(c:Context)=java.io.File(c.filesDir,"recording.csv")
    private fun prefs(c:Context)=c.getSharedPreferences("recording",0)
    /** A recording the app was closed in the middle of: read back (still paused or recording). */
    fun restore(c:Context){
        if(state!=State.IDLE)return
        val p=prefs(c);val s=p.getString("state","IDLE");if(s=="IDLE")return
        started=p.getLong("started",0);pausedTotal=p.getLong("pausedTotal",0);pausedAt=p.getLong("pausedAt",0)
        fixes.clear();distance=0.0;ascent=0.0;descent=0.0;climbBase=null
        runCatching{file(c).forEachLine{line->val v=line.split(',');if(v.size>=5)add(Fix(Coordinate(v[0].toDouble(),v[1].toDouble()),v[2].toDoubleOrNull(),v[3].toLong(),v[4].toFloat()),false)}}
        state=if(s=="PAUSED")State.PAUSED else State.RECORDING
        changed()
    }
    private fun save(c:Context){prefs(c).edit().putString("state",state.name).putLong("started",started).putLong("pausedTotal",pausedTotal).putLong("pausedAt",pausedAt).apply()}
    fun start(c:Context){
        if(state!=State.IDLE)return
        fixes.clear();distance=0.0;ascent=0.0;descent=0.0;speed=0.0;climbBase=null;accuracy=null;altitude=null
        started=System.currentTimeMillis();pausedTotal=0;pausedAt=0;state=State.RECORDING
        runCatching{file(c).writeText("")};save(c);changed()
        RecordingService.start(c)
    }
    fun pause(c:Context){if(state!=State.RECORDING)return;state=State.PAUSED;pausedAt=System.currentTimeMillis();speed=0.0;save(c);changed();RecordingService.refresh(c)}
    fun resume(c:Context){if(state!=State.PAUSED)return;pausedTotal+=System.currentTimeMillis()-pausedAt;state=State.RECORDING;climbBase=null;save(c);changed();RecordingService.start(c)}
    /** Ends the recording: its points (or none), and the file is cleared. The service stops
     * itself when it hears (never stopService: a start still on its way would then find it
     * gone before startForeground, and Android closes the app for that). */
    fun stop(c:Context):List<Fix>{
        val out=fixes.toList();state=State.IDLE;fixes.clear();distance=0.0;ascent=0.0;descent=0.0;speed=0.0
        runCatching{file(c).delete()};save(c);changed();return out
    }
    /** A fix from the service; poor ones (over 50 m) and jitter under the accuracy are left out. */
    fun location(c:Context,l:Location){
        if(state!=State.RECORDING)return
        accuracy=if(l.hasAccuracy())l.accuracy else null
        val alt=if(Build.VERSION.SDK_INT>=34&&l.hasMslAltitude())l.mslAltitudeMeters else if(l.hasAltitude())l.altitude else null
        altitude=alt
        if(l.hasAccuracy()&&l.accuracy>50){changed();return}
        // A cached fix from before the recording (where the phone last was): not part of it.
        if(l.time<started-60_000){changed();return}
        val fix=Fix(Coordinate(l.longitude,l.latitude),alt,l.time,if(l.hasAccuracy())l.accuracy else 0f)
        val last=fixes.lastOrNull()
        if(last!=null&&FieldGeo.meters(last.point,fix.point)<max(3f,fix.accuracy*.5f)){speed=if(l.hasSpeed())l.speed.toDouble() else 0.0;changed();return}
        add(fix,true)
        speed=if(l.hasSpeed())l.speed.toDouble() else if(last!=null&&fix.time>last.time)FieldGeo.meters(last.point,fix.point)/((fix.time-last.time)/1000.0) else 0.0
        runCatching{file(c).appendText("${fix.point.longitude},${fix.point.latitude},${fix.altitude?:""},${fix.time},${fix.accuracy}\n")}
        changed()
    }
    private fun add(fix:Fix,live:Boolean){
        val last=fixes.lastOrNull()
        if(last!=null&&jump(last,fix)){
            // An impossible move (a bad first fix, or the GPS finding itself again): not walked.
            // At the start, the fixes before it were the wrong place; later, a gap in the track.
            if(fixes.size<=2){fixes.clear();distance=0.0;ascent=0.0;descent=0.0}
            climbBase=null
        }else if(last!=null)distance+=FieldGeo.meters(last.point,fix.point)
        fixes.add(fix)
        val h=fix.altitude
        if(h!=null){val base=climbBase
            if(base==null)climbBase=h
            else if(h-base>=CLIMB_STEP){ascent+=h-base;climbBase=h}
            else if(base-h>=CLIMB_STEP){descent+=base-h;climbBase=h}}
        if(!live)altitude=h
    }
    /** "Track 7 Dec 14:05". */
    fun defaultName(millis:Long=started)="Track "+java.text.SimpleDateFormat("d MMM HH:mm",java.util.Locale.getDefault()).format(java.util.Date(millis))
}

/** Keeps GPS on while recording with the screen off or another app in front: a foreground
 * service with its notification (time and distance, Pause/Resume). */
class RecordingService:Service(),LocationListener{
    companion object{
        private const val CHANNEL="recording";private const val ID=4301
        private const val PAUSE="nz.ridgeline.nativeapp.PAUSE";private const val RESUME="nz.ridgeline.nativeapp.RESUME"
        internal fun start(c:Context){runCatching{c.startForegroundService(Intent(c,RecordingService::class.java))}}
        internal fun refresh(c:Context){if(running)start(c)}
        @Volatile private var running=false
    }
    private val main=Handler(Looper.getMainLooper())
    private var listening=false
    private val tick=object:Runnable{override fun run(){notifyNow();main.postDelayed(this,15_000)}}
    private val update:()->Unit={notifyNow()}
    override fun onBind(intent:Intent?):IBinder?=null
    override fun onCreate(){super.onCreate();running=true;Recorder.restore(this);Recorder.listen(update)}
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int{
        when(intent?.action){PAUSE->Recorder.pause(this);RESUME->Recorder.resume(this)}
        // Every start must reach startForeground, even one that finds the recording already
        // stopped (Android closes the app otherwise); then it stops straight away.
        val n=notification()
        try{if(Build.VERSION.SDK_INT>=29)startForeground(ID,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)else startForeground(ID,n)}
        catch(_:Exception){finish();return START_NOT_STICKY}
        if(Recorder.state==Recorder.State.IDLE){finish();return START_NOT_STICKY}
        listen(Recorder.state==Recorder.State.RECORDING)
        main.removeCallbacks(tick);main.postDelayed(tick,15_000)
        return START_STICKY
    }
    private fun listen(on:Boolean){
        val manager=getSystemService(LocationManager::class.java)?:return
        if(on==listening)return
        if(!on){runCatching{manager.removeUpdates(this)};listening=false;return}
        if(checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)!=PackageManager.PERMISSION_GRANTED)return
        try{manager.requestLocationUpdates(LocationManager.GPS_PROVIDER,2000,2f,this,Looper.getMainLooper());listening=true}catch(_:Exception){}
    }
    override fun onLocationChanged(location:Location){Recorder.location(this,location)}
    override fun onProviderEnabled(provider:String){}
    override fun onProviderDisabled(provider:String){}
    @Deprecated("Deprecated in Java") override fun onStatusChanged(provider:String?,status:Int,extras:android.os.Bundle?){}
    private var lastText=""
    private fun finish(){listen(false);main.removeCallbacks(tick);runCatching{stopForeground(STOP_FOREGROUND_REMOVE)};stopSelf()}
    private fun notifyNow(){
        if(Recorder.state==Recorder.State.IDLE){finish();return}
        listen(Recorder.state==Recorder.State.RECORDING)
        val n=notification();val text=n.extras.getCharSequence(Notification.EXTRA_TEXT).toString()
        if(text!=lastText){lastText=text;runCatching{getSystemService(NotificationManager::class.java)?.notify(ID,n)}}
    }
    private fun notification():Notification{
        val manager=getSystemService(NotificationManager::class.java)
        if(manager?.getNotificationChannel(CHANNEL)==null)manager?.createNotificationChannel(NotificationChannel(CHANNEL,"Track recording",NotificationManager.IMPORTANCE_LOW).apply{description="Shown while a GPS track is recording"})
        val open=PendingIntent.getActivity(this,0,(packageManager.getLaunchIntentForPackage(packageName)?:Intent(this,MainActivity::class.java)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED),PendingIntent.FLAG_IMMUTABLE)
        val paused=Recorder.state==Recorder.State.PAUSED
        val toggle=PendingIntent.getService(this,1,Intent(this,RecordingService::class.java).setAction(if(paused)RESUME else PAUSE),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val minutes=Recorder.elapsed()/60_000
        val time=if(minutes>=60)"${minutes/60} h ${minutes%60} min" else "$minutes min"
        return Notification.Builder(this,CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle(if(paused)"Recording paused" else "Recording track")
            .setContentText("$time · ${FieldGeo.distance(Recorder.distance)} · ${FieldGeo.height(Recorder.ascent)} up")
            .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open).setCategory(Notification.CATEGORY_SERVICE)
            .addAction(Notification.Action.Builder(null,if(paused)"Resume" else "Pause",toggle).build())
            .build()
    }
    override fun onDestroy(){running=false;main.removeCallbacks(tick);Recorder.unlisten(update);listen(false);super.onDestroy()}
}
