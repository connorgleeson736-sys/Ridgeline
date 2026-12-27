package nz.ridgeline.nativeapp

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The walk over the lock screen: a large NZ Topo map, the elevation and the figures. Put in
 * front of the app when the phone is locked with it open and recording, so it is there as soon
 * as the screen comes on. A page of its own: nothing else of the app can be reached from it
 * without unlocking. Back shows the phone's own lock screen. */
class LockPage:Activity(){
    companion object{
        /** Shows it if the screen has just gone off (MainActivity, as it pauses). */
        fun show(a:Activity){
            if(Recorder.state==Recorder.State.IDLE||!Recorder.showsPage(a)||!Recorder.showsPosition(a))return
            if(a.isFinishing||a.isChangingConfigurations||a.getSystemService(PowerManager::class.java)?.isInteractive!=false)return
            runCatching{a.startActivity(Intent(a,LockPage::class.java).addFlags(Intent.FLAG_ACTIVITY_NO_ANIMATION or Intent.FLAG_ACTIVITY_SINGLE_TOP))}
        }
        /** The card and the map are worked out again this often at most, as the notification's. */
        private const val EVERY=5_000L
    }
    private fun dp(v:Int)=NativeUi.dp(this,v)
    private val main=Handler(Looper.getMainLooper())
    private lateinit var map:LockMap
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
    private lateinit var zoom:TextView
    private lateinit var locate:TextView
    private var drawnAt=0L;private var drawnState=Recorder.State.IDLE;private var graphKey=0
    private var hintUntil=0L
    private val changed:()->Unit={refresh(false)}
    private val second=object:Runnable{override fun run(){refresh(false);main.postDelayed(this,1000)}}
    /** Unlocked (a fingerprint on the way): the app under this is what is wanted. */
    private val phone=object:BroadcastReceiver(){override fun onReceive(c:Context,i:Intent){
        if(i.action==Intent.ACTION_USER_PRESENT)leave() else main.postDelayed({leaveIfUnlocked()},600)}}

