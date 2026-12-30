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
 * seen nor touched: only the map itself, the compass, which map it is and find me. Back shows
 * the phone's own lock screen. */
@SuppressLint("ViewConstructor")
internal class LockPage(private val activity:Activity,private val root:ViewGroup,private val mapHost:ViewGroup,private val terrain:TerrainView,private val settings:MapSettings,private val waypoints:WaypointStore,
    private val location:LocationUi,
    /** What of the map's own still shows. */
    private val seen:List<View>,private val allowed:()->Boolean):FrameLayout(activity){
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
    private lateinit var compass:MapControls.Compass
    private lateinit var shade:View
    fun turned(bearing:Float){if(active)compass.bearing=bearing}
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
    /** Dark icons in the status bar ([on]), or white ones. */
    private fun lightBars(on:Boolean){
        if(Build.VERSION.SDK_INT>=30){val m=android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS;activity.window.insetsController?.setSystemBarsAppearance(if(on)m else 0,m)}
    }
    private fun enter(){
        // Never at the recording's cost: without the page, the notification is still there.
        if(!built){if(runCatching{build()}.isFailure){removeAllViews();return};built=true}
        active=true;Popups.closeMenu()
        for(host in listOf(root,mapHost))for(i in 0 until host.childCount){val v=host.getChildAt(i)
            if(v===mapHost||v in seen)continue
            hidden.add(Triple(v,if(Build.VERSION.SDK_INT>=29)v.transitionAlpha else v.alpha,v.importantForAccessibility))
            if(Build.VERSION.SDK_INT>=29)v.transitionAlpha=0f else v.alpha=0f
            v.importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS}
        root.addView(this,FrameLayout.LayoutParams(-1,-1));elevation=dp(40).toFloat()
        terrain.quiet=true
        // Exported or not makes no difference here: only the phone itself sends this one.
        activity.registerReceiver(present,IntentFilter(Intent.ACTION_USER_PRESENT));Recorder.listen(changed)
        turned(terrain.bearing)
        // Behind the status bar too, its icons white on the shade.
        val top=terrain.topExtra;shade.layoutParams=LayoutParams(-1,dp(128)+top,Gravity.TOP).apply{topMargin=-top}
        lightBars(false);refresh(true);over(true)
    }
    fun leave(){
        if(!active)return
        active=false;main.removeCallbacks(second);main.removeCallbacks(unsay);unsay.run();over(false)
        runCatching{activity.unregisterReceiver(present)};Recorder.unlisten(changed)
        for((v,alpha,access) in hidden){if(Build.VERSION.SDK_INT>=29)v.transitionAlpha=alpha else v.alpha=alpha;v.importantForAccessibility=access}
        hidden.clear();lightBars(!NativeUi.dark);terrain.quiet=false;Popups.closeMenu();root.removeView(this);onGone()
    }
    private fun unlock(){
        val keys=activity.getSystemService(KeyguardManager::class.java)
        if(keys==null||!keys.isKeyguardLocked){leave();return}
        if(Build.VERSION.SDK_INT>=26)keys.requestDismissKeyguard(activity,object:KeyguardManager.KeyguardDismissCallback(){override fun onDismissSucceeded(){leave()}})
    }
    // Touches beside its own views are the map's; never another view's.
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e:MotionEvent):Boolean{
        val at=IntArray(2);getLocationInWindow(at);val to=IntArray(2);terrain.getLocationInWindow(to)
        val copy=MotionEvent.obtain(e);copy.offsetLocation((at[0]-to[0]).toFloat(),(at[1]-to[1]).toFloat());terrain.dispatchTouchEvent(copy);copy.recycle()
        return true
    }
    private fun bold(v:TextView)=v.apply{setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))}
    @SuppressLint("ClickableViewAccessibility")
    private fun build(){
        // The time as on a lock screen, white on a shade that runs up behind the status bar.
        clipChildren=false
        shade=View(activity).apply{importantForAccessibility=IMPORTANT_FOR_ACCESSIBILITY_NO
            background=GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,intArrayOf(0xF00B1218.toInt(),0xD00B1218.toInt(),0xA80B1218.toInt(),0x000B1218))}
        addView(shade,LayoutParams(-1,dp(128),Gravity.TOP))
        clock=bold(NativeUi.text(activity,"",46f)).apply{includeFontPadding=false;setTextColor(0xffffffff.toInt())}
        day=NativeUi.text(activity,"",14.5f).apply{setTextColor(0xffffffff.toInt())}
        addView(NativeUi.column(activity).apply{addView(clock);addView(day)},LayoutParams(-2,-2,Gravity.TOP or Gravity.START).apply{marginStart=dp(20);topMargin=dp(8)})
        // The map's buttons in one block: the compass, which map, and find me.
        compass=MapControls.Compass(activity){terrain.compass(settings.state.threeD)}
        val layers=MapControls.iconButton(activity,MapControls.LayersIcon(activity),"Choose the map"){}.apply{setOnClickListener{v->Popups.menu(v,listOf(
            Popups.Item("LINZ aerial · 3D"){settings.change{it.copy(base=MapSettings.Base.LINZ)}},Popups.Item("NZ Topo · 2D"){settings.change{it.copy(base=MapSettings.Base.TOPO)}}))}}
        addView(NativeUi.column(activity).apply{background=MapControls.tile(activity,11);elevation=dp(2).toFloat();clipToOutline=true
            for((i,b) in listOf(compass,layers,location.another()).withIndex()){
                if(i>0)addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
                b.background=NativeUi.pressable(activity,null);b.elevation=0f;addView(b,LinearLayout.LayoutParams(dp(46),dp(46)))}},
            LayoutParams(dp(46),-2,Gravity.TOP or Gravity.END).apply{marginEnd=dp(10);topMargin=dp(10)})
        // The figures, over the map's foot.
        title=bold(NativeUi.text(activity,"",19f)).apply{maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        note=NativeUi.text(activity,"",14.5f).apply{setTextColor(NativeUi.muted);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        pause=ImageView(activity).apply{scaleType=ImageView.ScaleType.CENTER
            background=NativeUi.pressable(activity,GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(0xffe8402c.toInt())})
            setOnClickListener{if(Recorder.state==Recorder.State.PAUSED)Recorder.resume(activity) else Recorder.pause(activity)}}
        // One tap: a waypoint here, named by the time; its name and symbol can be changed in the app.
        val mark=ImageView(activity).apply{scaleType=ImageView.ScaleType.CENTER;setImageResource(R.drawable.card_waypoint);setColorFilter(NativeUi.ink);contentDescription="Save a waypoint here"
            background=NativeUi.pressable(activity,GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(NativeUi.surface);setStroke(dp(1),NativeUi.line)})
            setOnClickListener{waypoint()}}
        savedText=NativeUi.text(activity,"",15f).apply{maxLines=2}
        savedUndo=bold(NativeUi.text(activity,"Undo",15f)).apply{setTextColor(NativeUi.link);gravity=Gravity.CENTER;minWidth=dp(64);minHeight=dp(48);isClickable=true;contentDescription="Undo the waypoint"
            setOnClickListener{savedId?.let{waypoints.delete(it)};savedId=null;say("Waypoint removed",null)}}
        saved=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(48);setPadding(dp(16),0,dp(4),0);background=NativeUi.background(activity,NativeUi.paper,14);elevation=dp(6).toFloat();visibility=GONE;isClickable=true
            accessibilityLiveRegion=ACCESSIBILITY_LIVE_REGION_POLITE
            addView(savedText,LinearLayout.LayoutParams(0,-2,1f));addView(savedUndo)}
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
                addView(mark,LinearLayout.LayoutParams(dp(52),dp(52)).apply{marginStart=dp(12)})
                addView(pause,LinearLayout.LayoutParams(dp(52),dp(52)).apply{marginStart=dp(12)})})
            addView(graph,LinearLayout.LayoutParams(-1,dp(54)).apply{topMargin=dp(8)})
            addView(figures,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
            addView(open,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(4)})}
        addView(sheet,LayoutParams(-1,-2,Gravity.BOTTOM))
        sheet.addOnLayoutChangeListener{_,_,t,_,b,_,_,_,_->if(active)onCover(b-t)
            // Above the scale bar.
            val up=b-t+dp(44);val p=saved.layoutParams as LayoutParams;if(p.bottomMargin!=up)saved.post{p.bottomMargin=up;saved.layoutParams=p}}
        addView(saved,LayoutParams(-1,-2,Gravity.BOTTOM).apply{marginStart=dp(12);marginEnd=dp(12);bottomMargin=dp(300)})
    }
    private lateinit var saved:LinearLayout
    private lateinit var savedText:TextView
    private lateinit var savedUndo:TextView
    private var savedId:String?=null;private var savedAt=0L
    private val unsay=Runnable{saved.visibility=GONE;savedId=null}
    private fun say(words:String,id:String?){
        savedText.text=words;savedId=id;savedUndo.visibility=if(id==null)GONE else VISIBLE;saved.visibility=VISIBLE
        main.removeCallbacks(unsay);main.postDelayed(unsay,if(id==null)3000 else 7000)
    }
    private fun waypoint(){
        // Tapped twice by a cold finger: one waypoint.
        val at=SystemClock.elapsedRealtime();if(savedId!=null&&at-savedAt<1500)return
        // Where the phone is now, else where the recording last was, if only just.
        val here=location.now()?:Recorder.fixes.lastOrNull()?.takeIf{System.currentTimeMillis()-it.time<20_000}?.point
        if(here==null){say("Still looking for your position. Try again in a moment.",null);return}
        val w=Waypoint(java.util.UUID.randomUUID().toString(),"Waypoint ${timeNow()}",Waypoint.KINDS.indexOf("Flag"),"",here,Recorder.altitude,System.currentTimeMillis())
        waypoints.save(w);savedAt=at;say("Saved ${w.name}",w.id)
    }
    private fun timeNow()=java.text.SimpleDateFormat(if(android.text.format.DateFormat.is24HourFormat(activity))"H:mm" else "h:mm",java.util.Locale.getDefault()).format(java.util.Date())
    private fun refresh(now:Boolean){
        val date=java.util.Date();clock.text=timeNow()
        val battery=activity.getSystemService(BatteryManager::class.java)?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)?:0
        day.text=java.text.SimpleDateFormat("EEE d MMM",java.util.Locale.getDefault()).format(date)+if(battery in 1..100)" · $battery%" else ""
        val paused=Recorder.state==Recorder.State.PAUSED
        time.text=FieldGeo.duration(Recorder.elapsed())
        val at=SystemClock.elapsedRealtime()
        if(!now&&drawnState==Recorder.state&&at-drawnAt<EVERY)return
        drawnAt=at;drawnState=Recorder.state
        val card=RecordingCard.of(paused,Recorder.fixes,Recorder.guide,true)
        title.text=card.title;note.text=card.note
        distance.text=FieldGeo.distance(Recorder.distance);climbed.text=FieldGeo.height(Recorder.ascent);height.text=Recorder.altitude?.let(FieldGeo::height)?:"—"
        pause.setImageResource(if(paused)R.drawable.card_resume else R.drawable.card_pause)
        pause.contentDescription=if(paused)"Resume recording" else "Pause recording"
        graph.visibility=if(card.graph.isEmpty())View.GONE else View.VISIBLE
        val key=31*card.graph.contentHashCode()+(card.done*500).roundToInt()
        if(card.graph.isNotEmpty()&&key!=graphKey){graphKey=key
            graph.setImageBitmap(RecordingNotice.graph(activity,card,activity.resources.displayMetrics.let{it.widthPixels/it.density}-36f,54f))}
    }
    /** The figures and graph are worked out again this often at most, as the notification's. */
    private companion object{const val EVERY=5_000L}
}
