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
    enum class State{IDLE,RECORDING,PAUSED}
    var state=State.IDLE;private set
    val fixes=ArrayList<TrackFix>()
    /** When recording started, and time spent while paused (for the elapsed time). */
    var started=0L;private set
    private var pausedAt=0L;private var pausedTotal=0L
    var distance=0.0;private set
    private var climb=Climb()
    val ascent get()=climb.up
    val descent get()=climb.down
    /** Speed now (m/s): GPS's own where it gives one, else over the last fixes. */
    var speed=0.0;private set
    var accuracy:Float?=null;private set
    var altitude:Double?=null;private set
    /** The next fix is the first after a pause. */
    private var gap=false
    private var lastFixAt=0L
    /** The route being followed: the one open when Record was pressed, if any. */
    var guide:RouteGuide?=null;private set
    /** The app is in front (its own popup warns of Battery Saver, not the notification). */
    var inFront=false
    private val listeners=ArrayList<()->Unit>()
    private val main=Handler(Looper.getMainLooper())
    fun listen(l:()->Unit){listeners.add(l)}
    fun unlisten(l:()->Unit){listeners.remove(l)}
    private fun changed(){main.post{for(l in listeners.toList())l()}}
    /** Nothing from the GPS for a while (it only reports movement): standing still, not still
     * going at the last speed. */
    fun settle(){if(speed>0&&android.os.SystemClock.elapsedRealtime()-lastFixAt>8_000)speed=0.0}
    fun elapsed(now:Long=System.currentTimeMillis())=if(state==State.IDLE)0L else (if(state==State.PAUSED)pausedAt else now)-started-pausedTotal

    private fun file(c:Context)=java.io.File(c.filesDir,"recording.csv")
    private fun guideFile(c:Context)=java.io.File(c.filesDir,"recording-route.txt")
    /** Follows [next] (its heights and huts may come after the start: then again, from the first fix). */
    fun follow(c:Context,next:RouteGuide){
        if(state==State.IDLE)return
        for(f in fixes)next.move(f.point)
        guide=next;runCatching{guideFile(c).writeText(next.encode())};changed()
    }
    /** The recording goes on, along no route. */
    fun unfollow(c:Context){guide=null;runCatching{guideFile(c).delete()};changed()}
    /** Whether the lock screen may show the grid reference (Map layers > Advanced). */
    fun showsPosition(c:Context)=prefs(c).getBoolean("position",true)
    fun showsPosition(c:Context,on:Boolean){prefs(c).edit().putBoolean("position",on).apply();changed()}
    /** Whether the walk's own page shows over the lock screen (LockPage; Map layers > Advanced). */
    fun showsPage(c:Context)=prefs(c).getBoolean("lockPage",true)
    fun showsPage(c:Context,on:Boolean){prefs(c).edit().putBoolean("lockPage",on).apply()}
    /** The card's map rather than its elevation, and how far the map shows (CardMap.label): its buttons. */
    fun showsMap(c:Context)=prefs(c).getBoolean("cardMap",true)
    fun swapCard(c:Context){prefs(c).edit().putBoolean("cardMap",!showsMap(c)).apply()}
    fun mapStep(c:Context)=prefs(c).getInt("cardStep",0).coerceIn(0,CardMap.STEPS-1)
    fun zoomCard(c:Context){prefs(c).edit().putInt("cardStep",(mapStep(c)+1)%CardMap.STEPS).apply()}
    private fun prefs(c:Context)=c.getSharedPreferences("recording",0)
    /** A recording the app was closed in the middle of: read back (still paused or recording). */
    fun restore(c:Context){
        if(state!=State.IDLE)return
        val p=prefs(c);val s=p.getString("state","IDLE");if(s=="IDLE")return
        started=p.getLong("started",0);pausedTotal=p.getLong("pausedTotal",0);pausedAt=p.getLong("pausedAt",0)
        fixes.clear();distance=0.0;climb=Climb()
        guide=runCatching{guideFile(c).takeIf{it.exists()}?.readText()?.let(RouteGuide::decode)}.getOrNull()
        runCatching{file(c).forEachLine{line->TrackFix.parse(line)?.let{add(it,false)}}}
        state=if(s=="PAUSED")State.PAUSED else State.RECORDING
        changed()
    }
    private fun save(c:Context){prefs(c).edit().putString("state",state.name).putLong("started",started).putLong("pausedTotal",pausedTotal).putLong("pausedAt",pausedAt).apply()}
    fun start(c:Context,route:RouteGuide?=null){
        if(state!=State.IDLE)return
        guide=null;runCatching{guideFile(c).delete()}
        fixes.clear();distance=0.0;climb=Climb();speed=0.0;accuracy=null;altitude=null
        started=System.currentTimeMillis();pausedTotal=0;pausedAt=0;gap=false;state=State.RECORDING
        runCatching{file(c).writeText("")};save(c);changed()
        if(route!=null)follow(c,route)
        RecordingService.start(c)
    }
    fun pause(c:Context){if(state!=State.RECORDING)return;state=State.PAUSED;pausedAt=System.currentTimeMillis();speed=0.0;save(c);changed();RecordingService.refresh(c)}
    fun resume(c:Context){if(state!=State.PAUSED)return;pausedTotal+=System.currentTimeMillis()-pausedAt;state=State.RECORDING;climb.rest();gap=true;save(c);changed();RecordingService.start(c)}
    /** The id its route is saved under: the same each time saving is tried, so a second try
     * never makes a second route. */
    fun routeId()=java.util.UUID.nameUUIDFromBytes("recording-$started".toByteArray()).toString()
    /** Its route ([points]) is safely stored: the fixes, with their times and heights, are kept
     * beside it, and the recording ends. */
    fun saved(c:Context,points:List<Coordinate>){
        val log=TrackLog(started,elapsed(),fixes.toList(),TrackLog.markOf(points));val to=TrackLog.file(c,routeId())
        runCatching{to.parentFile?.mkdirs();val part=java.io.File(to.path+".part");part.writeText(log.encode());check(part.renameTo(to))}
        discard(c)
    }
    /** Ends the recording and clears its file. The service stops
     * itself when it hears (never stopService: a start still on its way would then find it
     * gone before startForeground, and Android closes the app for that). */
    fun discard(c:Context){
        state=State.IDLE;fixes.clear();distance=0.0;climb=Climb();speed=0.0;guide=null
        runCatching{file(c).delete();guideFile(c).delete()};save(c);changed()
    }
    /** A fix from the service; poor ones (over 50 m) and jitter under the accuracy are left out. */
    fun location(c:Context,l:Location){
        if(state!=State.RECORDING)return
        lastFixAt=android.os.SystemClock.elapsedRealtime()
        accuracy=if(l.hasAccuracy())l.accuracy else null
        val alt=if(Build.VERSION.SDK_INT>=34&&l.hasMslAltitude())l.mslAltitudeMeters else if(l.hasAltitude())l.altitude else null
        altitude=alt
        if(l.hasAccuracy()&&l.accuracy>50){changed();return}
        // A cached fix from before the recording (where the phone last was): not part of it.
        if(l.time<started-60_000){changed();return}
        val fix=TrackFix(Coordinate(l.longitude,l.latitude),alt,l.time,if(l.hasAccuracy())l.accuracy else 0f,gap&&fixes.isNotEmpty())
        val last=fixes.lastOrNull()
        if(last!=null&&!fix.gap&&FieldGeo.meters(last.point,fix.point)<max(3f,fix.accuracy*.5f)){speed=if(l.hasSpeed())l.speed.toDouble() else 0.0;changed();return}
        gap=false;add(fix,true)
        speed=if(l.hasSpeed())l.speed.toDouble() else if(last!=null&&!fix.gap&&fix.time>last.time)FieldGeo.meters(last.point,fix.point)/((fix.time-last.time)/1000.0) else 0.0
        runCatching{file(c).appendText(fix.line()+"\n")}
        changed()
    }
    private fun add(fix:TrackFix,live:Boolean){
        val last=fixes.lastOrNull()
        if(last!=null&&TrackLog.jump(last,fix)){
            // An impossible move (a bad first fix, or the GPS finding itself again): not walked.
            // At the start, the fixes before it were the wrong place; later, a gap in the track.
            if(fixes.size<=2){fixes.clear();distance=0.0;climb=Climb()}
            climb.rest()
        }else if(fix.gap)climb.rest()
        else if(last!=null)distance+=FieldGeo.meters(last.point,fix.point)
        fixes.add(fix);guide?.move(fix.point)
        val h=fix.altitude
        if(h!=null)climb.add(h)
        if(!live)altitude=h
    }
    /** "Track 7 Dec 14:05". */
    fun defaultName(millis:Long=started)="Track "+java.text.SimpleDateFormat("d MMM HH:mm",java.util.Locale.getDefault()).format(java.util.Date(millis))
}