    override fun onCreate(state:Bundle?){
        super.onCreate(state)
        if(Recorder.state==Recorder.State.IDLE)Recorder.restore(this)
        if(Recorder.state==Recorder.State.IDLE){leave();return}
        if(Build.VERSION.SDK_INT>=27)setShowWhenLocked(true)
        else @Suppress("DEPRECATION") window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
        // Never at the recording's cost: without the page, the notification is still there.
        if(runCatching{build()}.isFailure){leave();return}
        val filter=IntentFilter(Intent.ACTION_USER_PRESENT).apply{addAction(Intent.ACTION_SCREEN_ON)}
        registerReceiver(phone,filter);listening=true
        Recorder.listen(changed)
    }
    private var listening=false
    override fun onStart(){super.onStart();if(listening){refresh(true);main.removeCallbacks(second);main.postDelayed(second,1000)}}
    override fun onStop(){main.removeCallbacks(second);if(listening)map.rest();super.onStop()}
    override fun onDestroy(){if(listening){unregisterReceiver(phone);Recorder.unlisten(changed);map.rest()};main.removeCallbacksAndMessages(null);super.onDestroy()}
    override fun onWindowFocusChanged(on:Boolean){super.onWindowFocusChanged(on);if(on&&listening)hideBars()}
    private fun leave(){if(!isFinishing){finish();@Suppress("DEPRECATION") overridePendingTransition(0,0)}}
    /** The screen came on before the phone had locked itself. */
    private fun leaveIfUnlocked(){
        if(getSystemService(PowerManager::class.java)?.isInteractive==true&&getSystemService(KeyguardManager::class.java)?.isKeyguardLocked==false)leave()
    }
    private fun unlock(){
        val keys=getSystemService(KeyguardManager::class.java)
        if(keys==null||!keys.isKeyguardLocked){leave();return}
        if(Build.VERSION.SDK_INT>=26)keys.requestDismissKeyguard(this,object:KeyguardManager.KeyguardDismissCallback(){override fun onDismissSucceeded(){leave()}})
    }
    private fun hideBars(){
        if(Build.VERSION.SDK_INT>=30){window.setDecorFitsSystemWindows(false)
            window.insetsController?.apply{val light=android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                setSystemBarsAppearance(if(NativeUi.dark)0 else light,light);hide(WindowInsets.Type.statusBars());systemBarsBehavior=android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE}}
        else @Suppress("DEPRECATION") {window.decorView.systemUiVisibility=View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or (if(NativeUi.dark)0 else View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR)}
    }
    private fun bold(v:TextView)=v.apply{setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))}
    private fun pill(label:String)=TextView(this).apply{text=label;textSize=15f;bold(this);setTextColor(Color.rgb(32,35,39));gravity=Gravity.CENTER;includeFontPadding=false
        setPadding(dp(14),0,dp(16),0);minHeight=dp(44);background=GradientDrawable().apply{setColor(0xf2ffffff.toInt());setStroke(dp(1),0x33000000);cornerRadius=dp(22).toFloat()};isClickable=true}
    @SuppressLint("ClickableViewAccessibility")
    private fun build(){
        if(Build.VERSION.SDK_INT>=28)window.attributes=window.attributes.apply{layoutInDisplayCutoutMode=WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES}
        val root=FrameLayout(this).apply{setBackgroundColor(NativeUi.paper)}
        map=LockMap(this).apply{moved={locate.visibility=if(it)View.VISIBLE else View.GONE}}
        root.addView(map,FrameLayout.LayoutParams(-1,-1))
        val paper=NativeUi.paper;val clear=paper and 0xffffff
        clock=bold(NativeUi.text(this,"",30f)).apply{includeFontPadding=false}
        day=NativeUi.text(this,"",14.5f)
        val top=LinearLayout(this).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(20),dp(14),dp(20),dp(26))
            background=GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,intArrayOf(clear or 0xf0000000.toInt(),clear or 0xc0000000.toInt(),clear))
            addView(clock,LinearLayout.LayoutParams(0,-2,1f));addView(day)}
        root.addView(top,FrameLayout.LayoutParams(-1,-2,Gravity.TOP))
        // The figures, over the map's foot.
        title=bold(NativeUi.text(this,"",19f)).apply{maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        note=NativeUi.text(this,"",14.5f).apply{setTextColor(NativeUi.muted);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        pause=ImageView(this).apply{scaleType=ImageView.ScaleType.CENTER
            background=NativeUi.pressable(this@LockPage,GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(0xffe8402c.toInt())})
            // Held, not tapped: a pocket must not stop the recording.
            setOnClickListener{if(Recorder.state==Recorder.State.PAUSED)Recorder.resume(this@LockPage) else{hintUntil=SystemClock.elapsedRealtime()+4000;note.text="Hold to pause"}}
            setOnLongClickListener{if(Recorder.state!=Recorder.State.RECORDING)false else{Recorder.pause(this@LockPage);true}}}
        graph=ImageView(this).apply{scaleType=ImageView.ScaleType.FIT_XY;contentDescription="Elevation of your walk"}
        val figures=LinearLayout(this)
        fun figure(label:String):TextView{
            val value=bold(NativeUi.text(this,"",17f)).apply{maxLines=1}
            figures.addView(NativeUi.column(this).apply{addView(NativeUi.text(this@LockPage,label,12.5f).apply{setTextColor(NativeUi.muted)});addView(value)},LinearLayout.LayoutParams(0,-2,1f))
            return value}
        time=figure("Time");distance=figure("Distance");climbed=figure("Climbed");height=figure("Height")
        val open=NativeUi.text(this,"Swipe up to unlock",13.5f).apply{setTextColor(NativeUi.muted);gravity=Gravity.CENTER;minHeight=dp(44);isClickable=true;contentDescription="Unlock";setOnClickListener{unlock()}}
        val sheet=object:LinearLayout(this){
            private val swipe=GestureDetector(context,object:GestureDetector.SimpleOnGestureListener(){
                override fun onDown(e:MotionEvent)=true
                override fun onFling(a:MotionEvent?,b:MotionEvent,vx:Float,vy:Float):Boolean{if(vy<-dp(300)&&abs(vy)>abs(vx)){unlock();return true};return false}})
            private val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop;private var downY=0f
            override fun onInterceptTouchEvent(e:MotionEvent):Boolean{swipe.onTouchEvent(e);if(e.actionMasked==MotionEvent.ACTION_DOWN)downY=e.y;return e.actionMasked==MotionEvent.ACTION_MOVE&&downY-e.y>slop}
            override fun onTouchEvent(e:MotionEvent):Boolean{swipe.onTouchEvent(e);return true}
        }.apply{orientation=LinearLayout.VERTICAL;setPadding(dp(18),dp(16),dp(18),0);elevation=dp(8).toFloat()
            if(Build.VERSION.SDK_INT>=26)defaultFocusHighlightEnabled=false
            background=GradientDrawable().apply{setColor(NativeUi.paper);val r=dp(26).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)}
            addView(LinearLayout(this@LockPage).apply{gravity=Gravity.CENTER_VERTICAL
                addView(NativeUi.column(this@LockPage).apply{addView(title);addView(note)},LinearLayout.LayoutParams(0,-2,1f))
                addView(pause,LinearLayout.LayoutParams(dp(52),dp(52)).apply{marginStart=dp(12)})})
            addView(graph,LinearLayout.LayoutParams(-1,dp(54)).apply{topMargin=dp(8)})
            addView(figures,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
            addView(open,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(4)})}
        root.addView(sheet,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM))
        zoom=pill("").apply{setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.card_zoom,0,0,0);compoundDrawablePadding=dp(6)
            setOnClickListener{if(map.free)map.follow() else{Recorder.zoomCard(this@LockPage);map.follow()};refresh(true)}}
        locate=pill("Back to you").apply{visibility=View.GONE;setOnClickListener{map.follow()}}
        val buttons=LinearLayout(this).apply{addView(zoom);addView(locate,LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(8)})}
        root.addView(buttons,FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.START).apply{marginStart=dp(14)})
        // In the corner with less of the route under it.
        map.placed={right->val p=buttons.layoutParams as FrameLayout.LayoutParams;val g=Gravity.BOTTOM or if(right)Gravity.END else Gravity.START
            if(p.gravity!=g){p.gravity=g;p.marginEnd=dp(14);buttons.post{buttons.requestLayout()}}}
        sheet.addOnLayoutChangeListener{_,_,t,_,b,_,_,_,_->
            map.room(top.height-dp(14),b-t)
            val p=buttons.layoutParams as FrameLayout.LayoutParams;val m=b-t+dp(14);if(p.bottomMargin!=m){p.bottomMargin=m;buttons.post{buttons.requestLayout()}}}
        root.setOnApplyWindowInsetsListener{_,i->
            val head:Int;val foot:Int
            if(Build.VERSION.SDK_INT>=30){head=i.getInsetsIgnoringVisibility(WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout()).top;foot=i.getInsetsIgnoringVisibility(WindowInsets.Type.navigationBars()).bottom}
            else @Suppress("DEPRECATION") {head=max(i.stableInsetTop,if(Build.VERSION.SDK_INT>=28)i.displayCutout?.safeInsetTop?:0 else 0);foot=i.stableInsetBottom}
            top.setPadding(dp(20),head+dp(6),dp(20),dp(26));sheet.setPadding(dp(18),dp(16),dp(18),foot);i}
        window.statusBarColor=Color.TRANSPARENT;window.navigationBarColor=Color.TRANSPARENT
        if(Build.VERSION.SDK_INT>=29)window.isNavigationBarContrastEnforced=false
        setContentView(root,ViewGroup.LayoutParams(-1,-1));hideBars()
    }
    private fun refresh(now:Boolean){
        if(Recorder.state==Recorder.State.IDLE){leave();return}
        val date=java.util.Date();clock.text=java.text.SimpleDateFormat(if(android.text.format.DateFormat.is24HourFormat(this))"H:mm" else "h:mm",java.util.Locale.getDefault()).format(date)
        val battery=getSystemService(BatteryManager::class.java)?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)?:0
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
            graph.setImageBitmap(RecordingNotice.graph(this,card,resources.displayMetrics.let{it.widthPixels/it.density}-36f,54f))}
        val step=Recorder.mapStep(this);val label=CardMap.label(step,Recorder.guide!=null)
        zoom.text=label;zoom.contentDescription="Map shows $label. Change"
        map.update(step)
    }
}

