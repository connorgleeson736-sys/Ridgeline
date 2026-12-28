package nz.ridgeline.nativeapp

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.*
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*
import kotlin.math.*

/** Tools for being out there: press and hold the map for a point's grid reference
 * (Topo50 and NZTM), waypoints, a ruler with bearings, and GPS track recording. They share
 * one compact bottom bar, sized to what it shows; one bottom bar shows at a time. */
internal class FieldUi(private val activity:Activity,private val root:FrameLayout,private val mapHost:FrameLayout,private val terrain:TerrainView,
                       private val loader:TileLoader,private val planner:PlannerUi){
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    private fun dpf(v:Float)=v*activity.resources.displayMetrics.density
    private val main=Handler(Looper.getMainLooper())
    val waypoints=WaypointStore(activity)
    private val magnetic by lazy{runCatching{MagneticModel(activity.assets.open("wmm/WMM2025.COF").bufferedReader().use{it.readText()})}.getOrNull()}
    /** A bar opened: the other bottom bars close. */
    var onShown:()->Unit={}
    var onCover:(Int)->Unit={}
    var onInset:(Int)->Unit={}
    /** The recording chip was shown or hidden. */
    var onRecordChip:(Boolean)->Unit={}

    // ---- The bar ----
    /** Vertical drags anywhere in the top of the bar move it, as the offline bar's do (not
     * only the thin grip row). */
    private val panel=object:LinearLayout(activity){
        override fun performClick():Boolean{super.performClick();return true}
        private val slop=android.view.ViewConfiguration.get(activity).scaledTouchSlop
        private var downX=0f;private var downY=0f;private var candidate=false;private var owning=false
        override fun onInterceptTouchEvent(e:android.view.MotionEvent):Boolean{
            when(e.actionMasked){
                android.view.MotionEvent.ACTION_DOWN->{downX=e.rawX;downY=e.rawY;owning=false;candidate=e.y>=dp(SheetMotion.GRIP_DP)&&e.y<dp(DRAG_ZONE_DP)}
                android.view.MotionEvent.ACTION_MOVE->if(candidate&&!owning){val dy=e.rawY-downY;val dx=e.rawX-downX
                    if(abs(dy)>slop&&abs(dy)>abs(dx)){owning=true;beginDrag(downY);dragTo(e.rawY);return true}}
                android.view.MotionEvent.ACTION_UP,android.view.MotionEvent.ACTION_CANCEL->candidate=false
            }
            return false
        }
        override fun onTouchEvent(e:android.view.MotionEvent):Boolean{
            if(!owning)return super.onTouchEvent(e)
            when(e.actionMasked){
                android.view.MotionEvent.ACTION_MOVE->dragTo(e.rawY)
                android.view.MotionEvent.ACTION_UP->{owning=false;endDrag(e.rawY,false)}
                android.view.MotionEvent.ACTION_CANCEL->{owning=false;endDrag(e.rawY,true)}
            }
            return true
        }
    }.apply{
        orientation=LinearLayout.VERTICAL;visibility=View.GONE;isClickable=true
        background=GradientDrawable().apply{setColor(NativeUi.paper);val r=dpf(20f);cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)}
        clipToOutline=true;elevation=dpf(12f);clipChildren=false
    }
    /** Back to the route (or track) a waypoint was tapped over: an arrow just before the name. */
    private val backArrow=NativeUi.backLabel(activity,""){}.apply{visibility=View.GONE;contentDescription="Back to route"
        compoundDrawablePadding=0;setPadding(0,0,dp(8),0)}
    private var detour:(()->Unit)?=null
    /** Shows Back to [again] (the route or offline page this waypoint card was opened over)
     * while the card is up; false when the bar is not a waypoint card. */
    fun backTo(again:()->Unit):Boolean{if(mode!=Mode.WAYPOINT)return false;detour=again;(content.getChildAt(0) as? LinearLayout)?.let(::placeBack);return true}
    /** The arrow leads the waypoint's name row (on the name's line, the name kept where it was). */
    private fun placeBack(head:LinearLayout){
        (backArrow.parent as? ViewGroup)?.removeView(backArrow)
        if(detour==null){backArrow.visibility=View.GONE;return}
        backArrow.visibility=View.VISIBLE
        head.addView(backArrow,0,LinearLayout.LayoutParams(-2,dp(26)))}
    /** The bar closed (× , Back, or another bar opening). */
    var onHidden:()->Unit={}
    private val close=NativeUi.button(activity,"×"){}.apply{contentDescription="Close";background=null;textSize=19f;setPadding(0,0,0,0)}
    // Not clipped: a waypoint's name rises into the grip row above it.
    private val content=NativeUi.column(activity).apply{setPadding(dp(16),0,dp(16),dp(12));clipChildren=false;clipToPadding=false}
    private enum class Mode{NONE,POINT,WAYPOINT,EDIT,MEASURE,RECORD}
    private var mode=Mode.NONE
    /** One of its bars is open. */
    val open get()=mode!=Mode.NONE
    /** After a waypoint added while recording, the recording bar comes back. */
    private var returnToRecording=false

    // ---- Recording chip (left column, under locate; only while a track is recording) ----
    private val recordIcon=RecordIcon()
    val recordChip=TextView(activity).apply{textSize=13f;setTextColor(NativeUi.ink);setTypeface(null,Typeface.BOLD);gravity=Gravity.CENTER_VERTICAL;maxLines=1
        setCompoundDrawablesRelative(recordIcon.also{it.setBounds(0,0,dp(20),dp(20))},null,null,null);compoundDrawablePadding=dp(6)
        setPadding(dp(10),0,dp(12),0);background=NativeUi.pressable(activity,NativeUi.background(activity,NativeUi.surface,18));elevation=dp(2).toFloat()
        isClickable=true;visibility=View.GONE;setOnClickListener{showRecording()}}

    /** The kea menu's Create new: a small menu under the button (Route, Track, Waypoint,
     * Offline map, Import GPX, then Measure under a line). A tap elsewhere closes it. */
    fun showCreate(anchor:View){
        val idle=Recorder.state==Recorder.State.IDLE
        fun go(action:()->Unit):()->Unit={planner.dismissDrawer();action()}
        Popups.menu(anchor,listOf(
            Popups.Item("Route",icon=PathIcon(ICON_ROUTE),action=go{planner.newRoute()}),
            Popups.Item(if(idle)"Record" else "Recording · ${FieldGeo.duration(Recorder.elapsed())}",icon=RecordIcon().also{it.state=Recorder.state},description=if(idle)"Record a GPS track" else "Show recording",action=go{recordTapped()}),
            Popups.Item("Waypoint",icon=WaypointIcon(0,false),description="Add a waypoint here",action=go{waypointHere()}),
            Popups.Item("Offline map",icon=PathIcon(ICON_OFFLINE),description="Create a new offline download",action=go{planner.onOffline()}),
            Popups.Item("Import GPX",icon=PathIcon(ICON_IMPORT),action=go{planner.importGpx()}),
            Popups.Item("Measure",icon=RulerIcon().also{it.on=true},divider=true,description="Measure distance and bearing",action=go{startMeasure(null)})),alignStart=true)
    }
    /** Simple line icons for the Create new list (24-unit paths, as the previews). */
    private inner class PathIcon(private val kind:Int):Drawable(){
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeCap=Paint.Cap.ROUND;strokeJoin=Paint.Join.ROUND}
        override fun draw(canvas:Canvas){val b=bounds;val u=b.width()/24f
            canvas.save();canvas.translate(b.left.toFloat(),b.top.toFloat());canvas.scale(u,u)
            when(kind){
                ICON_ROUTE->{paint.style=Paint.Style.STROKE;paint.color=RECORD_LINE;paint.strokeWidth=2.4f
                    canvas.drawPath(Path().apply{moveTo(4f,18f);cubicTo(7f,12f,10f,20f,13f,14f);cubicTo(16f,8f,18f,8f,20f,6f)},paint)
                    paint.style=Paint.Style.FILL;paint.color=0xff2e7d46.toInt();canvas.drawCircle(4f,18f,2.4f,paint);paint.color=0xffd8342b.toInt();canvas.drawCircle(20f,6f,2.4f,paint)}
                ICON_OFFLINE->{paint.style=Paint.Style.STROKE;paint.color=NativeUi.ink;paint.strokeWidth=2.2f
                    canvas.drawPath(Path().apply{moveTo(12f,4f);lineTo(12f,15f);moveTo(7f,10f);lineTo(12f,15f);lineTo(17f,10f);moveTo(5f,20f);lineTo(19f,20f)},paint)}
                else->{paint.style=Paint.Style.STROKE;paint.color=NativeUi.ink;paint.strokeWidth=1.9f
                    canvas.drawPath(Path().apply{moveTo(6f,3f);lineTo(14f,3f);lineTo(18f,7f);lineTo(18f,21f);lineTo(6f,21f);close()},paint)
                    canvas.drawPath(Path().apply{moveTo(12f,10f);lineTo(12f,17f);moveTo(9f,14f);lineTo(12f,17f);lineTo(15f,14f)},paint)}
            }
            canvas.restore()}
        override fun getIntrinsicWidth()=dp(24);override fun getIntrinsicHeight()=dp(24)
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
    /** A new waypoint: its bar opens at once, and it goes where the map is tapped (a note at
     * the top says so; tap it to cancel). Another tap moves it. */
    private fun waypointHere(){
        hide();editWaypoint(null,null,null)
        showHint("Tap the map to place a waypoint"){hide()}
    }
    private fun showHint(words:String,cancel:()->Unit){
        placeHint?.let{(it.parent as? ViewGroup)?.removeView(it)}
        // One compact line (the words at their size), a little below the top buttons; Cancel in red.
        val view=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(12),dp(6),dp(12),dp(6));elevation=dp(6).toFloat()
            background=NativeUi.background(activity,NativeUi.glass,14)
            addView(TextView(activity).apply{text=words;textSize=13.5f;setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));setTextColor(NativeUi.ink);maxLines=1;ellipsize=TextUtils.TruncateAt.END},LinearLayout.LayoutParams(0,-2,1f))
            addView(TextView(activity).apply{text="Cancel";textSize=13.5f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.orange);maxLines=1;setPadding(dp(10),0,0,0)})
            isClickable=true;contentDescription="$words. Cancel";setOnClickListener{cancel()}}
        placeHint=view;Popups.add(activity,view)
        // Wider than the column between the top buttons (it sits below them), so it fits on one line.
        (view.layoutParams as? LinearLayout.LayoutParams)?.let{it.width=-2;it.topMargin=dp(16);it.leftMargin=-dp(40);it.rightMargin=-dp(30);view.layoutParams=it}
        view.translationX=dp(16).toFloat()
    }
    // ---- Waypoints along a track ----
    /** Saved waypoints within [max] metres of [line]: (distance along, name, kind) for its profile. */
    fun near(line:List<Coordinate>,max:Double=50.0):List<Triple<Double,String,Int>> =
        if(line.size<2)emptyList() else waypoints.all.filter{DocTracks.distanceTo(line,it.point)<=max}.map{Triple(DocTracks.along(line,it.point),it.name.ifBlank{Waypoint.KINDS[it.kind]},it.kind)}
    /** The waypoints changed (a track's profile redraws its pins). */
    var onWaypoints:()->Unit={}
    /** Where Save or Cancel goes after a waypoint added from a track (back to it). */
    private var afterTrack:(()->Unit)?=null
    /** A new waypoint at [p] for a route; Save and Cancel (and ×) go back with [back]. */
    fun addAt(p:Coordinate,back:()->Unit){snapLine=null;endPlace();afterTrack=back;editWaypoint(null,p,null)}
    /** A waypoint for a route is being placed or edited (the route stays open, its sheet put away). */
    val forRoute get()=snapLine!=null||afterTrack!=null
    /** Stops waiting for a tap on a track. */
    fun cancelPlace(){if(snapLine!=null){snapLine=null;endPlace()}}
    /** Waiting for a map tap to place a waypoint for a route (anywhere: on the line or off it). */
    private var snapLine:List<Coordinate>?=null;private var snapBack:()->Unit={}
    fun placeOn(line:List<Coordinate>,back:()->Unit){
        if(line.size<2)return
        snapLine=line;snapBack=back
        showHint("Tap the map to place a waypoint"){snapLine=null;endPlace();back()}
    }
    private fun badge(kind:Int):Drawable=WaypointIcon(kind,false)
    /** A kind's round badge, for the track profile. */
    fun badgeIcon(kind:Int):Drawable=badge(kind)
    private var placeHint:View?=null
    private fun endPlace(){placeHint?.let{(it.parent as? ViewGroup)?.removeView(it)};placeHint=null}
    /** While a new waypoint waits for its place: where a map tap puts it. */
    private var onPlace:((Coordinate)->Unit)?=null

    // ---- Pins over the map ----
    /** The map's pictures changed (MainActivity hands them to MapLayers). */
    var onSprites:(List<MapSprite>)->Unit={};set(v){field=v;rebuildPins()}
    private var pins=emptyList<Waypoint>()
    private var pinPositions=FloatArray(0)
    private val pinBitmaps=HashMap<Int,Bitmap>()
    private val dots=HashMap<Pair<Int,Int>,Bitmap>()
    private var dropped:Coordinate?=null
    var showWaypoints=true;set(v){field=v;rebuildPins()}

    // ---- Ruler ----
    private val ruler=ArrayList<Coordinate>()
    private var rulerHeights:Pair<Double,Double>?=null
    // ---- Recording ----
    private val tick=object:Runnable{override fun run(){Recorder.settle();warnSaver();drawRecording();if(mode==Mode.RECORD)fillRecording();updateRecordButton();if(Recorder.state!=Recorder.State.IDLE)main.postDelayed(this,1000)}}
    private var recordingLineAt=0L
    private val recordedLine=RecordedLine()
    /** The fixes on the map now, and whether the app is in front (behind another app or with the
     * screen off nothing is drawn; [resume] catches up). */
    private var recordingDrawn=-1;private var front=true
    fun resume(){if(front)return;front=true;Recorder.inFront=true;if(saverLeft){saverLeft=false;saverTold=0};recordingLineAt=0;recordingChanged()}
    fun pause(){if(choosing){endChoosing();fillRecording()};front=false;Recorder.inFront=false;main.removeCallbacks(tick)}
    private val recorderChanged:()->Unit={recordingChanged()}

    init{
        // The grip row as every bottom bar's: the handle, × at the end; dragged down, the
        // bar lowers to its top row (the × closes it).
        val top=FrameLayout(activity).apply{isClickable=true;contentDescription="Move the panel"}
        top.addView(View(activity).apply{background=NativeUi.background(activity,NativeUi.grip,3)},FrameLayout.LayoutParams(dp(32),dp(4),Gravity.CENTER))
        top.addView(close,FrameLayout.LayoutParams(dp(46),dp(SheetMotion.GRIP_DP),Gravity.END))
        panel.addView(top,LinearLayout.LayoutParams(-1,dp(SheetMotion.GRIP_DP)))
        top.setOnTouchListener{_,e->when(e.actionMasked){
            android.view.MotionEvent.ACTION_DOWN->{beginDrag(e.rawY);true}
            android.view.MotionEvent.ACTION_MOVE->{dragTo(e.rawY);true}
            android.view.MotionEvent.ACTION_UP,android.view.MotionEvent.ACTION_CANCEL->{endDrag(e.rawY,e.actionMasked==android.view.MotionEvent.ACTION_CANCEL);true}
            else->true}}
        panel.addView(content,LinearLayout.LayoutParams(-1,-2))
        close.setOnClickListener{val back=afterTrack?:detour;hide();back?.invoke()}
        backArrow.setOnClickListener{val back=detour;hide();back?.invoke()}
        root.addView(panel,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM))
        // Typing in a box: the bar grows up from the screen's foot so its content sits just above
        // the keyboard and its paper runs on behind the keyboard (no gap at its corners); the map
        // and everything else stay put.
        panel.setOnApplyWindowInsetsListener{v,insets->
            if(android.os.Build.VERSION.SDK_INT>=30){val ime=insets.getInsets(android.view.WindowInsets.Type.ime()).bottom;val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars()).bottom
                val lift=max(0,ime-bars);if(lift!=typing){typing=lift;content.setPadding(dp(16),0,dp(16),dp(12)+lift)
                    if(lift>0&&lowered&&!closing){lowered=false;shift=0f;applyShift()}}}
            insets}
        panel.addOnLayoutChangeListener{_,_,top2,_,bottom,_,oldTop,_,oldBottom->if(panel.visibility==View.VISIBLE&&bottom-top2!=oldBottom-oldTop){if(lowered&&!closing&&slider?.isRunning!=true){shift=(panel.height-peek()).toFloat();panel.translationY=shift-imeLift};reportCover()}}
        terrain.onPins={points,positions->place(points,positions)}
        terrain.onLongPress={x,y->terrain.pick(x,y){hit->if(hit!=null)longPress(Coordinate(hit[0],hit[1]))}}
        planner.interceptTap={x,y->tapped(x,y)}
        waypoints.onChange={rebuildPins();onWaypoints()}
        planner.onGuide={guideReady()};planner.onFollow={follow()}
        Recorder.inFront=true
        Recorder.listen(recorderChanged)
        Recorder.restore(activity)
        if(Recorder.state!=Recorder.State.IDLE)RecordingService.start(activity)
        recordingChanged()
        rebuildPins()
    }
    private fun reportCover(){val h=if(panel.visibility==View.VISIBLE&&!closing)(panel.height-shift).toInt().coerceAtLeast(0) else 0;onCover(h);onInset(h)}
    // ---- Moving the bar (SheetMotion, as every bottom bar): open; dragged down, it closes ----
    /** How far the bar is slid down while dragged (0 open). */
    private var shift=0f
    /** How far the keyboard lifts the bar. */
    private var imeLift=0f
    /** The keyboard's height over the bar while a box in it is typed in. */
    private var typing=0
    private var closing=false
    private var dragStartY=0f;private var dragStart=0f;private var dragMoved=false
    /** The bar's height without its graph, and the stop a drag began at (0 lowered, 1 open, 2 with the graph). */
    private var dragBase=0;private val level get()=if(lowered)0 else if(graphOpen)2 else 1
    private val tracker=SheetMotion.Tracker()
    private fun applyShift(){panel.translationY=shift-imeLift;reportCover()}
    private fun beginDrag(rawY:Float){if(closing)return;slider?.cancel();panel.animate().cancel();dragStartY=rawY;dragStart=graph-shift;dragBase=panel.height-graph.roundToInt();dragMoved=false;tracker.clear();tracker.add(rawY)}
    private fun dragTo(rawY:Float){if(closing)return;tracker.add(rawY);val dy=rawY-dragStartY;if(abs(dy)>dp(4))dragMoved=true;
        // Down lowers the bar; a recording's goes on up, into its elevation graph.
        val at=(dragStart-dy).coerceIn(-(dragBase-peek()).toFloat().coerceAtLeast(0f),graphFull().toFloat())
        shift=max(0f,-at);showGraph(max(0f,at));applyShift()}
    private fun endDrag(rawY:Float,cancel:Boolean){
        if(closing)return
        tracker.add(rawY)
        // A tap on the grip row raises or lowers it; a cancelled drag goes back.
        val stops=if(graphFull()>0)intArrayOf(peek(),dragBase,dragBase+graphFull()) else intArrayOf(peek(),dragBase)
        val target=if(cancel)level else if(!dragMoved)(if(level==1)0 else 1)
            else SheetMotion.release(stops,dragBase-shift+graph,tracker.speed(),dragStartY-rawY,level,dp(1).toFloat(),false)
        lowered=target==0&&peek()<dragBase;graphOpen=target==2
        SheetMotion.stripHeader(stripViews(),lowered)
        slideTo(if(lowered)(dragBase-peek()).toFloat() else 0f)
    }
    // ---- The walk's elevation so far: the recording bar pulled up ----
    private val graphView by lazy{ElevationProfileView(activity).apply{tint=RECORD_LINE;message="Your elevation graph starts as you move"
        onInspect={p,_->if(rangeEnds()==null)terrain.inspect(p.point)};onLeave={terrain.inspect(null);terrain.rangeMarkers(emptyList())}
        onRange={_->val ends=rangeEnds();if(ends!=null){terrain.inspect(null);terrain.rangeMarkers(listOf(ends.first,ends.second))}else terrain.rangeMarkers(emptyList())}}}
    /** Holds it at its full height, showing as much as the bar is pulled up. */
    private val graphBox by lazy{FrameLayout(activity).apply{visibility=View.GONE;addView(graphView,FrameLayout.LayoutParams(-1,dp(GRAPH_DP-10)))}}
    private var graph=0f;private var graphOpen=false
    private var graphCount=0;private var graphOf=0L;private var graphWay="";private var graphAt=0L
    private fun graphFull()=if(mode==Mode.RECORD&&!choosing)dp(GRAPH_DP) else 0
    private fun showGraph(px:Float){
        if(px==graph)return
        if(graph==0f)feedGraph(true)
        graph=px;if(px==0f)graphView.clearInspection()
        graphBox.visibility=if(px>0f)View.VISIBLE else View.GONE
        graphBox.layoutParams?.let{it.height=px.roundToInt();graphBox.layoutParams=it}
    }
    /** The graph with what has been recorded since, every few seconds while it shows; following a
     * route, the whole of that route with what is walked of it and where the walk is now. */
    private fun feedGraph(now:Boolean=false){
        val route=Recorder.guide?.takeIf{it.measured};val way=route?.let{"${it.id}|${it.back}|${it.length}"}.orEmpty();val turned=way!=graphWay;graphWay=way
        if(route!=null){
            if(turned){graphView.tint=ElevationProfileView.END;graphView.data(route.walked())}
            graphView.walk(route.done,false,route.on);return}
        if(turned){graphView.tint=RECORD_LINE;graphView.walk(null);graphCount=0}
        val fixes=Recorder.fixes;val at=android.os.SystemClock.uptimeMillis();val same=!turned&&graphOf==Recorder.started
        if(same&&fixes.size==graphCount||!now&&graphCount>2&&at-graphAt<3000)return
        graphView.data(TrackLog.profile(fixes),same&&graphCount>=2&&fixes.size>graphCount)
        graphOf=Recorder.started;graphCount=fixes.size;graphAt=at
    }
    private fun toggleGraph(){if(closing||mode!=Mode.RECORD||choosing)return;graphOpen=!graphOpen;lowered=false;SheetMotion.stripHeader(stripViews(),false);slideTo(0f)}
    /** Lowered to its peek: only the grip and the top row show. */
    private var lowered=false
    /** Height shown at the peek: the grab handle only (× and the top row fade away). */
    private fun peek():Int=dp(SheetMotion.STRIP_DP).coerceAtMost(panel.height)
    /** × and the bar's top row (raised into the grip row): faded at the peek. */
    private fun stripViews()=listOfNotNull(close,(0 until content.childCount).map{content.getChildAt(it)}.firstOrNull{it.visibility!=View.GONE})
    private var slider:android.animation.ValueAnimator?=null
    private fun slideTo(to:Float){
        slider?.cancel()
        val from=shift;val graphFrom=graph;val graphTo=if(graphOpen)graphFull().toFloat() else 0f
        slider=android.animation.ValueAnimator.ofFloat(0f,1f).apply{duration=SheetMotion.SLIDE_MS;interpolator=SheetMotion.interpolator()
            addUpdateListener{if(!closing){val t=it.animatedValue as Float;shift=from+(to-from)*t;showGraph(graphFrom+(graphTo-graphFrom)*t);applyShift()}}}
        slider?.start()
    }
    private fun open(next:Mode){
        endChoosing()
        val wasOpen=panel.visibility==View.VISIBLE
        if(next!=Mode.MEASURE&&mode==Mode.MEASURE)endMeasure()
        // From closed (or closing), the bar slides up from below the screen.
        val rising=!wasOpen||closing
        if(closing){closing=false;panel.animate().cancel()};slider?.cancel()
        graphOpen=false;showGraph(0f);mode=next;panel.visibility=View.VISIBLE;onPlace=null;lowered=false;SheetMotion.stripHeader(listOf(close),false)
        if(rising){shift=0f;panel.translationY=dp(400).toFloat();panel.post{if(!closing){shift=panel.height.toFloat();applyShift();slideTo(0f)}}}else if(shift!=0f)slideTo(0f)
        if(next!=Mode.WAYPOINT)detour=null
        backArrow.visibility=if(detour!=null)View.VISIBLE else View.GONE
        if(!wasOpen)onShown()
        panel.post{reportCover()}
    }
    /** Closes the bar (a recording carries on; the ruler is cleared). */
    fun hide(){
        endChoosing()
        endPlace();onPlace=null;snapLine=null
        if(mode==Mode.NONE&&(panel.visibility!=View.VISIBLE||closing))return
        if(mode==Mode.MEASURE)endMeasure()
        if(mode==Mode.EDIT)hideKeyboard()
        detour=null;backArrow.visibility=View.GONE;if(graph>0f)graphView.clearInspection()
        mode=Mode.NONE;returnToRecording=false;afterTrack=null;onHidden();dropped=null;rebuildPins()
        // Slides down off the screen, then empties (a bar opening meanwhile keeps it).
        // The map follows it down (as the other bars'), not jumping back at once.
        closing=true
        panel.animate().translationY(panel.height.toFloat()+dp(12)).setDuration(SheetMotion.CLOSE_MS).setInterpolator(SheetMotion.interpolator())
            .setUpdateListener{if(closing){val h=(panel.height-panel.translationY).toInt().coerceAtLeast(0);onCover(h);onInset(h)}}
            .withEndAction{if(closing){closing=false;shift=0f;lowered=false;graphOpen=false;showGraph(0f);panel.visibility=View.GONE;content.removeAllViews();panel.translationY=0f;reportCover()}}.start()
    }
    fun back():Boolean{
        if(panel.visibility!=View.VISIBLE||closing)return false
        if(choosing){endChoosing();fillRecording();return true}
        if(mode==Mode.EDIT&&returnToRecording){showRecording();return true}
        if(mode==Mode.EDIT&&afterTrack!=null){val back=afterTrack!!;hideKeyboard();hide();back();return true}
        detour?.let{back->hide();back();return true}
        hide();return true}
    private fun hideKeyboard(){(activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).hideSoftInputFromWindow(root.windowToken,0)}

    // ---- Small view helpers ----
    private fun title(text:String,size:Float=17f)=TextView(activity).apply{this.text=text;textSize=size;setTextColor(NativeUi.ink);setTypeface(null,Typeface.BOLD);maxLines=1;ellipsize=TextUtils.TruncateAt.END}
    private fun muted(text:String,size:Float=12f)=TextView(activity).apply{this.text=text;textSize=size;setTextColor(NativeUi.muted);maxLines=2;ellipsize=TextUtils.TruncateAt.END}
    private fun headRow(left:View,right:View?):LinearLayout=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL
        addView(left,LinearLayout.LayoutParams(0,-2,1f));if(right!=null)addView(right,LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(8)})}
    private fun buttons(vararg items:View):LinearLayout=LinearLayout(activity).apply{isBaselineAligned=false
        for((i,b) in items.withIndex())addView(b.apply{(this as? TextView)?.apply{maxLines=1;textSize=12.5f;if(items.size>3)setPadding(dp(3),0,dp(3),0)}},LinearLayout.LayoutParams(0,dp(38),1f).apply{if(i>0)marginStart=dp(8)})}
    private fun button(text:String,primary:Boolean=false,action:()->Unit)=NativeUi.button(activity,text,primary,action).apply{minimumHeight=0;minHeight=0}
    private fun stat(label:String,value:String)=NativeUi.column(activity).apply{gravity=Gravity.CENTER_HORIZONTAL
        addView(TextView(activity).apply{text=label;textSize=10.5f;setTextColor(NativeUi.muted);gravity=Gravity.CENTER})
        addView(TextView(activity).apply{text=value;textSize=15f;setTextColor(NativeUi.ink);setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));gravity=Gravity.CENTER;maxLines=1})}
    private fun statRow(vararg values:Pair<String,String>)=LinearLayout(activity).apply{for(v in values)addView(stat(v.first,v.second),LinearLayout.LayoutParams(0,-2,1f))}

    // ---- Where am I (for "1.8 km away") ----
    private fun here():Coordinate?{
        Recorder.fixes.lastOrNull()?.takeIf{Recorder.state!=Recorder.State.IDLE}?.let{return it.point}
        if(activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)!=PackageManager.PERMISSION_GRANTED)return null
        val m=activity.getSystemService(android.location.LocationManager::class.java)?:return null
        return runCatching{m.getProviders(true).mapNotNull{m.getLastKnownLocation(it)}.filter{System.currentTimeMillis()-it.time<10*60_000}.minByOrNull{it.accuracy}}.getOrNull()
            ?.let{Coordinate(it.longitude,it.latitude)}?.takeIf{it.inNewZealand()}
    }
    private fun heightAt(p:Coordinate,done:(Double?)->Unit){
        loader.trackProfile(listOf(p,Coordinate(p.longitude+.00002,p.latitude))){values,fine->if(fine||values.firstOrNull()?.height!=null)done(values.firstOrNull()?.height)}
    }

    // ---- Point card (press and hold the map, held for TerrainView.LONG_PRESS_MS) ----
    private fun longPress(p:Coordinate){
        Tips.done(activity,Tips.PRESS)
        if(mode==Mode.MEASURE){addRulerPoint(p);return}
        showPoint(p)
    }
    fun showPoint(p:Coordinate){
        open(Mode.POINT);dropped=p;rebuildPins()
        content.removeAllViews()
        val g=NzGrid.nztm(p);val topo=NzGrid.topo50(g)
        val right=muted("",12f)
        content.addView(headRow(title(topo?:"Outside Topo50"),right))
        content.addView(muted("NZTM ${NzGrid.nztmText(g)}\n${NzGrid.latLonText(p)}",11.5f).apply{setPadding(0,dp(2),0,dp(10));setTextIsSelectable(true)})
        var height:Double?=null
        val away=here()?.let{FieldGeo.distance(FieldGeo.meters(it,p))+" away"}
        fun detail(){right.text=listOfNotNull(height?.let(FieldGeo::height),away).joinToString(" · ")}
        detail();heightAt(p){h->if(mode==Mode.POINT&&dropped==p){height=h;detail()}}
        content.addView(buttons(
            button("Add waypoint",true){editWaypoint(null,p,height)},
            button("Measure"){startMeasure(p)},
            button("Copy"){copy(p,height)}))
    }
    private fun copy(p:Coordinate,height:Double?){
        val g=NzGrid.nztm(p)
        val text=listOfNotNull(NzGrid.topo50(g),"NZTM ${floor(g.easting).toLong()} ${floor(g.northing).toLong()}",NzGrid.latLonText(p),height?.let(FieldGeo::height)).joinToString(" · ")
        (activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager).setPrimaryClip(android.content.ClipData.newPlainText("Grid reference",text))
        Popups.toast(activity,"Copied $text")
    }

    /** A place's coordinates as labelled rows between rules: Topo50 (inside the series), NZTM, lat/long. */
    private fun coordRows(p:Coordinate):View{
        val g=NzGrid.nztm(p)
        val box=NativeUi.column(activity)
        fun rule()=box.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        rule()
        val grid=android.widget.GridLayout(activity).apply{columnCount=2;setPadding(0,dp(6),0,dp(6))}
        for((k,v) in listOf("Topo50" to NzGrid.topo50(g),"NZTM" to NzGrid.nztmText(g),"Lat, long" to NzGrid.latLonText(p)))if(v!=null){
            grid.addView(muted(k,13f),android.widget.GridLayout.LayoutParams().apply{rightMargin=dp(14);topMargin=dp(2);bottomMargin=dp(2)})
            grid.addView(TextView(activity).apply{text=v;textSize=13f;setTextColor(NativeUi.ink);typeface=android.graphics.Typeface.DEFAULT_BOLD;setTextIsSelectable(true)},android.widget.GridLayout.LayoutParams().apply{topMargin=dp(2);bottomMargin=dp(2)})
        }
        box.addView(grid,LinearLayout.LayoutParams(-1,-2));rule()
        return box
    }

    // ---- Waypoints ----
    private fun showWaypoint(w:Waypoint){
        open(Mode.WAYPOINT);dropped=null;rebuildPins()
        content.removeAllViews()
        val head=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        head.addView(ImageView(activity).apply{setImageDrawable(WaypointIcon(w.kind,false))},LinearLayout.LayoutParams(dp(22),dp(22)).apply{marginEnd=dp(8)})
        head.addView(title(w.name.ifBlank{Waypoint.KINDS[w.kind]}),LinearLayout.LayoutParams(0,-2,1f))
        // Raised into the grip's strip (clear of the close button) so the bar is shorter.
        content.addView(head,LinearLayout.LayoutParams(-1,-2).apply{topMargin=-dp(8);marginEnd=dp(30)})
        placeBack(head)
        val away=here()?.let{FieldGeo.distance(FieldGeo.meters(it,w.point))+" away"}
        listOfNotNull(w.height?.let(FieldGeo::height),away).joinToString(" · ").takeIf{it.isNotEmpty()}?.let{content.addView(muted(it,12f).apply{setPadding(0,dp(3),0,0)})}
        content.addView(coordRows(w.point),LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8)})
        if(w.note.isNotBlank())content.addView(NativeUi.text(activity,w.note,13.5f).apply{setPadding(0,dp(8),0,0)})
        content.addView(View(activity),LinearLayout.LayoutParams(1,dp(10)))
        content.addView(buttons(
            button("Edit"){editWaypoint(w,w.point,w.height)},
            button("Measure"){startMeasure(w.point)},
            button("Delete"){Popups.confirm(activity,"Delete ${w.name.ifBlank{Waypoint.KINDS[w.kind]}}?","Delete",danger=true){waypoints.delete(w.id);hide()}}.apply{setTextColor(NativeUi.link)}))
    }
    private fun editWaypoint(existing:Waypoint?,place:Coordinate?,knownHeight:Double?){
        open(Mode.EDIT);dropped=place;rebuildPins();var at=place
        content.removeAllViews()
        var kind=existing?.kind?:0;var height=knownHeight
        content.addView(title(if(existing==null)"New waypoint" else "Edit waypoint",16f).apply{setPadding(0,0,0,dp(8))})
        fun field(hint:String,value:String,lines:Int)=EditText(activity).apply{this.hint=hint;setText(value);textSize=14.5f;setTextColor(NativeUi.ink);setHintTextColor(NativeUi.hint)
            background=NativeUi.background(activity,NativeUi.surface,8,true);setPadding(dp(12),dp(9),dp(12),dp(9))
            if(lines==1)setSingleLine()else{maxLines=lines;inputType=android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE or android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES}
            filters=arrayOf(android.text.InputFilter.LengthFilter(if(lines==1)80 else 500))}
        val name=field("Name",existing?.name.orEmpty(),1).apply{contentDescription="Waypoint name";inputType=android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_FLAG_CAP_WORDS}
        content.addView(name,LinearLayout.LayoutParams(-1,-2))
        val kinds=LinearLayout(activity)
        val boxes=ArrayList<View>()
        fun styleKinds(){for((i,b) in boxes.withIndex()){b.background=NativeUi.pressable(activity,GradientDrawable().apply{setColor(NativeUi.surface);cornerRadius=dpf(8f);setStroke(dp(if(i==kind)2 else 1),if(i==kind)NativeUi.ink else NativeUi.line)});b.isSelected=i==kind}}
        for((i,k) in Waypoint.KINDS.withIndex()){
            val box=NativeUi.column(activity).apply{gravity=Gravity.CENTER;setPadding(0,dp(6),0,dp(5));isClickable=true;contentDescription=k
                addView(ImageView(activity).apply{setImageDrawable(WaypointIcon(i,false))},LinearLayout.LayoutParams(dp(20),dp(20)))
                addView(TextView(activity).apply{text=k;textSize=11f;setTextColor(NativeUi.ink);gravity=Gravity.CENTER;maxLines=1},LinearLayout.LayoutParams(-2,-2).apply{topMargin=dp(3)})
                setOnClickListener{kind=i;styleKinds()}}
            boxes.add(box);kinds.addView(box,LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(6)})
        }
        styleKinds()
        content.addView(kinds,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8)})
        val where=muted("",12f).apply{setPadding(0,dp(6),0,dp(6))}
        fun describe(){val p=at;where.text=if(p==null)"Tap the map to place it" else listOfNotNull(NzGrid.topo50(p),height?.let(FieldGeo::height)).joinToString(" · ")}
        fun measure(){val p=at?:return;if(height==null)heightAt(p){h->if(mode==Mode.EDIT&&dropped==p){height=h;describe()}}}
        describe();measure()
        content.addView(where)
        val note=field("Note (optional)",existing?.note.orEmpty(),3).apply{contentDescription="Waypoint note"}
        content.addView(note,LinearLayout.LayoutParams(-1,-2))
        content.addView(View(activity),LinearLayout.LayoutParams(1,dp(10)))
        content.addView(buttons(
            button("Cancel"){hideKeyboard();val back=afterTrack;if(back!=null){hide();back()}else if(returnToRecording)showRecording()else if(existing!=null)showWaypoint(existing)else hide()},
            button("Save",true){
                val p=at?:run{Popups.toast(activity,"Tap the map to place the waypoint first");return@button}
                hideKeyboard();endPlace()
                val w=Waypoint(existing?.id?:java.util.UUID.randomUUID().toString(),name.text.toString().trim(),kind,note.text.toString().trim(),p,height,existing?.created?:System.currentTimeMillis())
                waypoints.save(w)
                Popups.toast(activity,"Waypoint saved")
                val back=afterTrack;if(back!=null){hide();back()}else if(returnToRecording)showRecording()else showWaypoint(w)
            }))
        if(place==null)onPlace={p->at=p;height=null;dropped=p;rebuildPins();endPlace();describe();measure()}
    }
    /** The Routes tab of the kea menu: saved waypoints under the routes, with Export GPX. */
    fun fillWaypoints(box:LinearLayout,close:()->Unit){
        box.removeAllViews()
        val list=waypoints.all.sortedByDescending{it.created}
        if(list.isEmpty())return
        val head=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(14),0,dp(4))}
        head.addView(title("Waypoints",14f),LinearLayout.LayoutParams(0,-2,1f))
        head.addView(TextView(activity).apply{text="Export GPX";textSize=13f;setTextColor(NativeUi.link);isClickable=true;setPadding(dp(8),dp(4),0,dp(4));background=NativeUi.pressable(activity,null)
            setOnClickListener{close();exportWaypoints()}})
        box.addView(head)
        for(w in list){
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(8),0,dp(8));isClickable=true;background=NativeUi.pressable(activity,null)
                contentDescription="${w.name.ifBlank{Waypoint.KINDS[w.kind]}}, ${Waypoint.KINDS[w.kind]}"
                setOnClickListener{close();terrain.goTo(w.point,13.5);showWaypoint(w)}}
            row.addView(ImageView(activity).apply{setImageDrawable(WaypointIcon(w.kind,true))},LinearLayout.LayoutParams(dp(26),dp(34)).apply{marginEnd=dp(10)})
            val words=NativeUi.column(activity)
            words.addView(TextView(activity).apply{text=w.name.ifBlank{Waypoint.KINDS[w.kind]};textSize=13.5f;setTextColor(NativeUi.ink);setTypeface(null,Typeface.BOLD);maxLines=1;ellipsize=TextUtils.TruncateAt.END})
            words.addView(TextView(activity).apply{text=listOfNotNull(Waypoint.KINDS[w.kind],NzGrid.topo50(w.point)).joinToString(" · ");textSize=11.5f;setTextColor(NativeUi.detail);maxLines=1})
            row.addView(words,LinearLayout.LayoutParams(0,-2,1f))
            box.addView(row);box.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        }
    }
    private fun exportWaypoints(){
        if(waypoints.all.isEmpty())return
        activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply{type="application/gpx+xml";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_TITLE,"waypoints.gpx")},EXPORT_WAYPOINTS)
    }
    fun result(request:Int,result:Int,data:Intent?){
        if(request!=EXPORT_WAYPOINTS||result!=Activity.RESULT_OK)return
        val uri=data?.data?:return;val bytes=WaypointStore.gpx(waypoints.all)
        Thread{val ok=runCatching{activity.contentResolver.openOutputStream(uri,"wt")?.use{it.write(bytes)}!=null}.getOrDefault(false)
            main.post{Popups.toast(activity,if(ok)"Waypoints saved" else "GPX could not be saved")}}.start()
    }

    // ---- Ruler ----
    private fun startMeasure(from:Coordinate?){
        ruler.clear();rulerHeights=null;from?.let{ruler.add(it)}
        open(Mode.MEASURE);dropped=null
        fillMeasure();drawRuler()
    }
    private fun endMeasure(){ruler.clear();rulerHeights=null;drawRuler()}
    private fun addRulerPoint(p:Coordinate){ruler.add(p);rulerHeights=null;fillMeasure();drawRuler();measureHeights()}
    /** Map taps: the ruler takes them while measuring; a tap elsewhere closes a point card. */
    private fun tapped(x:Double,y:Double):Boolean{
        snapLine?.let{line->terrain.pick(x,y){hit->if(hit!=null&&snapLine===line)addAt(Coordinate(hit[0],hit[1]),snapBack)};return true}
        if(mode==Mode.MEASURE){terrain.pick(x,y){hit->if(hit!=null&&mode==Mode.MEASURE)addRulerPoint(Coordinate(hit[0],hit[1]))};return true}
        if(mode==Mode.EDIT&&onPlace!=null){terrain.pick(x,y){hit->if(hit!=null&&mode==Mode.EDIT)onPlace?.invoke(Coordinate(hit[0],hit[1]))};return true}
        if(mode==Mode.POINT){hide();return true}
        // A waypoint pin (drawn by the renderer): its picture stands on its point.
        val hit=waypointAt(x.toFloat(),y.toFloat());if(hit!=null){showWaypoint(hit);return true}
        return false
    }
    private fun measureHeights(){
        if(ruler.size<2)return
        val points=ruler.toList()
        loader.trackProfile(points){values,fine->
            if(mode!=Mode.MEASURE||ruler!=points||!fine)return@trackProfile
            val t=NativeGeo.totals(values.map{it.height})
            if(t.complete){rulerHeights=t.ascent to t.descent;fillMeasure()}
        }
    }
    private fun declination(p:Coordinate)=magnetic?.declination(p.latitude,p.longitude,MagneticModel.year(System.currentTimeMillis()))
    private fun bearings(a:Coordinate,b:Coordinate):String{
        val t=FieldGeo.bearing(a,b);val d=declination(a)
        return "${FieldGeo.degrees(t)} T"+(d?.let{" · ${FieldGeo.degrees(t-it)} M"}?:"")
    }
    private fun fillMeasure(){
        content.removeAllViews()
        val total=FieldGeo.length(ruler)
        val head=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        head.addView(title(if(ruler.size<2)"Measure" else FieldGeo.distance(total)),LinearLayout.LayoutParams(-2,-2))
        if(ruler.size>=2){val a=ruler[ruler.size-2];val b=ruler.last()
            head.addView(NativeUi.text(activity,bearings(a,b),13.5f).apply{maxLines=1},LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(10)})}
        content.addView(head)
        val detail=when{
            ruler.isEmpty()->"Tap the map where to measure from."
            ruler.size==1->"Tap the map to measure to."
            else->listOfNotNull(if(ruler.size>2)"${ruler.size-1} legs · bearing of the last" else null,
                rulerHeights?.let{"${FieldGeo.height(it.first)} up · ${FieldGeo.height(it.second)} down"}).joinToString(" · ").ifEmpty{"Tap to add more points."}
        }
        content.addView(muted(detail,12f).apply{setPadding(0,dp(2),0,dp(10))})
        content.addView(buttons(
            button("Undo"){if(ruler.isNotEmpty()){ruler.removeAt(ruler.lastIndex);rulerHeights=null;fillMeasure();drawRuler();measureHeights()}}.apply{isEnabled=ruler.isNotEmpty();alpha=if(ruler.isNotEmpty())1f else .45f},
            button("Clear"){ruler.clear();rulerHeights=null;fillMeasure();drawRuler()}.apply{isEnabled=ruler.isNotEmpty();alpha=if(ruler.isNotEmpty())1f else .45f},
            button("Save as route",true){if(ruler.size>=2){val pts=ruler.toList();hide();planner.controller.import(GpxCodec.Imported("Measured line",pts))}}.apply{isEnabled=ruler.size>=2;alpha=if(ruler.size>=2)1f else .45f}))
    }
    private fun drawRuler(){overlays();rebuildPins()}

    // ---- Recording ----
    private fun recordTapped(){
        when(Recorder.state){
            Recorder.State.IDLE->startRecording()
            else->showRecording()
        }
    }
    /** The route chosen for the recording to follow is open. */
    private fun follow(){
        if(Recorder.state==Recorder.State.IDLE)return
        val route=planner.guide()?:return
        if(Recorder.guide?.id!=route.id){Recorder.follow(activity,route);Popups.toast(activity,"Now following ${route.name}")}
        showRecording()
    }
    private var pendingStart=false
    private fun startRecording(){
        val needed=ArrayList<String>()
        if(activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)!=PackageManager.PERMISSION_GRANTED){needed.add(Manifest.permission.ACCESS_FINE_LOCATION);needed.add(Manifest.permission.ACCESS_COARSE_LOCATION)}
        if(android.os.Build.VERSION.SDK_INT>=33&&activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)needed.add(Manifest.permission.POST_NOTIFICATIONS)
        if(needed.isNotEmpty()&&!pendingStart){pendingStart=true;activity.requestPermissions(needed.toTypedArray(),PERMISSIONS);return}
        pendingStart=false
        if(activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)!=PackageManager.PERMISSION_GRANTED){Popups.toast(activity,"Recording needs precise location.",true);return}
        // Battery Saver first: on many phones it stops GPS as soon as the screen is off.
        if(RecordingService.saving(activity)){saverDialog("Record anyway",{askUnrestricted()}){begin()};return}
        askUnrestricted()
    }
    /** Battery Saver: the recording ([Recorder.started]) it was last warned about, and whether its
     * settings were opened from here (still on when back, it is said once more). */
    private var saverTold=0L;private var saverLeft=false
    private fun saverDialog(carryOn:String,then:()->Unit,left:()->Unit){
        Popups.dialog(activity,"Battery Saver is on","It can turn off GPS while the screen is off, which leaves gaps in your track. Turn it off while you record.",
            buttons=listOf(Popups.Button(carryOn,action=then),Popups.Button("Open settings",Popups.Kind.PRIMARY){
                left();saverLeft=true;runCatching{activity.startActivity(RecordingService.saverSettings)}}))
    }
    /** Turned on part way through (some phones do it by themselves on a low battery). */
    private fun warnSaver(){
        if(!front||Recorder.state!=Recorder.State.RECORDING)return
        if(!RecordingService.saving(activity)){saverTold=0;return}
        if(saverTold==Recorder.started)return
        saverTold=Recorder.started;saverDialog("Not now",{}){}
    }
    private fun askUnrestricted(){
        val power=activity.getSystemService(android.os.PowerManager::class.java)
        val prefs=activity.getSharedPreferences("recording",0)
        if(power!=null&&!power.isIgnoringBatteryOptimizations(activity.packageName)&&!prefs.getBoolean("batteryAsked",false)){
            prefs.edit().putBoolean("batteryAsked",true).apply()
            Popups.dialog(activity,"Keep recording with the screen off","Razorback keeps recording while the phone is locked, with a notification showing. Some phones still stop apps in the background to save battery. To be safe, let Razorback run without battery restrictions.",
                buttons=listOf(Popups.Button("Not now"){begin()},Popups.Button("Open settings",Popups.Kind.PRIMARY){
                    runCatching{activity.startActivity(Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))};begin()}))
            return
        }
        begin()
    }
    /** The route that is open is followed: the lock screen says what is left of it. */
    private fun begin(){val route=planner.guide();Recorder.start(activity,route);if(RecordingService.saving(activity))saverTold=Recorder.started;showRecording()
        Popups.toast(activity,if(route!=null)"Recording started, following ${route.name}" else "Recording started")}
    /** Its heights or huts came after the start. */
    private fun guideReady(){
        val had=Recorder.guide?:return;val next=planner.guide()?:return
        // The same line, as first read (a closer look at part of it changes nothing here).
        if(had.id!=next.id||had.huts.isNotEmpty()||had.line.any{it.height!=null}&&next.huts.isEmpty()||next.line.none{it.height!=null})return
        val a=had.line;val b=next.line
        if(a.first().point==b.first().point&&FieldGeo.meters(a.last().point,b.last().point)<1&&kotlin.math.abs(had.length-next.length)<had.length*.02+5)Recorder.follow(activity,next)
    }
    fun permission(request:Int){if(request==PERMISSIONS&&pendingStart)startRecording()}
    fun permissionDenied(request:Int){if(request==PERMISSIONS){pendingStart=false;Popups.toast(activity,"Recording needs location permission.",true)}}
    // The bar is rebuilt (content.tag cleared): after the waypoint editor its views are not the recording's.
    private fun showRecording(){returnToRecording=false;open(Mode.RECORD);dropped=null;rebuildPins();content.tag=null;recordViews=null;fillRecording()}
    private var recordViews:Array<TextView>?=null
    private fun fillRecording(){
        if(Recorder.state==Recorder.State.IDLE){hide();return}
        if(choosing)return
        val paused=Recorder.state==Recorder.State.PAUSED
        val headline="${if(paused)"Paused" else "Recording"} · ${FieldGeo.duration(Recorder.elapsed())}"
        val gps=Recorder.accuracy?.let{"GPS ±${it.roundToInt()} m"}?:"Finding GPS…"
        val values=arrayOf(FieldGeo.distance(Recorder.distance),FieldGeo.height(Recorder.ascent),if(paused)"—" else FieldGeo.speed(Recorder.speed),Recorder.altitude?.let(FieldGeo::height)?:"—")
        val way=Recorder.guide?.let{g->val a=g.ahead();if(a.name==g.name)"Following ${g.name} · ${a.note}" else "Following ${g.name} · ${a.name}, ${a.note}"}.orEmpty()
        // Built again when it is paused or follows another route.
        val look=paused to Recorder.guide?.id
        val views=recordViews
        if(views!=null&&mode==Mode.RECORD&&content.childCount>0&&content.tag==look){
            views[0].text=headline;views[1].text=gps;if(way.isNotEmpty())views[6].text=way;for(i in 0..3)views[i+2].text=values[i];if(graph>0f)feedGraph();return}
        content.removeAllViews();content.tag=look
        val dot=View(activity).apply{background=GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(if(paused)NativeUi.muted else NativeUi.orange)}}
        val head=TextView(activity).apply{text=headline;textSize=13.5f;setTextColor(if(paused)NativeUi.muted else NativeUi.orange);setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))}
        val acc=muted(gps,11.5f)
        content.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL
            addView(dot,LinearLayout.LayoutParams(dp(9),dp(9)).apply{marginEnd=dp(7)});addView(head,LinearLayout.LayoutParams(0,-2,1f));addView(acc)})
        val along=NativeUi.text(activity,way,13f).apply{maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        if(way.isNotEmpty())content.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(34);isClickable=true;background=NativeUi.pressable(activity,null)
            contentDescription="Change the route followed";setOnClickListener{chooseRoute()}
            addView(along,LinearLayout.LayoutParams(0,-2,1f))
            addView(NativeUi.text(activity,"Change",13f).apply{setTextColor(NativeUi.link);setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))},LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(10)})})
        val labels=listOf("Distance","Ascent","Speed","Elevation")
        val row=statRow(*labels.zip(values.toList()).toTypedArray())
        content.addView(row,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8);bottomMargin=dp(10)})
        val valueViews=(0 until 4).map{((row.getChildAt(it) as LinearLayout).getChildAt(1) as TextView)}
        recordViews=arrayOf(head,acc,*valueViews.toTypedArray(),along)
        row.getChildAt(3).apply{isClickable=true;background=NativeUi.pressable(activity,null);setOnClickListener{toggleGraph()}}
        if(way.isEmpty())content.addView(button("Follow a route"){chooseRoute()}.apply{textSize=13.5f},LinearLayout.LayoutParams(-1,dp(40)).apply{bottomMargin=dp(8)})
        content.addView(graphBox,LinearLayout.LayoutParams(-1,graph.roundToInt()))
        content.addView(buttons(
            button("Discard"){discardRecording()}.apply{setTextColor(NativeUi.orange);contentDescription="Discard recording"},
            button(if(paused)"Resume" else "Pause"){if(paused)Recorder.resume(activity)else Recorder.pause(activity)},
            button("Waypoint"){val at=Recorder.fixes.lastOrNull()
                if(at==null)Popups.toast(activity,"Waiting for a GPS fix.")else{returnToRecording=true;editWaypoint(null,at.point,at.altitude);returnToRecording=true}},
            button("Stop & save",true){stopRecording()}))
    }
    /** The recording's bar is the list of routes to follow; the recording waits meanwhile
     * ([resumeAfter]: it was going, and goes on once the list is left). */
    private var choosing=false;private var resumeAfter=false
    /** The list is left, however: a route chosen, back, another bar, or the app no longer in front. */
    private fun endChoosing(){
        if(!choosing)return
        choosing=false;content.tag=null
        if(resumeAfter){resumeAfter=false;Recorder.resume(activity)}
    }
    /** Which saved route to follow: a list as "Paint along a route"'s, in the recording's place. */
    private fun chooseRoute(){
        val controller=planner.controller;val now=Recorder.guide?.id;val records=controller.state.records
        if(records.isEmpty()){Popups.toast(activity,"No routes yet. Draw or import a route first.",true);return}
        if(graphOpen){graphOpen=false;showGraph(0f)}
        choosing=true;if(Recorder.state==Recorder.State.RECORDING){resumeAfter=true;Recorder.pause(activity)}
        fun back(){endChoosing();fillRecording()}
        content.removeAllViews();recordViews=null
        val heading=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        heading.addView(NativeUi.backLabel(activity,""){back()}.apply{contentDescription="Back to the recording";setPadding(dp(2),0,dp(6),0)},LinearLayout.LayoutParams(-2,dp(40)))
        heading.addView(NativeUi.text(activity,"Follow a route",16f).apply{setTypeface(null,Typeface.BOLD)},LinearLayout.LayoutParams(0,-2,1f))
        content.addView(heading)
        content.addView(muted(if(resumeAfter)"Recording paused while you choose" else "Recording paused",12f),LinearLayout.LayoutParams(-1,-2).apply{bottomMargin=dp(4)})
        val list=NativeUi.column(activity)
        for(r in records){
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(6),0,dp(6));isClickable=true;isFocusable=true;background=NativeUi.pressable(activity,null);contentDescription="Follow ${r.name}"
                setOnClickListener{if(r.id==now)back() else{endChoosing();fillRecording();planner.openToFollow(r.id)}}}
            val thumb=RouteThumbnailView(activity).apply{background=NativeUi.background(activity,NativeUi.chip,8,true);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
                tint=if(TrackLog.file(activity,r.id).exists())RECORD_LINE else RouteThumbnailView.RUST}
            row.addView(thumb,LinearLayout.LayoutParams(dp(54),dp(44)))
            val text=NativeUi.column(activity)
            text.addView(NativeUi.text(activity,r.name,13.5f).apply{setTypeface(null,Typeface.BOLD);maxLines=2})
            text.addView(NativeUi.text(activity,"${FieldGeo.distance(r.lengthMeters)} · opened ${NativeUi.ago(r.updatedMillis)}",11.5f).apply{setTextColor(NativeUi.detail)})
            row.addView(text,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(12)})
            row.addView(NativeUi.text(activity,if(r.id==now)"Following" else "Follow",13f).apply{setTextColor(if(r.id==now)NativeUi.muted else NativeUi.link);setTypeface(null,Typeface.BOLD);setPadding(dp(8),0,dp(4),0)})
            list.addView(row);controller.loadOther(r.id){route->if(route!=null)thumb.data(route.points)}
        }
        content.addView(ScrollView(activity).apply{addView(list)},LinearLayout.LayoutParams(-1,minOf(dp(280),dp(62)*records.size+dp(8))))
        if(now!=null)content.addView(button("Stop following"){Recorder.unfollow(activity);back()},LinearLayout.LayoutParams(-1,dp(38)).apply{topMargin=dp(6)})
    }
    private fun discardRecording()=Popups.confirm(activity,"Discard this recording? It cannot be recovered.","Discard",danger=true){Recorder.discard(activity);if(mode==Mode.RECORD)hide()}
    private fun stopRecording(){
        val field=EditText(activity).apply{setSingleLine();setText(Recorder.defaultName());textSize=15f;setTextColor(NativeUi.ink);filters=arrayOf(android.text.InputFilter.LengthFilter(80))
            background=NativeUi.background(activity,NativeUi.surface,10);setPadding(dp(12),dp(10),dp(12),dp(10));selectAll()}
        val summary="${FieldGeo.distance(Recorder.distance)} · ${FieldGeo.duration(Recorder.elapsed())} · ${FieldGeo.height(Recorder.ascent)} up"
        val h=Popups.dialog(activity,"Save recording",summary,view=field,buttons=listOf(
            Popups.Button("Discard",Popups.Kind.DANGER){discardRecording()},
            Popups.Button("Keep recording"),
            Popups.Button("Save",Popups.Kind.PRIMARY){
                val name=field.text.toString().trim().ifEmpty{Recorder.defaultName()}
                // The recording is only paused until its route is in the database: whatever goes
                // wrong (storage full, too many routes), it is still here to save again.
                Recorder.pause(activity)
                planner.controller.importTrack(Recorder.routeId(),name,Recorder.fixes.map{it.point}){points,problem->
                    if(points!=null){Recorder.saved(activity,points);if(mode==Mode.RECORD)hide();Popups.toast(activity,"Saved to your routes")}
                    else Popups.toast(activity,"Not saved. $problem Your recording is paused, not lost.",true)
                }
            }))
        Popups.keyboard(activity,h,field)
    }
    private fun recordingChanged(){
        updateRecordButton()
        main.removeCallbacks(tick);if(!front)return;if(Recorder.state!=Recorder.State.IDLE)main.post(tick)
        if(mode==Mode.RECORD)fillRecording()
        planner.refreshWalk()
        drawRecording()
    }
    /** The line and dot, at most every 2 s; the tick catches up when several fixes came at once. */
    private fun drawRecording(){
        val now=android.os.SystemClock.uptimeMillis()
        val count=if(Recorder.state==Recorder.State.IDLE)0 else Recorder.fixes.size
        if(count!=recordingDrawn&&(now-recordingLineAt>=2000||count==0)){recordingLineAt=now;recordingDrawn=count;overlays();rebuildPins()}
    }
    private fun updateRecordButton(){
        val state=Recorder.state
        recordIcon.state=state
        val chipShown=state!=Recorder.State.IDLE
        if((recordChip.visibility==View.VISIBLE)!=chipShown){recordChip.visibility=if(chipShown)View.VISIBLE else View.GONE;onRecordChip(chipShown)}
        if(state==Recorder.State.IDLE)return
        val time=FieldGeo.duration(Recorder.elapsed());val text="$time · ${FieldGeo.distance(Recorder.distance)}"
        if(recordChip.text.toString()!=text)recordChip.text=text
        recordChip.contentDescription=if(state==Recorder.State.PAUSED)"Recording paused. Show recording." else "Recording $time. Show recording."
    }

    // ---- Lines and pins on the map ----
    private fun overlays(){
        val paths=ArrayList<Triple<List<Coordinate>,Int,Int>>()
        if(Recorder.state!=Recorder.State.IDLE&&Recorder.fixes.size>=2)paths.add(Triple(recordedLine.of(Recorder.fixes),RECORD_LINE,-1))
        if(ruler.size>=2)paths.add(Triple(ruler.toList(),RULER_LINE,-1))
        planner.overlayPaths(paths)
    }
    /** The pictures fixed to the map (waypoint pins, the recording dot, ruler points and their
     * legs, a held point), drawn by the renderer with the map's names so they stay on the ground. */
    private fun rebuildPins(){
        val out=ArrayList<MapSprite>()
        val shown=if(showWaypoints)waypoints.all.toList() else emptyList()
        for(w in shown)out.add(MapSprite(w.point,pinBitmap(w.kind),bottom=true,minZoom=MapLayers.FAR_TRACKS_ZOOM))
        Recorder.fixes.lastOrNull()?.takeIf{Recorder.state!=Recorder.State.IDLE}?.let{f->out.add(MapSprite(f.point,dot(RECORD_LINE,Color.WHITE)))}
        for((i,p) in ruler.withIndex()){
            val colour=when(i){0->0xff2e7d46.toInt();ruler.lastIndex->0xffd8342b.toInt();else->Color.WHITE}
            out.add(MapSprite(p,dot(colour,if(colour==Color.WHITE)RULER_LINE else Color.WHITE)))
        }
        for(i in 1 until ruler.size){val a=ruler[i-1];val b=ruler[i]
            val mid=Coordinate((a.longitude+b.longitude)/2,(a.latitude+b.latitude)/2)
            val label=TextView(activity).apply{text="${FieldGeo.distance(FieldGeo.meters(a,b))} · ${FieldGeo.degrees(FieldGeo.bearing(a,b))}";textSize=11f;setTextColor(NativeUi.ink)
                setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));setPadding(dp(8),dp(3),dp(8),dp(3));background=NativeUi.background(activity,NativeUi.glass,10)}
            out.add(MapSprite(mid,MapSprites.of(label)))
        }
        dropped?.let{p->out.add(MapSprite(p,target))}
        pins=shown
        onSprites(out)
        // Where the pins stand on screen, for taps on them.
        terrain.pins(shown.map{it.point})
    }
    private fun place(points:List<Coordinate>,positions:FloatArray){if(points.size==pins.size)pinPositions=positions}
    private fun waypointAt(x:Float,y:Float):Waypoint?{
        if(terrain.planningPose.zoom<MapLayers.FAR_TRACKS_ZOOM)return null
        val list=pins;val at=pinPositions;var best:Waypoint?=null;var bestD=Float.MAX_VALUE
        for((i,w) in list.withIndex()){
            if(i*3+2>=at.size||at[i*3+2]<=0f)continue
            val px=at[i*3];val py=at[i*3+1]
            if(x<px-dp(18)||x>px+dp(18)||y<py-dp(42)||y>py+dp(6))continue
            val d=abs(x-px)+abs(y-(py-dp(22)));if(d<bestD){bestD=d;best=w}
        }
        return best
    }
    private fun pinBitmap(kind:Int)=pinBitmaps.getOrPut(kind){drawn(WaypointIcon(kind,true),dp(28),dp(38))}
    private fun dot(fill:Int,stroke:Int)=dots.getOrPut(fill to stroke){drawn(GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(fill);setStroke(dp(2),stroke)},dp(14),dp(14))}
    private val target by lazy{MapSprites.of(TargetView(),dp(34),dp(34))}
    private fun drawn(d:Drawable,w:Int,h:Int):Bitmap{
        val f=MapSprites.SCALE/activity.resources.displayMetrics.density
        val b=Bitmap.createBitmap(ceil(w*f).toInt(),ceil(h*f).toInt(),Bitmap.Config.ARGB_8888)
        val c=Canvas(b);c.scale(f,f);d.setBounds(0,0,w,h);d.draw(c);return b
    }

    // ---- Drawn icons ----
    /** A waypoint's symbol: on a teardrop pin ([pin]) or in a round badge. */
    inner class WaypointIcon(private val kind:Int,private val pin:Boolean):Drawable(){
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG)
        override fun draw(canvas:Canvas){
            val b=bounds;val w=b.width().toFloat()
            val r=if(pin)w*.46f else min(w,b.height().toFloat())*.48f
            val cx=b.exactCenterX();val cy=if(pin)b.top+r+dpf(1f) else b.exactCenterY()
            paint.style=Paint.Style.FILL
            if(pin){
                paint.color=Color.argb(70,0,0,0);canvas.drawOval(cx-r*.45f,b.bottom-dpf(4f),cx+r*.45f,b.bottom.toFloat(),paint)
                val path=Path().apply{moveTo(cx,b.bottom-dpf(2f));lineTo(cx-r*.62f,cy+r*.72f);lineTo(cx+r*.62f,cy+r*.72f);close()}
                paint.color=Waypoint.COLOURS[kind];canvas.drawPath(path,paint)
            }
            paint.color=Waypoint.COLOURS[kind];canvas.drawCircle(cx,cy,r,paint)
            paint.style=Paint.Style.STROKE;paint.strokeWidth=dpf(1.8f);paint.color=Color.WHITE;canvas.drawCircle(cx,cy,r-dpf(.9f),paint)
            symbol(canvas,cx,cy,r*.52f)
        }
        private fun symbol(c:Canvas,x:Float,y:Float,s:Float){
            paint.color=Color.WHITE;paint.style=Paint.Style.FILL
            when(kind){
                0->{c.drawPath(Path().apply{moveTo(x,y-s);lineTo(x+s*1.05f,y+s*.8f);lineTo(x-s*1.05f,y+s*.8f);close()},paint);paint.color=Waypoint.COLOURS[0];c.drawPath(Path().apply{moveTo(x,y-s*.05f);lineTo(x+s*.35f,y+s*.8f);lineTo(x-s*.35f,y+s*.8f);close()},paint)}
                1->{c.drawPath(Path().apply{moveTo(x,y-s*1.05f);cubicTo(x+s*.4f,y-s*.4f,x+s*.85f,y,x+s*.85f,y+s*.3f);cubicTo(x+s*.85f,y+s*.8f,x+s*.45f,y+s*1.05f,x,y+s*1.05f);cubicTo(x-s*.45f,y+s*1.05f,x-s*.85f,y+s*.8f,x-s*.85f,y+s*.3f);cubicTo(x-s*.85f,y,x-s*.4f,y-s*.4f,x,y-s*1.05f);close()},paint)}
                2->{c.drawRoundRect(x-s*.17f,y-s*.95f,x+s*.17f,y+s*.35f,s*.12f,s*.12f,paint);c.drawCircle(x,y+s*.75f,s*.19f,paint)}
                3->{c.drawRoundRect(x-s*1.0f,y-s*.55f,x+s*1.0f,y+s*.8f,s*.22f,s*.22f,paint);c.drawRect(x-s*.35f,y-s*.8f,x+s*.35f,y-s*.5f,paint);paint.color=Waypoint.COLOURS[3];c.drawCircle(x,y+s*.12f,s*.38f,paint)}
                else->{c.drawRect(x-s*.7f,y-s*.95f,x-s*.48f,y+s*1.0f,paint);c.drawPath(Path().apply{moveTo(x-s*.5f,y-s*.95f);lineTo(x+s*.9f,y-s*.55f);lineTo(x-s*.5f,y-s*.1f);close()},paint)}
            }
        }
        override fun getIntrinsicWidth()=dp(if(pin)28 else 20)
        override fun getIntrinsicHeight()=dp(if(pin)38 else 20)
        override fun setAlpha(alpha:Int){paint.alpha=alpha}
        override fun setColorFilter(filter:ColorFilter?){paint.colorFilter=filter}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
    /** The dropped pin: a red dot in a ring. */
    private inner class TargetView:View(activity){
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas:Canvas){val cx=width/2f;val cy=height/2f
            paint.style=Paint.Style.STROKE;paint.strokeWidth=dpf(4f);paint.color=Color.argb(150,255,255,255);canvas.drawCircle(cx,cy,width/2f-dpf(3f),paint)
            paint.strokeWidth=dpf(2f);paint.color=0xffd8342b.toInt();canvas.drawCircle(cx,cy,width/2f-dpf(3f),paint)
            paint.style=Paint.Style.FILL;canvas.drawCircle(cx,cy,dpf(5.5f),paint);paint.style=Paint.Style.STROKE;paint.strokeWidth=dpf(1.8f);paint.color=Color.WHITE;canvas.drawCircle(cx,cy,dpf(5.5f),paint)}
    }
    /** Record: a red dot; recording: a red square on red (stop-like), paused: two bars. */
    private inner class RecordIcon:Drawable(){
        var state=Recorder.State.IDLE;set(v){if(field!=v){field=v;invalidateSelf()}}
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG)
        override fun draw(canvas:Canvas){val cx=bounds.exactCenterX();val cy=bounds.exactCenterY();val u=bounds.width()/24f
            paint.style=Paint.Style.FILL
            when(state){
                Recorder.State.IDLE->{paint.color=0xffe03e2d.toInt();canvas.drawCircle(cx,cy,7*u,paint)}
                Recorder.State.RECORDING->{paint.color=0x33e03e2d;canvas.drawCircle(cx,cy,10*u,paint);paint.color=0xffe03e2d.toInt();canvas.drawRoundRect(cx-5*u,cy-5*u,cx+5*u,cy+5*u,1.5f*u,1.5f*u,paint)}
                Recorder.State.PAUSED->{paint.color=0xffe03e2d.toInt();canvas.drawRoundRect(cx-5.5f*u,cy-6*u,cx-1.5f*u,cy+6*u,u,u,paint);canvas.drawRoundRect(cx+1.5f*u,cy-6*u,cx+5.5f*u,cy+6*u,u,u,paint)}
            }}
        override fun getIntrinsicWidth()=dp(24);override fun getIntrinsicHeight()=dp(24)
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
    /** A ruler: a slanted bar with ticks (ink; blue while measuring). */
    private inner class RulerIcon:Drawable(){
        var on=false;set(v){if(field!=v){field=v;invalidateSelf()}}
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeCap=Paint.Cap.ROUND;strokeJoin=Paint.Join.ROUND}
        override fun draw(canvas:Canvas){val b=bounds;val u=b.width()/24f
            paint.color=if(on)RULER_LINE else NativeUi.ink;paint.strokeWidth=1.8f*u
            canvas.save();canvas.translate(b.left.toFloat(),b.top.toFloat());canvas.rotate(-45f,12*u,12*u)
            canvas.drawRoundRect(2.5f*u,8.5f*u,21.5f*u,15.5f*u,1.5f*u,1.5f*u,paint)
            for(i in 1..5){val x=2.5f*u+i*19f*u/6;canvas.drawLine(x,8.5f*u,x,8.5f*u+(if(i%2==0)3.5f else 2.2f)*u,paint)}
            canvas.restore()}
        override fun getIntrinsicWidth()=dp(24);override fun getIntrinsicHeight()=dp(24)
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
    fun close(){Recorder.unlisten(recorderChanged);main.removeCallbacks(tick)}
    companion object{
        /** The top of the bar a vertical drag moves it from, as the offline bar's. */
        const val DRAG_ZONE_DP=114
        /** The recording bar's graph, pulled right up. */
        const val GRAPH_DP=190
        const val PERMISSIONS=4202
        const val EXPORT_WAYPOINTS=4301
        const val ICON_ROUTE=0;const val ICON_OFFLINE=1;const val ICON_IMPORT=2
        val RULER_LINE=0xff2478d6.toInt()
        val RECORD_LINE=0xffe03e2d.toInt()
    }
}
