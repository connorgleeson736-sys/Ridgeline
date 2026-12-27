package nz.ridgeline.nativeapp

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.roundToInt

/** The walk over the lock screen: the app's own map, as it is, with the time, the elevation and
 * the figures. While recording, the phone locked with the app open shows the app over its lock
 * screen; until it is unlocked this lies over everything else of the app, which can be neither
 * seen nor touched: only the map itself, find me, the compass and which map it is. Back shows
 * the phone's own lock screen. */
@SuppressLint("ViewConstructor")
internal class LockPage(private val activity:Activity,private val root:ViewGroup,private val mapHost:ViewGroup,private val terrain:TerrainView,private val settings:MapSettings,
    /** The map's own buttons that still work, and what else of it still shows. */
    private val buttons:List<View>,private val seen:List<View>,private val allowed:()->Boolean):FrameLayout(activity){
    /** Over the lock screen now, or once the screen comes on. */
    var active=false;private set
    /** Told how much of the map its figures cover, and when it goes. */
    var onCover:(Int)->Unit={}
    var onGone:()->Unit={}
    private val main=Handler(Looper.getMainLooper())
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    private lateinit var title:TextView
    private lateinit var note:TextView
    private lateinit var pause:ImageView
    private lateinit var graph:ImageView
    private lateinit var time:TextView
    private lateinit var distance:TextView
    private lateinit var climbed:TextView
    private lateinit var height:TextView
    private lateinit var clock:TextView
    private lateinit var day:TextView
    private var built=false;private var inFront=false
    private var drawnAt=0L;private var drawnState=Recorder.State.IDLE;private var graphKey=0
    private var hintUntil=0L
    private val changed:()->Unit={if(active){if(Recorder.state==Recorder.State.IDLE)leave() else if(inFront)refresh(false)}}
    private val second=object:Runnable{override fun run(){if(active&&inFront){refresh(false);main.postDelayed(this,1000)}}}
    /** Unlocked: the app under this is what is wanted. */
    private val present=object:BroadcastReceiver(){override fun onReceive(c:Context,i:Intent){leave()}}
    private val hidden=ArrayList<Triple<View,Float,Int>>()
    private fun locked()=activity.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked==true

    /** The app is no longer in front: the screen has gone off (then this is ready for when it
     * comes on), or another app has come. */
    fun paused(){
        inFront=false;main.removeCallbacks(second)
        if(active||activity.isFinishing||activity.isChangingConfigurations||activity.getSystemService(PowerManager::class.java)?.isInteractive!=false)return
        if(Recorder.state==Recorder.State.IDLE||!Recorder.showsPage(activity)||!Recorder.showsPosition(activity)||!allowed())return
        enter()
    }
    /** The app is in front again: over the lock screen (true), or unlocked. */
    fun resumed():Boolean{
        inFront=true
        if(!active)return false
        if(!locked()){leave();return false}
        refresh(true);main.removeCallbacks(second);main.postDelayed(second,1000);return true
    }
    /** Back: the phone's own lock screen. */
    fun back():Boolean{if(!active)return false;over(false);return true}
    private fun over(on:Boolean){
        if(Build.VERSION.SDK_INT>=27)activity.setShowWhenLocked(on)
        else @Suppress("DEPRECATION") {if(on)activity.window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED) else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)}
    }
    private fun enter(){
        // Never at the recording's cost: without the page, the notification is still there.
        if(!built){if(runCatching{build()}.isFailure){removeAllViews();return};built=true}
        active=true;Popups.closeMenu()
        for(host in listOf(root,mapHost))for(i in 0 until host.childCount){val v=host.getChildAt(i)
            if(v===mapHost||v in buttons||v in seen)continue
            hidden.add(Triple(v,if(Build.VERSION.SDK_INT>=29)v.transitionAlpha else v.alpha,v.importantForAccessibility))
            if(Build.VERSION.SDK_INT>=29)v.transitionAlpha=0f else v.alpha=0f
            v.importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS}
        root.addView(this,FrameLayout.LayoutParams(-1,-1));elevation=dp(40).toFloat()
        terrain.quiet=true
        // Exported or not makes no difference here: only the phone itself sends this one.
        activity.registerReceiver(present,IntentFilter(Intent.ACTION_USER_PRESENT));Recorder.listen(changed)
        refresh(true);over(true)
    }
    fun leave(){
        if(!active)return
        active=false;main.removeCallbacks(second);over(false)
        runCatching{activity.unregisterReceiver(present)};Recorder.unlisten(changed)
        for((v,alpha,access) in hidden){if(Build.VERSION.SDK_INT>=29)v.transitionAlpha=alpha else v.alpha=alpha;v.importantForAccessibility=access}
        hidden.clear();terrain.quiet=false;target=null;Popups.closeMenu();root.removeView(this);onGone()
    }
    private fun unlock(){
        val keys=activity.getSystemService(KeyguardManager::class.java)
        if(keys==null||!keys.isKeyguardLocked){leave();return}
        if(Build.VERSION.SDK_INT>=26)keys.requestDismissKeyguard(activity,object:KeyguardManager.KeyguardDismissCallback(){override fun onDismissSucceeded(){leave()}})
    }
    // Touches beside its own views are the map's, or its buttons'; never another view's.
    private var target:View?=null
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e:MotionEvent):Boolean{
        val at=IntArray(2);getLocationInWindow(at);val to=IntArray(2)
        if(e.actionMasked==MotionEvent.ACTION_DOWN)target=buttons.firstOrNull{it.getLocationInWindow(to)
            val x=e.x+at[0]-to[0];val y=e.y+at[1]-to[1];x>=0&&y>=0&&x<it.width&&y<it.height}?:terrain
        val v=target?:return true;v.getLocationInWindow(to)
        val copy=MotionEvent.obtain(e);copy.offsetLocation((at[0]-to[0]).toFloat(),(at[1]-to[1]).toFloat());v.dispatchTouchEvent(copy);copy.recycle()
        if(e.actionMasked==MotionEvent.ACTION_UP||e.actionMasked==MotionEvent.ACTION_CANCEL)target=null
        return true
    }
    private fun bold(v:TextView)=v.apply{setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))}
    @SuppressLint("ClickableViewAccessibility")
    private fun build(){
        clock=bold(NativeUi.text(activity,"",26f)).apply{includeFontPadding=false;gravity=Gravity.CENTER}
        day=NativeUi.text(activity,"",12.5f).apply{gravity=Gravity.CENTER}
        addView(NativeUi.column(activity).apply{setPadding(dp(16),dp(7),dp(16),dp(6));background=NativeUi.background(activity,NativeUi.glass,14);addView(clock);addView(day)},LayoutParams(-2,-2,Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply{topMargin=dp(10)})
        // Where the app's Map layers button is: here, only which map.
        addView(MapControls.iconButton(activity,MapControls.LayersIcon(activity),"Choose the map"){}.apply{setOnClickListener{v->Popups.menu(v,listOf(
            Popups.Item("LINZ aerial · 3D"){settings.change{it.copy(base=MapSettings.Base.LINZ)}},Popups.Item("NZ Topo · 2D"){settings.change{it.copy(base=MapSettings.Base.TOPO)}}))}},
            LayoutParams(dp(34),dp(34),Gravity.TOP or Gravity.END).apply{marginEnd=dp(10);topMargin=dp(52)})
        // The figures, over the map's foot.
        title=bold(NativeUi.text(activity,"",19f)).apply{maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        note=NativeUi.text(activity,"",14.5f).apply{setTextColor(NativeUi.muted);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        pause=ImageView(activity).apply{scaleType=ImageView.ScaleType.CENTER
            background=NativeUi.pressable(activity,GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(0xffe8402c.toInt())})
            // Held, not tapped: a pocket must not stop the recording.
            setOnClickListener{if(Recorder.state==Recorder.State.PAUSED)Recorder.resume(activity) else{hintUntil=SystemClock.elapsedRealtime()+4000;note.text="Hold to pause"}}
            setOnLongClickListener{if(Recorder.state!=Recorder.State.RECORDING)false else{Recorder.pause(activity);true}}}
        graph=ImageView(activity).apply{scaleType=ImageView.ScaleType.FIT_XY;contentDescription="Elevation of your walk"}
        val figures=LinearLayout(activity)
        fun figure(label:String):TextView{
            val value=bold(NativeUi.text(activity,"",17f)).apply{maxLines=1}
            figures.addView(NativeUi.column(activity).apply{addView(NativeUi.text(activity,label,12.5f).apply{setTextColor(NativeUi.muted)});addView(value)},LinearLayout.LayoutParams(0,-2,1f))
            return value}
        time=figure("Time");distance=figure("Distance");climbed=figure("Climbed");height=figure("Height")
        val open=NativeUi.text(activity,"Swipe up to unlock",13.5f).apply{setTextColor(NativeUi.muted);gravity=Gravity.CENTER;minHeight=dp(44);isClickable=true;contentDescription="Unlock";setOnClickListener{unlock()}}
        val sheet=object:LinearLayout(activity){
            private val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop;private var downY=0f
            override fun onInterceptTouchEvent(e:MotionEvent):Boolean{if(e.actionMasked==MotionEvent.ACTION_DOWN)downY=e.y;return e.actionMasked==MotionEvent.ACTION_MOVE&&downY-e.y>slop}
            // Any pull upwards, however slow.
            override fun onTouchEvent(e:MotionEvent):Boolean{if(e.actionMasked==MotionEvent.ACTION_UP&&downY-e.y>dp(48))unlock();return true}
        }.apply{orientation=LinearLayout.VERTICAL;setPadding(dp(18),dp(16),dp(18),dp(4));elevation=dp(8).toFloat()
            if(Build.VERSION.SDK_INT>=26)defaultFocusHighlightEnabled=false
            background=GradientDrawable().apply{setColor(NativeUi.paper);val r=dp(26).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)}
            addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL
                addView(NativeUi.column(activity).apply{addView(title);addView(note)},LinearLayout.LayoutParams(0,-2,1f))
                addView(pause,LinearLayout.LayoutParams(dp(52),dp(52)).apply{marginStart=dp(12)})})
            addView(graph,LinearLayout.LayoutParams(-1,dp(54)).apply{topMargin=dp(8)})
            addView(figures,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
            addView(open,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(4)})}
        addView(sheet,LayoutParams(-1,-2,Gravity.BOTTOM))
        sheet.addOnLayoutChangeListener{_,_,t,_,b,_,_,_,_->if(active)onCover(b-t)}
    }
    private fun refresh(now:Boolean){
        val date=java.util.Date();clock.text=java.text.SimpleDateFormat(if(android.text.format.DateFormat.is24HourFormat(activity))"H:mm" else "h:mm",java.util.Locale.getDefault()).format(date)
        val battery=activity.getSystemService(BatteryManager::class.java)?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)?:0
        day.text=java.text.SimpleDateFormat("EEE d MMM",java.util.Locale.getDefault()).format(date)+if(battery in 1..100)" · $battery%" else ""
        val paused=Recorder.state==Recorder.State.PAUSED
        time.text=FieldGeo.duration(Recorder.elapsed())
        val at=SystemClock.elapsedRealtime()
        if(!now&&drawnState==Recorder.state&&at-drawnAt<EVERY&&(hintUntil==0L||at<hintUntil))return
        drawnAt=at;drawnState=Recorder.state;if(at>=hintUntil)hintUntil=0
        val card=RecordingCard.of(paused,Recorder.fixes,Recorder.guide,true)
        title.text=card.title;if(hintUntil==0L||paused)note.text=card.note
        distance.text=FieldGeo.distance(Recorder.distance);climbed.text=FieldGeo.height(Recorder.ascent);height.text=Recorder.altitude?.let(FieldGeo::height)?:"—"
        pause.setImageResource(if(paused)R.drawable.card_resume else R.drawable.card_pause)
        pause.contentDescription=if(paused)"Resume recording" else "Pause recording. Hold"
        graph.visibility=if(card.graph.isEmpty())View.GONE else View.VISIBLE
        val key=31*card.graph.contentHashCode()+(card.done*500).roundToInt()
        if(card.graph.isNotEmpty()&&key!=graphKey){graphKey=key
            graph.setImageBitmap(RecordingNotice.graph(activity,card,activity.resources.displayMetrics.let{it.widthPixels/it.density}-36f,54f))}
    }
    /** The figures and graph are worked out again this often at most, as the notification's. */
    private companion object{const val EVERY=5_000L}
}