/** The page's map: NZ Topo tiles (CardMapImage's, on the phone or fetched where there is
 * signal), the route and you. Follows you until it is dragged or pinched. */
@SuppressLint("ViewConstructor")
internal class LockMap(context:Context):View(context){
    private val d=resources.displayMetrics.density
    /** Told when it stops ([true]) or starts following you. */
    var moved:(Boolean)->Unit={}
    /** Told which corner its buttons are better in. */
    var placed:(Boolean)->Unit={}
    var free=false;private set
    private var x=0.0;private var y=0.0;private var scale=0.0 // the middle of the clear part, and world units to a pixel
    private var topRoom=0;private var footRoom=0
    private var step=0
    private var here:Coordinate?=null
    private var walked=DoubleArray(0);private var breaks=BooleanArray(0);private var ahead=DoubleArray(0);private var following=false
    /** Tiles drawn from ([key]); a missing one is asked for again after a while. */
    private val tiles=object:android.util.LruCache<Long,Bitmap>(28*1024*1024){override fun sizeOf(k:Long,b:Bitmap)=b.byteCount}
    private val asked=HashSet<Long>();private val without=HashMap<Long,Long>()
    @Volatile private var wanted:Set<Long> =emptySet()
    private var got=false;private var round=0
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private fun key(z:Int,x:Int,y:Int)=(z.toLong() shl 50)or(x.toLong() shl 25)or y.toLong()
    private val midX get()=width/2.0
    private val midY get()=(topRoom+height-footRoom)/2.0

