package nz.ridgeline.nativeapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.annotation.RequiresApi
import java.io.IOException

/** Which failures a download waits out, and for how long. */
internal object DownloadRetry{
    /** Milliseconds before try [tries]+2, or null: trying again will not help. */
    fun wait(e:Throwable,tries:Int):Long?=when{
        storageFull(e)->null
        e is TileHttpException->when(e.code){
            // Too many requests: the server's own pace.
            429->if(tries<10)minOf(300L,30L shl minOf(tries,4))*1000 else null
            408,500,502,503,504->if(tries<5)minOf(60L,3L shl tries)*1000 else null
            else->null}
        // No signal, a dropped connection, a timeout: up to about an hour of waiting.
        e is IOException->if(tries<65)minOf(60L,3L shl minOf(tries,5))*1000 else null
        else->if(tries<2)2000L else null
    }
    fun storageFull(e:Throwable):Boolean{var c:Throwable?=e;var n=0
        while(c!=null&&n++<6){if(c.javaClass.simpleName=="SQLiteFullException"||c.message?.let{"ENOSPC" in it||"No space left" in it||"disk is full" in it}==true)return true;c=c.cause}
        return false}
}

/** Keeps an offline download going with the phone locked or another app in front, with its
 * progress in the notifications (and on the lock screen) and a Stop button. Android 14 on: a
 * user-initiated data transfer job, made for this; before, a foreground service. The work
 * itself stays in TileLoader. Main thread only. */
internal object DownloadKeeper{
    private const val CHANNEL="downloads";const val ID=4302;private const val DONE_ID=4303;private const val JOB=4302
    const val STOP="nz.ridgeline.nativeapp.STOP_DOWNLOAD"
    var title="";private set
    private var fraction:Double?=null;private var note=""
    var running=false;private set
    private var cancel:()->Unit={}
    private var job:Pair<DownloadJob,JobParameters>?=null
    private var service:DownloadService?=null
    private var lastPercent=-1;private var lastNote=""
    /** Whether the app is in front: then the app's own page says it is done. */
    var inFront=true
    fun begin(c:Context,name:String,stop:()->Unit){
        title=name;fraction=null;note="Starting…";cancel=stop;lastPercent=-1;lastNote="";running=true
        c.getSystemService(NotificationManager::class.java)?.cancel(DONE_ID)
        runCatching{if(Build.VERSION.SDK_INT>=34)schedule(c)else c.startForegroundService(Intent(c,DownloadService::class.java))}
    }
    @RequiresApi(34) private fun schedule(c:Context){
        c.getSystemService(JobScheduler::class.java)?.schedule(JobInfo.Builder(JOB,ComponentName(c,DownloadJob::class.java)).setUserInitiated(true)
            .setRequiredNetwork(NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build())
            .setEstimatedNetworkBytes(JobInfo.NETWORK_BYTES_UNKNOWN.toLong(),JobInfo.NETWORK_BYTES_UNKNOWN.toLong()).build())
    }
    fun progress(c:Context,text:String,done:Double?){
        if(!running)return
        if(done!=null)fraction=done;note=text
        val percent=((fraction?:0.0)*100).toInt();if(percent==lastPercent&&note==lastNote)return
        lastPercent=percent;lastNote=note
        if(job!=null||service!=null)runCatching{c.getSystemService(NotificationManager::class.java)?.notify(ID,notification(c))}
    }
    /** The download ended ([outcome]: what to say about it when the app is not in front). */
    fun end(c:Context,outcome:String?){
        if(!running)return
        running=false;cancel={}
        val manager=c.getSystemService(NotificationManager::class.java)
        job?.let{(s,p)->runCatching{s.jobFinished(p,false)}};job=null
        if(Build.VERSION.SDK_INT>=34)runCatching{c.getSystemService(JobScheduler::class.java)?.cancel(JOB)}
        service?.finish();service=null
        runCatching{manager?.cancel(ID)}
        if(outcome!=null&&!inFront)runCatching{manager?.notify(DONE_ID,Notification.Builder(c,channel(c)).setSmallIcon(android.R.drawable.stat_sys_download_done).setContentTitle(title).setContentText(outcome).setAutoCancel(true).setContentIntent(open(c)).build())}
    }
    fun stop(){cancel()}
    fun started(s:DownloadJob,p:JobParameters){job=s to p}
    fun paused(){job=null}
    fun started(s:DownloadService){service=s}
    fun gone(s:DownloadService){if(service===s)service=null}
    private fun open(c:Context)=PendingIntent.getActivity(c,2,(c.packageManager.getLaunchIntentForPackage(c.packageName)?:Intent(c,MainActivity::class.java)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED),PendingIntent.FLAG_IMMUTABLE)
    private fun channel(c:Context):String{val m=c.getSystemService(NotificationManager::class.java)
        if(m?.getNotificationChannel(CHANNEL)==null)m?.createNotificationChannel(NotificationChannel(CHANNEL,"Offline downloads",NotificationManager.IMPORTANCE_LOW).apply{description="Progress of offline map downloads"})
        return CHANNEL}
    fun notification(c:Context):Notification{
        val percent=((fraction?:0.0)*100).toInt()
        val stop=PendingIntent.getBroadcast(c,3,Intent(c,DownloadStop::class.java).setAction(STOP),PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(c,channel(c)).setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Downloading ${title.ifBlank{"map"}}").setContentText(note)
            .setProgress(100,percent,fraction==null).setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open(c))
            .setCategory(Notification.CATEGORY_PROGRESS).setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(Notification.Action.Builder(null,"Stop",stop).build())
            .apply{if(Build.VERSION.SDK_INT>=31)setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)}.build()
    }
}