/** Keeps GPS on while recording with the screen off or another app in front: a foreground
 * service with its notification: on the lock screen, how far there is to go, the elevation
 * and the walk's figures (RecordingCard), with Pause/Resume. */
class RecordingService:Service(),LocationListener{
    companion object{
        /** Silent, but shown in full on the lock screen (the first one, "recording", was of low
         * importance, which many phones leave off it; an app cannot raise it afterwards). */
        private const val CHANNEL="recording-card";private const val OLD_CHANNEL="recording";private const val KEY=RecordingNotice.KEY
        private const val ID=4301
        private const val PAUSE="nz.ridgeline.nativeapp.PAUSE";private const val RESUME="nz.ridgeline.nativeapp.RESUME"
        private const val SWAP="nz.ridgeline.nativeapp.CARD_SWAP";private const val ZOOM="nz.ridgeline.nativeapp.CARD_ZOOM"
        internal fun start(c:Context){runCatching{c.startForegroundService(Intent(c,RecordingService::class.java))}}
        internal fun refresh(c:Context){if(running)start(c)}
        @Volatile private var running=false
        private const val WARNING="recording-warning";private const val WARNING_ID=4302
        fun saving(c:Context)=c.getSystemService(android.os.PowerManager::class.java)?.isPowerSaveMode==true
        val saverSettings get()=Intent(android.provider.Settings.ACTION_BATTERY_SAVER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    /** Battery Saver turned on (by hand, or by itself on a low battery) with the app out of
     * sight: many phones then stop GPS while the screen is off, so say so at once. */
    private val saver=object:android.content.BroadcastReceiver(){override fun onReceive(c:Context,i:Intent){warnSaver()}}
    private fun warnSaver(){
        val manager=getSystemService(NotificationManager::class.java)?:return
        if(Recorder.state!=Recorder.State.RECORDING||!saving(this)){manager.cancel(WARNING_ID);return}
        if(Recorder.inFront)return
        manager.createNotificationChannel(NotificationChannel(WARNING,"Recording warnings",NotificationManager.IMPORTANCE_HIGH).apply{description="When something may stop a recording"})
        runCatching{manager.notify(WARNING_ID,Notification.Builder(this,WARNING).setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("Battery Saver may stop your recording").setContentText("It can turn off GPS while the screen is off. Tap to turn it off.")
            .setAutoCancel(true).setContentIntent(PendingIntent.getActivity(this,2,saverSettings,PendingIntent.FLAG_IMMUTABLE)).build())}
    }
    private val main=Handler(Looper.getMainLooper())
    private var listening=false
    private val tick=object:Runnable{override fun run(){notifyNow();main.postDelayed(this,15_000)}}
    private val update:()->Unit={notifyNow()}
    /** The screen has come on: the card as it is now. */
    private val woken=object:android.content.BroadcastReceiver(){override fun onReceive(c:Context,i:Intent){shownAt=0L;notifyNow()}}
    override fun onBind(intent:Intent?):IBinder?=null
    override fun onCreate(){super.onCreate();running=true;Recorder.restore(this);Recorder.listen(update)
        registerReceiver(saver,android.content.IntentFilter(android.os.PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
        registerReceiver(woken,android.content.IntentFilter(Intent.ACTION_SCREEN_ON))}
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int{
        when(intent?.action){PAUSE->Recorder.pause(this);RESUME->Recorder.resume(this);SWAP->Recorder.swapCard(this);ZOOM->Recorder.zoomCard(this)}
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
    private var shownAt=0L;private var shownState=Recorder.State.IDLE;private var shownKey=""
    private val late=Runnable{notifyNow()}
    private fun finish(){listen(false);main.removeCallbacks(tick);main.removeCallbacks(late);runCatching{stopForeground(STOP_FOREGROUND_REMOVE)};stopSelf()}
    private fun notifyNow(){
        if(Recorder.state==Recorder.State.IDLE){finish();return}
        listen(Recorder.state==Recorder.State.RECORDING)
        // Every few seconds at most, and once a minute with the screen off (nothing to see).
        val now=android.os.SystemClock.elapsedRealtime()
        val every=if(getSystemService(android.os.PowerManager::class.java)?.isInteractive!=false)5_000L else 60_000L
        if(shownState==Recorder.state&&now-shownAt<every){main.removeCallbacks(late);main.postDelayed(late,every-(now-shownAt));return}
        main.removeCallbacks(late);shownAt=now
        val n=notification();val key="${shownState}|${n.extras.getCharSequence(KEY)}"
        if(key!=shownKey){shownKey=key;runCatching{getSystemService(NotificationManager::class.java)?.notify(ID,n)}}
    }
    private fun channel(){
        val manager=getSystemService(NotificationManager::class.java)?:return
        if(manager.getNotificationChannel(CHANNEL)!=null)return
        // Turned off by its owner before: it stays off.
        val off=manager.getNotificationChannel(OLD_CHANNEL)?.importance==NotificationManager.IMPORTANCE_NONE
        manager.createNotificationChannel(NotificationChannel(CHANNEL,"Track recording",if(off)NotificationManager.IMPORTANCE_NONE else NotificationManager.IMPORTANCE_DEFAULT).apply{
            description="Your walk on the lock screen while a GPS track is recording";setSound(null,null);enableVibration(false);setShowBadge(false);lockscreenVisibility=Notification.VISIBILITY_PUBLIC})
        manager.deleteNotificationChannel(OLD_CHANNEL)
    }
    /** The card's map as last drawn, a newer one asked for where it is wanted. */
    private fun map():RecordingNotice.MapCard?{
        if(!Recorder.showsPosition(this))return null
        val chosen=Recorder.showsMap(this);val step=Recorder.mapStep(this)
        if(chosen){val(w,h)=RecordingNotice.mapSize(this);CardMapImage.ask(this,step,w,h){if(running){shownAt=0L;notifyNow()}}}
        fun press(code:Int,action:String)=PendingIntent.getService(this,code,Intent(this,RecordingService::class.java).setAction(action),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return RecordingNotice.MapCard(chosen,if(chosen)CardMapImage.image else null,chosen&&CardMapImage.missing,CardMapImage.buttonRight,CardMap.label(step,Recorder.guide!=null),press(3,ZOOM),press(4,SWAP))
    }
    private fun notification():Notification{
        channel();shownState=Recorder.state
        val open=PendingIntent.getActivity(this,0,(packageManager.getLaunchIntentForPackage(packageName)?:Intent(this,MainActivity::class.java)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED),PendingIntent.FLAG_IMMUTABLE)
        val paused=Recorder.state==Recorder.State.PAUSED
        val toggle=PendingIntent.getService(this,1,Intent(this,RecordingService::class.java).setAction(if(paused)RESUME else PAUSE),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val card=RecordingCard.of(paused,Recorder.fixes,Recorder.guide,Recorder.showsPosition(this))
        return RecordingNotice.build(this,CHANNEL,card,paused,Recorder.elapsed(),Recorder.distance,Recorder.ascent,Recorder.altitude,open,toggle,map())
    }
    override fun onDestroy(){running=false;CardMapImage.clear();runCatching{unregisterReceiver(saver)};runCatching{unregisterReceiver(woken)};main.removeCallbacks(late);getSystemService(NotificationManager::class.java)?.cancel(WARNING_ID);main.removeCallbacks(tick);Recorder.unlisten(update);listen(false);super.onDestroy()}
}