    /** The page's clock and figures cover this much of it (pixels). */
    fun room(top:Int,foot:Int){if(top==topRoom&&foot==footRoom)return;topRoom=top;footRoom=foot;post{place();invalidate()}}
    fun update(step:Int){
        this.step=step;val fixes=Recorder.fixes
        here=fixes.lastOrNull()?.point
        walked=flat(fixes.map{it.point});breaks=BooleanArray(fixes.size){it==0||fixes[it].gap||TrackLog.jump(fixes[it-1],fixes[it])}
        val rest=Recorder.guide?.rest().orEmpty();ahead=flat(rest);following=rest.isNotEmpty()
        val now=SystemClock.elapsedRealtime();without.entries.removeAll{it.value<now}
        place();invalidate()
    }
    private fun flat(p:List<Coordinate>)=DoubleArray(p.size*2){if(it%2==0)CardMap.x(p[it/2]) else CardMap.y(p[it/2])}
    fun follow(){free=false;moved(false);place();invalidate()}
    /** Out of sight: its pictures are let go. */
    fun rest(){round++;wanted=emptySet();asked.clear();tiles.evictAll()}
    private fun place(){
        val at=here?:return;val h=height-topRoom-footRoom;if(free||width==0||h<=0)return
        val guide=Recorder.guide
        val v=CardMap.view(at,guide?.rest().orEmpty(),if(step==2)guide?.line?.map{it.point}.orEmpty() else emptyList(),if(step==2)Recorder.fixes.map{it.point} else emptyList(),step,width/d.toDouble(),h/d.toDouble())
        x=v.x;y=v.y;scale=v.scale/d;placed(CardMap.buttonRight(v,at,guide?.rest().orEmpty()))
    }
    override fun onSizeChanged(w:Int,h:Int,ow:Int,oh:Int){place()}
    private fun shift(dx:Float,dy:Float){if(scale==0.0)return
        if(!free){free=true;moved(true)}
        x=(x-dx*scale).coerceIn(0.0,1.0);y=(y-dy*scale).coerceIn(0.0,1.0);invalidate()}
    private val pinch=ScaleGestureDetector(context,object:ScaleGestureDetector.SimpleOnScaleGestureListener(){
        override fun onScale(g:ScaleGestureDetector):Boolean{if(scale==0.0)return false
            val next=(scale/g.scaleFactor).coerceIn(CLOSEST/d,FARTHEST/d)
            // What is under the fingers stays there.
            val ax=g.focusX-midX;val ay=g.focusY-midY;x+=ax*(scale-next);y+=ay*(scale-next);scale=next
            if(!free){free=true;moved(true)};invalidate();return true}
    }).apply{isQuickScaleEnabled=false}
    private val drag=GestureDetector(context,object:GestureDetector.SimpleOnGestureListener(){
        override fun onDown(e:MotionEvent)=true
        override fun onScroll(a:MotionEvent?,b:MotionEvent,dx:Float,dy:Float):Boolean{shift(-dx,-dy);return true}
    })
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e:MotionEvent):Boolean{pinch.onTouchEvent(e);drag.onTouchEvent(e);return true}

    override fun onDraw(canvas:Canvas){
        canvas.drawColor(PAPER)
        val at=here
        if(at==null||scale==0.0){words(canvas,"Finding GPS…");return}
        val z=CardMap.View(x,y,scale*d,width/d.toDouble(),height/d.toDouble()).zoom(d.toDouble());val n=(1 shl z).toDouble()
        fun sx(v:Double)=((v-x)/scale+midX).toFloat()
        fun sy(v:Double)=((v-y)/scale+midY).toFloat()
        fun cell(v:Double)=kotlin.math.floor(v*n).toInt().coerceIn(0,(1 shl z)-1)
        val x0=cell(x-midX*scale);val x1=cell(x+(width-midX)*scale);val y0=cell(y-midY*scale);val y1=cell(y+(height-midY)*scale)
        val need=LinkedHashSet<Long>();var any=false
        val order=(y0..y1).flatMap{b->(x0..x1).map{a->a to b}}.sortedBy{(a,b)->abs(sx((a+.5)/n)-midX)+abs(sy((b+.5)/n)-midY)}
        paint.style=Paint.Style.FILL;paint.alpha=255
        for((a,b) in order){
            val k=key(z,a,b);val box=RectF(sx(a/n).roundToInt().toFloat(),sy(b/n).roundToInt().toFloat(),sx((a+1)/n).roundToInt().toFloat(),sy((b+1)/n).roundToInt().toFloat())
            val own=tiles.get(k)
            if(own!=null){canvas.drawBitmap(own,null,box,paint);any=true;continue}
            need.add(k)
            // Until it comes: what is already here of a coarser one.
            for(up in 1..6){if(z-up<0)break
                val wide=tiles.get(key(z-up,a shr up,b shr up))?:continue
                val f=1 shl up;val s=wide.width/f.toFloat();val ox=(a%f)*s;val oy=(b%f)*s
                canvas.drawBitmap(wide,android.graphics.Rect(ox.toInt(),oy.toInt(),max((ox+s).toInt(),ox.toInt()+1),max((oy+s).toInt(),oy.toInt()+1)),box,paint);any=true;break}
        }
        wanted=need
        for(k in need)if(k !in asked&&k !in without)load(k)
        if(!any&&asked.isEmpty())words(canvas,"No NZ Topo map saved here")
        fun line(p:DoubleArray,colour:Int,width:Float,from:(Int)->Boolean){
            if(p.size<4)return
            // Only what is near the screen: a very long path may not be drawn at all.
            val path=Path();val m=60*d;var lx=0f;var ly=0f;var down=false
            for(i in 0 until p.size/2){val px=sx(p[2*i]);val py=sy(p[2*i+1])
                if(i==0||from(i)){lx=px;ly=py;down=false;continue}
                if(i<p.size/2-1&&!from(i+1)&&abs(px-lx)+abs(py-ly)<d)continue
                val out=max(px,lx)<-m||min(px,lx)>this.width+m||max(py,ly)<-m||min(py,ly)>height+m
                if(out)down=false else{if(!down)path.moveTo(lx,ly);path.lineTo(px,py);down=true}
                lx=px;ly=py}
            paint.style=Paint.Style.STROKE;paint.strokeJoin=Paint.Join.ROUND;paint.strokeCap=Paint.Cap.ROUND
            paint.color=Color.WHITE;paint.alpha=215;paint.strokeWidth=(width+2.8f)*d;canvas.drawPath(path,paint)
            paint.color=colour;paint.strokeWidth=width*d;canvas.drawPath(path,paint)
        }
        line(walked,if(following)WALKED else RED,3.4f){breaks.getOrElse(it){false}}
        line(ahead,RED,4f){false}
        val px=sx(CardMap.x(at));val py=sy(CardMap.y(at))
        paint.style=Paint.Style.FILL;paint.color=Color.WHITE;canvas.drawCircle(px,py,9.5f*d,paint);paint.color=HERE;canvas.drawCircle(px,py,7f*d,paint)
    }
    private fun words(canvas:Canvas,s:String){paint.style=Paint.Style.FILL;paint.color=Color.rgb(98,103,111);paint.textSize=15f*resources.displayMetrics.scaledDensity;paint.textAlign=Paint.Align.CENTER
        canvas.drawText(s,midX.toFloat(),(midY-34*d).toFloat(),paint)}
    private fun load(k:Long){
        asked.add(k);val turn=round;val z=(k shr 50).toInt();val tx=((k shr 25)and 0x1ffffff).toInt();val ty=(k and 0x1ffffff).toInt()
        CardMapImage.tile(context.applicationContext,z,tx,ty,{k in wanted}){b,whole->
            if(turn!=round)return@tile
            asked.remove(k)
            if(b!=null)tiles.put(k,b)
            // Not to be had, or part of a coarser one: tried again later.
            if(b==null&&k in wanted)without[k]=SystemClock.elapsedRealtime()+AGAIN
            else if(!whole&&b!=null)postDelayed({if(turn==round){tiles.remove(k);invalidate()}},AGAIN)
            invalidate()
        }
    }
    private companion object{
        const val RED=0xffe8402c.toInt();const val WALKED=0xff6f757d.toInt();const val HERE=0xff2277dd.toInt();const val PAPER=0xfff3f4ef.toInt()
        const val AGAIN=60_000L
        /** World units to a point: about 0.3 m of ground, and about 250 m. */
        const val CLOSEST=1.0e-8;const val FARTHEST=8.5e-6
    }
}