/** The notification's Stop. */
class DownloadStop:BroadcastReceiver(){override fun onReceive(context:Context,intent:Intent){if(intent.action==DownloadKeeper.STOP)DownloadKeeper.stop()}}

/** Android 14 on: holds the app awake and online while a download the user started runs. */
@RequiresApi(34)
class DownloadJob:JobService(){
    override fun onStartJob(params:JobParameters):Boolean{
        // Started again after the app itself was closed: nothing is running to look after (its
        // region waits, with Resume, for the app to open).
        if(!DownloadKeeper.running)return false
        setNotification(params,DownloadKeeper.ID,DownloadKeeper.notification(this),JOB_END_NOTIFICATION_POLICY_REMOVE)
        DownloadKeeper.started(this,params);return true
    }
    /** The signal went (Android starts the job again when it is back), or the user stopped it in the system's list. */
    override fun onStopJob(params:JobParameters):Boolean{
        DownloadKeeper.paused()
        if(params.stopReason==JobParameters.STOP_REASON_USER){DownloadKeeper.stop();return false}
        return DownloadKeeper.running
    }
}

/** Before Android 14: the same with a foreground service. */
class DownloadService:Service(){
    private var wake:PowerManager.WakeLock?=null
    override fun onBind(intent:Intent?):IBinder?=null
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int{
        try{startForeground(DownloadKeeper.ID,DownloadKeeper.notification(this))}catch(_:Exception){stopSelf();return START_NOT_STICKY}
        if(!DownloadKeeper.running){finish();return START_NOT_STICKY}
        DownloadKeeper.started(this)
        if(wake==null)runCatching{wake=getSystemService(PowerManager::class.java)?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"razorback:download")?.apply{setReferenceCounted(false);acquire(3*3_600_000L)}}
        return START_NOT_STICKY
    }
    fun finish(){runCatching{stopForeground(STOP_FOREGROUND_REMOVE)};stopSelf()}
    override fun onDestroy(){runCatching{wake?.release()};wake=null;DownloadKeeper.gone(this);super.onDestroy()}
}
