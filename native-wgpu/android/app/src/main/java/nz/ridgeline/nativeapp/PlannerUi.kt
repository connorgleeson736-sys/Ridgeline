package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.view.Gravity
import android.view.View
import android.widget.*
import java.util.concurrent.Executors
import kotlin.math.*

/** Native planner bindings; metadata lists and file/database I/O stay off the map thread. */
class PlannerUi(private val activity:Activity,private val root:FrameLayout,private val terrain:TerrainView,private val loader:TileLoader,mapHost:FrameLayout):AutoCloseable {
    private val main=Handler(Looper.getMainLooper())
    private val files=Executors.newSingleThreadExecutor()
    private val preferences=activity.getSharedPreferences("planner",0)
    internal val controller=RouteController(RouteDatabase(activity),java.util.concurrent.Executor{main.post(it)})
    private val passive=linkedMapOf<String,List<Coordinate>>()
    private val loading=hashSetOf<String>()
    private var lastPaths=emptyList<Triple<List<Coordinate>,Int,Int>>()
    /** Lines drawn with the routes (the ruler, a recording): see [overlayPaths]. */
    private var extraPaths=emptyList<Triple<List<Coordinate>,Int,Int>>()
    // Everything syncRoutes() draws is declared up here: the init block below already calls it, and
    // a property declared further down is still null then (the app closed at launch for that).
    /** A tapped DOC track drawn over the map while its summary is open. */
    private var trackLine:List<Coordinate>?=null
    private var trackPart:List<Coordinate>?=null
    private val trackColor=Color.rgb(255,201,74)
    private val trackDim=Color.argb(150,255,214,120)
    private var compareLines=emptyList<List<Coordinate>>()
    /** The open track's line with the heights along it, for its gradient. */
    private var trackHeights:Pair<List<Coordinate>,List<NativeGeo.ProfilePoint>>?=null
    fun trackHeights(line:List<Coordinate>,values:List<NativeGeo.ProfilePoint>){trackHeights=line to values;syncRoutes()}
    /** Where the shown part of the track ([trackPart]) is along it. */
    var trackSpans:()->List<Pair<Double,Double>> = {emptyList()}
    /** Whether a line on the map is in its gradient's colours (their key shows then). */
    var onGradient:(Boolean)->Unit={}
    private var painted:Steepness.Painted?=null
    private var paintedFrom:List<Any>?=null
    private var lastPainted:Steepness.Painted?=null
    /** The open track's or route's gradient, or null (not ticked in Map layers, or no heights yet). */
    private fun gradient():Steepness.Painted?{
        if(!loader.mapSettings.state.gradient)return null
        val state=controller.state;val track=trackLine
        val (line,values)=if(track!=null)trackHeights?.takeIf{it.first===track}?:return null
            else if(!state.dragging&&state.points.size>=2&&profilePoints==state.points)state.points to profileValues else return null
        val spans=if(track!=null&&trackPart!=null)trackSpans()else emptyList()
        val from=paintedFrom
        if(from==null||from[0]!==line||from[1]!==values||from[2]!=spans){paintedFrom=listOf(line,values,spans);painted=Steepness.paint(line,values,spans)}
        return painted
    }
    /** Track gradient ticked or unticked in Map layers. */
    fun gradientChanged(){chart.gradient=loader.mapSettings.state.gradient;syncRoutes()}
    fun overlayPaths(paths:List<Triple<List<Coordinate>,Int,Int>>){if(paths==extraPaths)return;extraPaths=paths;syncRoutes()}
    /** First refusal of a map tap while no route is drawn (the ruler takes them). */
    var interceptTap:((Double,Double)->Boolean)?=null
    private var lastShape=emptyList<Boolean>()
    private var summaryPoints=emptyList<Coordinate>()
    private var routeLength=0.0
    private var profilePoints=emptyList<Coordinate>()
    private var profileDirty=false
    private var profileValues=emptyList<NativeGeo.ProfilePoint>()
    /** Last requested profile: detail pass included, and its in-view focus. */
    private var profileDetail=false
    private var profileFocus=""
    private val settle=Runnable{cameraSettled()}
    private var export:Triple<String?,String,List<Coordinate>>?=null
    private var restoring=false
    private var restoreId:String?=null
    private var closed=false
    private var lastId:String?=null
    internal val sheet=NativeSheet(root,mapHost)
    private val panel=sheet.content
    private val summary=TextView(activity).apply{textSize=12f;setPadding(0,dp(2),0,dp(2))}
    /** At the start of the sheet's grip row: "Saving…" while a change is stored, then "✓ Saved". */
    private val saveLabel get()=sheet.status
    private fun showSaveLabel(){
        val st=controller.state
        val (text,color)=when{
            st.points.isEmpty()->"" to NativeUi.muted
            st.error!=null||st.saveState==RouteController.SaveState.ERROR->"Not saved" to NativeUi.orange
            st.saveState==RouteController.SaveState.SAVING->"Saving…" to NativeUi.muted
            st.saveState==RouteController.SaveState.SAVED->"✓ Saved" to SAVED_GREEN
            else->"" to NativeUi.muted}
        if(saveLabel.text.toString()!=text)saveLabel.text=text
        saveLabel.setTextColor(color);saveLabel.setTypeface(null,if(color==SAVED_GREEN)android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
        val v=if(text.isEmpty())View.GONE else View.VISIBLE;if(saveLabel.visibility!=v)saveLabel.visibility=v
        // Beside the name on the low sheet the status is smaller and stays on one line.
        saveLabel.textSize=11f
    }
    /** Capacitor's section ends on the map: green A, orange B. */
    private val rangeBadges=listOf("A" to ElevationProfileView.START,"B" to ElevationProfileView.END).map{(label,color)->TextView(activity).apply{
        text=label;textSize=10f;setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(Color.WHITE);gravity=Gravity.CENTER;visibility=View.GONE;elevation=dp(3).toFloat()
        background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(color);setStroke(dp(2),Color.WHITE)}
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }}
    private val chart=ElevationProfileView(activity)
    private val tools=LinearLayout(activity)
    private var placeTools:(Boolean)->Unit={}
    private var toolsDrawing=false
    private val edit=button("Done"){controller.drawing(!controller.state.drawing)}
    private val undo=button("Undo"){controller.undo()}
    /** The open route is to be followed by the recording (FieldUi.follow). */
    var onFollow:()->Unit={}
    private var toFollow:String?=null
    /** Opens a saved route, the map staying where it is, then follows it ([onFollow]). */
    internal fun openToFollow(key:String){if(controller.state.id==key&&controller.state.points.size>=2&&!controller.state.drawing){onFollow();return};toFollow=key;switchTo(key)}
    private val delete=button("Delete point"){controller.deleteSelected()}
    /** Adds the route (or the section chosen on its graph) to Compare and opens it. */
    var onCompare:(String,List<Coordinate>,Pair<Double,Double>?)->Unit={_,_,_->}
    private val compare=button("Compare"){val st=controller.state;if(st.points.size>=2)onCompare(st.name.trim().ifBlank{"Untitled route"},st.points,chart.chosen())}
    private fun syncCompare(){val drawing=controller.state.drawing;val v=if(drawing)View.GONE else View.VISIBLE;if(compare.visibility!=v)compare.visibility=v
        compare.isEnabled=controller.state.points.size>=2;val t=compareLabel(activity,chart.chosen()!=null).toString();if(compare.text.toString()!=t)compare.text=t}
    private val stats=listOf("Distance","Ascent","Descent","Highest").map{StatView(activity).apply{text=it+"\n—"}}
    /** Capacitor route stat: small muted label above a larger value. */
    private class StatView(context:android.content.Context):TextView(context){
        init{textSize=13f;setTextColor(NativeUi.ink)}
        override fun setText(text:CharSequence?,type:BufferType?){
            val plain=text?.toString();val split=plain?.indexOf('\n')?:-1
            if(text is android.text.Spanned||plain==null||split<0){super.setText(text,type);return}
            val styled=android.text.SpannableString(plain)
            styled.setSpan(android.text.style.RelativeSizeSpan(.8f),0,split,0);styled.setSpan(android.text.style.ForegroundColorSpan(NativeUi.muted),0,split,0)
            styled.setSpan(android.text.style.RelativeSizeSpan(1.25f),split+1,plain.length,0)
            super.setText(styled,BufferType.SPANNABLE)
        }
    }
    private fun metres(value:Double)=String.format(java.util.Locale.ROOT,"%,d m",value.roundToInt())
    // ---- A recorded route: its times, under the stats ----
    private val timing=listOf("Total time","Moving time","Avg speed","Avg pace").map{StatView(activity)}
    private val timingRow=LinearLayout(activity).apply{visibility=View.GONE}
    private var log:TrackLog?=null
    private fun loadLog(id:String?){
        log=null;showLog();if(id==null)return
        files.execute{val read=TrackLog.read(activity,id);main.post{if(!closed){
            if(recordings.put(id,read!=null)!=(read!=null)){syncRoutes();if(drawer!=null)renderDrawer()}
            if(controller.state.id==id){log=read;showLog()}}}}
    }
    /** Which saved routes are recordings: drawn red, as while recording. */
    private val recordings=HashMap<String,Boolean>()
    private fun isRecording(id:String?)=id!=null&&recordings.getOrPut(id){TrackLog.file(activity,id).exists()}
    // ---- Its graphs: elevation, speed or steepness, chosen above the graph ----
    private var metric=ProfileMetric.ELEVATION
    private val metrics=NativeUi.segmented(activity,ProfileMetric.values().map{it.label},{metric.ordinal},28,12.5f){metric=ProfileMetric.values()[it];chart.metric=metric}.apply{visibility=View.GONE}
    private fun showMetrics(){val v=if(recorded!=null&&chart.visibility==View.VISIBLE)View.VISIBLE else View.GONE;if(metrics.visibility!=v)metrics.visibility=v}
    /** Its elevation as recorded, while the line is as recorded: shown in place of the map's heights. */
    private var recorded:List<NativeGeo.ProfilePoint>?=null
    private fun showLog(){
        val points=controller.state.points
        // The times stay with the route when its line is edited; the recorded graph needs the line walked.
        val l=log;recorded=l?.takeIf{it.matches(points)}?.profile(NativeGeo.length(points))
        chart.note=if(recorded!=null)l!!.dates() else ""
        chart.metric=if(recorded!=null)metric else ProfileMetric.ELEVATION;chart.tint=if(l!=null)FieldUi.RECORD_LINE else ElevationProfileView.END;showMetrics()
        if(recorded!=null&&profilePoints==points&&points.size>=2){loader.cancelProfile();showRecorded(points)}
        val v=if(l==null)View.GONE else View.VISIBLE
        if(l!=null)for((view,pair) in timing.zip(listOf("Total time" to TrackLog.time(l.elapsed),"Moving time" to TrackLog.time(l.moving),"Avg speed" to (l.speed?.let(FieldGeo::speed)?:"—"),"Avg pace" to (l.speed?.let(TrackLog::pace)?:"—"))))show(view,"${pair.first}\n${pair.second}")
        if(timingRow.visibility!=v){timingRow.visibility=v;if(!sheet.expanded())main.post{sheet.refresh()}}
    }
    private var drawer:View?=null
    fun drawerOpen()=drawer!=null
    private var drawerList:LinearLayout?=null
    private var drawerStamp:Any?=null
    private data class Card(val view:LinearLayout,val name:TextView,val thumb:RouteThumbnailView,val summary:TextView,val pill:TextView,val more:View)
    /** Combine with…: the route chosen first; the sidebar's list picks the one to join it. */
    private var combineFrom:String?=null
    private var combineBanner:TextView?=null
    private var routesButtons:View?=null
    private val drawerCards=linkedMapOf<String,Card>()
    private var updatingCards=false
    private var combineButton:TextView?=null
    private var closeAllButton:TextView?=null
    private val combineSelection=linkedMapOf<String,Boolean>()
    var onOffline:()->Unit={}
    /** A tap on the map while not drawing a route (e.g. hunting area details). */
    var onIdleTap:(Double,Double)->Unit={_,_->}
    /** A search result chosen: true if it opened its own summary (tracks, huts). */
    internal var onPlace:(PlaceSearch.Place)->Boolean={false}
    /** Results ahead of the place names (Te Araroa and its sections). */
    internal var extraResults:(String,Coordinate)->List<PlaceSearch.Result> = {_,_->emptyList()}
    /** Fills the drawer's saved-regions section under the routes (OfflineUi). */
    var savedRegions:(LinearLayout,()->Unit)->Unit={_,_->}
    /** Saved regions left unfinished, flagged beside "Download offline region". */
    private var unfinished=0;private var unfinishedView:TextView?=null
    fun setUnfinished(count:Int){unfinished=count;showUnfinished()}
    private fun showUnfinished(){unfinishedView?.apply{
        text=if(unfinished>0)android.text.SpannableString("Offline maps  ⚠").apply{setSpan(android.text.style.ForegroundColorSpan(if(isSelected)NativeUi.onInk else NativeUi.orange),length-1,length,0)} else "Offline maps"
        contentDescription=if(unfinished>0)"Offline maps, $unfinished unfinished" else "Offline maps"}}
    var onProfilePoint:(Coordinate?)->Unit={}
    var onDrawing:(Boolean)->Unit={}
    /** The route bar opening (other bottom bars close). */
    var onRouteSheet:()->Unit={}
    /** Fills the kea menu's waypoint list (FieldUi); the function closes the menu. */
    var savedWaypoints:(LinearLayout,()->Unit)->Unit={_,_->}
    /** Create new: the list of things to make (route, track, waypoint, offline map, import, measure). */
    var onCreateNew:(View)->Unit={newRoute()}
    private var routeSheetOpen=false
    /** Bottom map controls move above the route sheet's overlapping edge. */
    var onMapCover:(Int)->Unit={}
    /** Height of the map the route sheet covers at its stop, for framing. */
    var onMapInset:(Int)->Unit={}
    private var fitOpenedPending=false
    /** Offline place search (LINZ Gazetteer, DOC huts, campsites and walks),
     * loaded on first use off the main thread. */
    @Volatile private var placeSearch:PlaceSearch?=null
    private var searchQuery=""
    private var searchResults:LinearLayout?=null
    private var routesContent:List<View> = emptyList()
    /** Shows the sidebar's chosen tab (Routes or Offline maps). */
    private var applyTab:()->Unit={}
    private val searchRun=Runnable{runSearch()}
    private fun loadSearch(){if(placeSearch==null)files.execute{if(placeSearch==null)placeSearch=PlaceSearch.get(activity.assets);main.post{if(searchQuery.isNotBlank())runSearch()}}}
    private fun runSearch(){
        val query=searchQuery;val list=searchResults?:return
        if(query.isBlank()){main.removeCallbacks(searchingNote);list.removeAllViews();list.visibility=View.GONE;for(v in routesContent)v.visibility=View.VISIBLE;applyTab();return}
        list.visibility=View.VISIBLE;for(v in routesContent)v.visibility=View.GONE
        val engine=placeSearch
        if(engine==null){list.removeAllViews();list.addView(NativeUi.text(activity,"Searching…",13f).apply{setTextColor(NativeUi.muted);setPadding(0,dp(10),0,dp(10))});loadSearch();return}
        val near=terrain.cameraPose.let{Coordinate(it.longitude,it.latitude)}
        // Until it answers (only when it takes a moment, so a quick search does not flicker).
        main.removeCallbacks(searchingNote);main.postDelayed(searchingNote,200)
        files.execute{val results=(runCatching{extraResults(query,near)}.getOrDefault(emptyList())+engine.search(query,near)).take(30);main.post{if(searchQuery==query&&searchResults===list){main.removeCallbacks(searchingNote);showResults(list,results)}}}
    }
    private val searchingNote=Runnable{val list=searchResults;if(searchQuery.isNotBlank()&&list!=null){list.removeAllViews();list.addView(NativeUi.text(activity,"Searching…",13f).apply{setTextColor(NativeUi.muted);setPadding(0,dp(10),0,dp(10))})}}
    private fun showResults(list:LinearLayout,results:List<PlaceSearch.Result>){
        list.removeAllViews()
        if(results.isEmpty()){list.addView(NativeUi.text(activity,"No places, huts or tracks found.",13f).apply{setTextColor(NativeUi.muted);setPadding(0,dp(10),0,dp(10))});return}
        for(result in results){val place=result.place
            val row=NativeUi.column(activity).apply{setPadding(dp(2),dp(8),dp(2),dp(8));background=NativeUi.pressable(activity,null);isClickable=true;contentDescription="${PlaceSearch.label(place.kind)} ${place.name}"}
            row.addView(NativeUi.text(activity,place.name,14f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.ink);maxLines=2})
            val distance=if(result.distanceKm<1)"${(result.distanceKm*1000).roundToInt()} m away" else if(result.distanceKm<100)String.format(java.util.Locale.ROOT,"%.1f km away",result.distanceKm)else"${result.distanceKm.roundToInt()} km away"
            row.addView(NativeUi.text(activity,listOf(PlaceSearch.label(place.kind),place.detail,distance).filter{it.isNotBlank()}.joinToString(" · "),11.5f).apply{setTextColor(NativeUi.detail);maxLines=2})
            row.setOnClickListener{
                hideKeyboard();dismissDrawer()
                val point=Coordinate(place.longitude,place.latitude)
                terrain.focus(listOf(point),PlaceSearch.zoom(place.kind))
                if(!onPlace(place)){terrain.inspect(point);main.removeCallbacks(clearFound);main.postDelayed(clearFound,8000)}
            }
            list.addView(row);NativeUi.divider(list)
        }
    }
    private val clearFound=Runnable{terrain.inspect(null)}
    // Build the search index in the background shortly after launch, so it is
    // normally ready before the search field is first used.
    init{main.postDelayed({if(!closed)loadSearch()},4000)}
    private fun hideKeyboard(){(activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).hideSoftInputFromWindow(root.windowToken,0)}
    private var combiningPending=false
    private fun dp(value:Int)=(value*activity.resources.displayMetrics.density+.5f).toInt()
    private fun button(text:String,action:()->Unit)=NativeUi.button(activity,text,action=action)
    // ---- Waypoints along the route ----
    /** Saved waypoints near a line (distance along, name, kind), shown on the profile. */
    var nearWaypoints:(List<Coordinate>)->List<Triple<Double,String,Int>> ={emptyList()}
    /** "Add waypoint": the next map tap on the line places one; the callback reopens the route. */
    var onPlaceWaypoint:(List<Coordinate>,()->Unit)->Unit={_,_->}
    /** A waypoint kind's badge, drawn on the profile. */
    var chartPinIcon:(Int)->android.graphics.drawable.Drawable?
        get()=chart.pinIcon
        set(v){chart.pinIcon=v}
    /** In the tools row (not drawing): a waypoint on the route. */
    private val waypointButton=NativeUi.button(activity,"+ Waypoint"){
        val points=controller.state.points;if(points.size<2)return@button
        val id=controller.state.id
        // Lowered so the route shows above it while the place is tapped; Save or Cancel brings the route back.
        // The sheet is put away (the route stays drawn) while the place is tapped; Save or Cancel brings it back.
        if(id==null)return@button
        park()
        onPlaceWaypoint(points){unpark()}
    }.apply{contentDescription="Add waypoint"}
    /** The tools row: drawing, Done (black), Undo, Export GPX and Delete point; looking at a
     * route, Edit, Compare, + Waypoint and Export GPX. */
    private fun showWaypointButton(){
        val drawing=controller.state.drawing
        fun shown(v:View,on:Boolean){val want=if(on)View.VISIBLE else View.GONE;if(v.visibility!=want)v.visibility=want}
        shown(waypointButton,!drawing);shown(undo,drawing);shown(delete,drawing)
        waypointButton.isEnabled=controller.state.points.size>=2&&controller.state.id!=null&&!controller.state.busy
        if(editPrimary!=drawing){editPrimary=drawing
            edit.setTextColor(if(drawing)NativeUi.onInk else NativeUi.ink)
            edit.background=NativeUi.pressable(activity,NativeUi.background(activity,if(drawing)NativeUi.ink else NativeUi.surface,7,true))}
    }
    private var editPrimary:Boolean?=null
    /** The route sheet was closed (a waiting Add waypoint stops). */
    var onRouteClosed:()->Unit={}
    /** The waypoints changed: the profile's pins follow. */
    fun refreshPins(){if(profilePoints.size>=2)chart.pins=nearWaypoints(profilePoints)}
    /** Capacitor drawer actions: orange text links. */
    private fun link(text:String,action:()->Unit)=TextView(activity).apply{this.text=text;textSize=15f;setTextColor(NativeUi.link);gravity=Gravity.CENTER_VERTICAL;setPadding(0,0,dp(18),0);isClickable=true;isFocusable=true;background=NativeUi.pressable(activity,null);setOnClickListener{action()}}
    /** Set text only when it changes: each set re-lays-out the sheet, and drags
     * update route state on every move. */
    private fun show(view:TextView,value:String){if(view.text.toString()!=value)view.text=value}
    private fun toast(message:String){Popups.toast(activity,message,true)}
    init {
        // Capacitor route sheet: name field, stats, a chart that fills the
        // expanded sheet, then Edit / Undo / Export GPX / Delete point.
        // The name and "✓ Saved" are on the grip row at both stops; a tap on the name renames
        // the route (its box focused, the keyboard up).
        sheet.onRename={val now=controller.state.name.trim().takeUnless{it=="Untitled route"}?:""
            Popups.input(activity,"Rename route",now,80){name->controller.name(name);controller.flush()}}
        // Same columns as the tool buttons below (equal widths, 8 dp gaps), centred.
        // Stats size to their text (two lines, larger phone fonts too) and line up by their tops.
        val statRow=LinearLayout(activity)
        panel.addView(statRow.apply{isBaselineAligned=false;for((i,v) in stats.withIndex())addView(v.apply{gravity=Gravity.CENTER;minHeight=dp(40);maxLines=2},LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(8)})})
        panel.addView(timingRow.apply{isBaselineAligned=false;for((i,v) in timing.withIndex())addView(v.apply{gravity=Gravity.CENTER;minHeight=dp(40);maxLines=2},LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(8)})})
        panel.addView(metrics,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8);bottomMargin=dp(2)})
        panel.addView(chart,LinearLayout.LayoutParams(-1,0,1f).apply{topMargin=dp(4)})
        val export=button("Export GPX"){exportGpx()}.apply{setOnLongClickListener{shareGpx();true};contentDescription="Export GPX. Long press to share."}
        delete.setTextColor(android.content.res.ColorStateList(arrayOf(intArrayOf(-android.R.attr.state_enabled),intArrayOf()),intArrayOf(Color.argb(110,186,99,53),Color.rgb(186,99,53))))
        // Tools line up by their tops (not their text baselines) and all take the height of the
        // tallest, so a label on two lines ("Export GPX" on a narrow phone) is never cut off.
        tools.isBaselineAligned=false
        val toolViews=listOf(edit,undo,compare,waypointButton,export,delete)
        CompareStore.listen{syncCompare()}
        for((i,view) in toolViews.withIndex())tools.addView(view.apply{textSize=11f;minimumHeight=dp(30);minHeight=dp(30);maxLines=2;gravity=Gravity.CENTER;setPadding(dp(4),dp(2),dp(4),dp(2))},LinearLayout.LayoutParams(0,-1,1f).apply{if(i>0)marginStart=dp(6)})
        // A label that still wraps (a narrow phone, a large font) gets a smaller font.
        tools.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->for(v in toolViews)if(v.lineCount>1&&v.textSize>NativeUi.dp(activity,10).toFloat())v.textSize=9.5f}
        // The tools sit at the bottom of the sheet: a spacer takes any room the chart does not.
        val spacer=View(activity);panel.addView(spacer,LinearLayout.LayoutParams(-1,0,1f))
        panel.addView(tools,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)});panel.addView(summary)
        // While drawing, the tools sit right under the name, so the lowest stop keeps them.
        placeTools={drawing->
            if((panel.indexOfChild(tools)==0)!=drawing){panel.removeView(tools)
                panel.addView(tools,if(drawing)0 else panel.indexOfChild(spacer)+1,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(if(drawing)2 else 6);bottomMargin=dp(if(drawing)6 else 0)})}
            sheet.peekContent=if(drawing)({tools.height.takeIf{it>0}?.let{it+dp(14)}?:dp(48)}) else ({null})
            sheet.peekView={tools}
        }
        // The compact stop shows the stats and tools whole, however tall the phone's font makes them.
        sheet.compactContent={if(statRow.height>0&&tools.height>0)statRow.height+(if(timingRow.visibility==View.VISIBLE)timingRow.height else 0)+dp(6)+tools.height+dp(10)else 0}
        val resize=View.OnLayoutChangeListener{_,_,top,_,bottom,_,oldTop,_,oldBottom->if(bottom-top!=oldBottom-oldTop&&!sheet.expanded())main.post{sheet.refresh()}}
        statRow.addOnLayoutChangeListener(resize);timingRow.addOnLayoutChangeListener(resize);tools.addOnLayoutChangeListener(resize)
        sheet.onClose={controller.unload();onRouteClosed()}
        sheet.onCover={onMapCover(it)};sheet.onInset={onMapInset(it)}
        sheet.onSnap={expanded->showSaveLabel();chart.visibility=if(expanded)View.VISIBLE else View.GONE;showMetrics();spacer.visibility=if(expanded)View.GONE else View.VISIBLE;summary.visibility=if(expanded&&controller.state.drawing)View.VISIBLE else View.GONE;if(!expanded&&chart.rangeEnds()==null)chart.clearInspection();showWaypointButton()}
        for(badge in rangeBadges)mapHost.addView(badge,1,android.widget.FrameLayout.LayoutParams(dp(22),dp(22)))
        terrain.onRangeMarkers={points,positions->
            for((i,badge) in rangeBadges.withIndex()){
                val visible=i<points.size&&i*3+2<positions.size&&positions[i*3+2]>0f
                badge.visibility=if(visible)View.VISIBLE else View.GONE
                if(visible){badge.translationX=positions[i*3]-dp(11);badge.translationY=positions[i*3+1]-dp(11)-terrain.topExtra}
            }
        }
        // The chart draws its own readout; the map shows one cursor, or A and B
        // for a dragged section (Capacitor hides the cursor while selecting).
        chart.onInspect={p,_->if(chart.rangeEnds()==null)onProfilePoint(p.point)}
        chart.onRange={_->val ends=chart.rangeEnds();if(ends!=null){onProfilePoint(null);terrain.rangeMarkers(listOf(ends.first,ends.second))}else terrain.rangeMarkers(emptyList());syncCompare()}
        chart.onLeave={onProfilePoint(null);terrain.rangeMarkers(emptyList())}
        terrain.onMapTap=mapTap@{x,y,index->
            val state=controller.state
            if(index>=0&&state.drawing)controller.select(index)
            else if(state.drawing){
                val epoch=state.revision
                val insertion=nearestSegment(x,y)
                // On or near a hut (its dot or its name): the point locks onto the hut.
                val hut=hutAt(x,y)
                if(hut!=null){if(insertion>=0)report(controller.insert(insertion,hut.second))else follow(hut.second,true);return@mapTap}
                terrain.pick(x,y){hit->
                    if(hit==null)toast("Terrain is still loading here.")
                    else if(controller.state.drawing&&controller.state.revision==epoch){
                        val point=Coordinate(hit[0],hit[1])
                        if(insertion<0)follow(point)
                        else report(if(insertion>=0)controller.insert(insertion,point)else controller.append(point))
                    }
                }
            }
            else if(interceptTap?.invoke(x,y)!=true)onIdleTap(x,y)
        }
        terrain.onWaypointDragStart={index->controller.beginDrag(index).also{if(it)startDrag()}}
        terrain.onWaypointDrag={p->dragTo(p)}
        terrain.onWaypointDragEnd={done->endDrag(done)}
        controller.observe{state,change->
            if(combiningPending&&change==RouteController.Change.OPENED){combineSelection.clear();combiningPending=false}else if(state.error!=null&&!state.busy)combiningPending=false
            if(!restoring&&state.loaded){restoring=true;val old=preferences.getString("active",null);if(old!=null&&state.records.any{it.id==old}){restoreId=old;main.post{controller.open(old)}}}
            val routeOpen=state.drawing||state.points.isNotEmpty()||state.id!=null
            if(routeOpen&&!routeSheetOpen)onRouteSheet()
            if(!routeOpen)parked=false
            routeSheetOpen=routeOpen;sheet.show(routeOpen&&!parked)
            terrain.routeEditing=state.drawing;onDrawing(state.drawing)
            if(state.drawing!=toolsDrawing){toolsDrawing=state.drawing;placeTools(state.drawing);if(sheet.lowered())sheet.refresh()}
            sheet.title(state.name)
            show(edit,if(state.drawing)"Done"else"Edit");edit.isEnabled=state.loaded&&!state.busy
            undo.isEnabled=state.drawing&&state.canUndo&&!state.busy;delete.isEnabled=state.drawing&&state.selected>=0&&!state.busy;syncCompare()
            if(change!=RouteController.Change.PREVIEW&&state.points!==summaryPoints){summaryPoints=state.points;routeLength=NativeGeo.length(state.points)}
            showSaveLabel()
            show(summary,state.error?:if(state.points.isEmpty())"Tap the map to add points" else "");(if(sheet.expanded()&&state.drawing&&summary.text.isNotEmpty())View.VISIBLE else View.GONE).let{if(summary.visibility!=it)summary.visibility=it}
            if(change==RouteController.Change.OPENED||state.id!=lastId)loadLog(state.id) else if(change==RouteController.Change.GEOMETRY)showLog()
            if(state.id!=lastId){lastId=state.id;preferences.edit().apply{if(state.id==null)remove("active")else putString("active",state.id)}.apply()}
            show(stats[0],"Distance\n${formatDistance(routeLength)}");showWaypointButton()
            if(state.id!=null)passive[state.id]=state.points
            passive.keys.retainAll(state.records.map{it.id}.toSet()+state.opened)
            syncRoutes()
            if(change==RouteController.Change.OPENED&&state.points.isNotEmpty()){if(state.id!=restoreId){if(fitOpenedPending)fitOpened()else terrain.focus(state.points,animate=true,glide=true)};restoreId=null}
            if(state.dragging){if(change==RouteController.Change.PREVIEW){loader.cancelProfile();onProfilePoint(null);profileDirty=true}}
            else if(state.points!=profilePoints||profileDirty){
                profileDirty=false;profilePoints=state.points;profileValues=emptyList();chart.data(emptyList());chart.walk(null);chart.markers=emptyList();chart.pins=emptyList();onProfilePoint(null);terrain.rangeMarkers(emptyList())
                for(i in 1..3)stats[i].text=listOf("","Ascent","Descent","Highest")[i]+"\n—"
                chart.message=if(state.points.size>=2)"Loading elevation profile…"else"Elevation will appear here"
                loader.cancelProfile()
                if(state.points.size>=2)requestProfile(state.points,!state.drawing,true)
            }else if(!state.drawing&&!profileDetail&&state.points.size>=2){
                // Capacitor: drawing shows the quick preview; finishing refines it.
                requestProfile(state.points,true,false)
            }
            if(drawer!=null)renderDrawer()
            if(toFollow!=null&&(change==RouteController.Change.OPENED||state.error!=null)){val go=state.error==null&&toFollow==state.id&&state.points.size>=2;toFollow=null;if(go)main.post{if(!closed)onFollow()}}
        }
    }
    private fun showRecorded(points:List<Coordinate>){
        val values=recorded?:return;val l=log?:return
        profileValues=values;chart.data(values);refreshWalk();chart.pins=nearWaypoints(points);syncRoutes()
        stats[1].text="Ascent\n"+metres(l.ascent);stats[2].text="Descent\n"+metres(l.descent);stats[3].text="Highest\n${l.highest?.let(::metres)?:"—"}"
        chart.refreshInspection();markHuts(points,values)
    }
    private fun markHuts(points:List<Coordinate>,values:List<NativeGeo.ProfilePoint>)=files.execute{
        val search=placeSearch?:PlaceSearch.get(activity.assets)?.also{placeSearch=it}
        val huts=search?.let{s->RouteHuts.along(values,s::within)}.orEmpty()
        main.post{if(!closed&&profilePoints==points){chart.markers=huts;onGuide()}}
    }
    /** The open route, to be followed while recording; its heights and huts once they are in ([onGuide]). */
    internal fun guide():RouteGuide?{
        val st=controller.state;if(st.points.size<2)return null
        val measured=profilePoints==st.points&&profileValues.size>=2
        return RouteGuide(st.id?:"",st.name.trim().ifBlank{"Untitled route"},if(measured)profileValues else RouteGuide.flat(st.points),if(measured)chart.markers else emptyList())
    }
    /** Where the walk being recorded along the open route is, on its graph. */
    internal fun refreshWalk(){
        val g=Recorder.guide?.takeIf{Recorder.state!=Recorder.State.IDLE};val l=profileValues
        val same=g!=null&&l.size>=2&&g.line.first().point==l.first().point&&FieldGeo.meters(g.line.last().point,l.last().point)<1&&abs(g.length-l.last().distance)<g.length*.02+5
        chart.walk(if(same)g!!.along?.let{it/g.length*l.last().distance} else null,g?.back==true,g?.on==true)
    }
    /** The open route's heights and huts have come. */
    internal var onGuide:()->Unit={}
    private fun focusBounds()=RouteProfile.focusBounds(terrain.cameraPose,(terrain.width/terrain.pixelScale).roundToInt(),(terrain.height/terrain.pixelScale).roundToInt())
    private fun requestProfile(points:List<Coordinate>,detail:Boolean,previewFirst:Boolean){
        val focus=if(detail)focusBounds()else null
        profileDetail=detail;profileFocus=focus?.stamp()?:"overview"
        if(recorded!=null){showRecorded(points);return}
        loader.profile(points,detail,focus,previewFirst){values,_->
            if(closed||profilePoints!=points||recorded!=null)return@profile
            profileValues=values;chart.data(values);refreshWalk();chart.pins=nearWaypoints(points);syncRoutes();val totals=NativeGeo.totals(values.map{it.height})
            val measured=values.count{it.height!=null}>=2
            stats[1].text="Ascent\n"+if(measured&&totals.complete)metres(totals.ascent)else"—";stats[2].text="Descent\n"+if(measured&&totals.complete)metres(totals.descent)else"—";stats[3].text="Highest\n${totals.high?.let(::metres)?:"—"}"
            if(values.count{it.height!=null}<2)chart.message="Elevation unavailable";chart.refreshInspection()
            // Huts on the route (at its start or end, or passed on the way): marked on the profile.
            markHuts(points,values)
        }
    }
    /** Camera moved: once it settles, refine the in-view part of the route at
     * 2 m spacing (Capacitor re-samples when its zoom-15+ view bounds change). */
    fun cameraChanged(){main.removeCallbacks(settle);main.postDelayed(settle,400)}
    private fun cameraSettled(){
        if(closed)return
        if(terrain.gestureInProgress){main.postDelayed(settle,400);return}
        val state=controller.state
        if(state.drawing||state.dragging||state.points.size<2||state.points!=profilePoints||!profileDetail||recorded!=null)return
        val stamp=focusBounds()?.stamp()?:"overview"
        if(stamp!=profileFocus)requestProfile(state.points,true,false)
    }
    /** A new route was started (its one-off tip). */
    var onRouteStarted:()->Unit={}
    fun newRoute(){dismissDrawer();controller.newRoute();onRouteStarted()}
    fun dismissDrawer():Boolean{val view=drawer?:return false;combineFrom=null;combineBanner=null;routesButtons=null;root.removeView(view);drawer=null;drawerList=null;searchResults=null;routesContent=emptyList();routesEmpty=null;main.removeCallbacks(searchRun);drawerStamp=null;drawerCards.clear();combineButton=null;closeAllButton=null;return true}
    private fun fitOpened(){
        val state=controller.state;val all=ArrayList<Coordinate>();all.addAll(state.points)
        for(id in state.opened)if(id!=state.id)passive[id]?.let(all::addAll)
        terrain.focus(all,animate=true,glide=true);fitOpenedPending=state.opened.any{it!=state.id&&passive[it]==null}
    }
    private fun report(result:RouteEditor.Result){
        when(result){RouteEditor.Result.TOO_CLOSE->toast("Place the next point at least 5 m away.");RouteEditor.Result.OUTSIDE_NZ->toast("Choose a point in New Zealand.");RouteEditor.Result.LIMIT->toast("This route has reached 2,000 points.");else->{}}
    }
    /** The tracks around points as a network for dragging (MapLayers.trackGraph): set by the activity. */
    internal var trackGraph:(List<Coordinate>,Coordinate,(TrackFollow.Graph?)->Unit)->Unit={_,_,done->done(null)}
    // Dragging a waypoint along the tracks: the network around it and its
    // neighbours is read once when the drag starts; each move then slides the
    // point along the track within a finger's width and re-routes the pieces
    // either side (off the track beyond that: straight), on a background thread,
    // the latest move only.
    private val dragWork=Executors.newSingleThreadExecutor()
    private var dragGraph:TrackFollow.Graph?=null;private var dragToken=0;private var dragMoves=0
    @Volatile private var dragLatest=0
    private var dragAt:Coordinate?=null
    private fun startDrag(){
        val token=++dragToken;dragGraph=null;dragAt=null
        val (prev,next)=controller.dragNeighbours()?:return
        val state=controller.state;val here=state.points.getOrNull(state.selected)?:return
        trackGraph(listOfNotNull(prev,here,next),here){g->if(token==dragToken&&controller.state.dragging){dragGraph=g;dragAt?.let{dragTo(it)}}}
    }
    private fun dragTo(p:Coordinate){
        dragAt=p
        val graph=dragGraph?:run{controller.previewDrag(p);return}
        val (prev,next)=controller.dragNeighbours()?:return
        val reach=reach(p);val token=dragToken;val move=++dragMoves;dragLatest=move
        dragWork.execute{
            if(dragLatest!=move)return@execute
            val d=runCatching{TrackFollow.drag(graph,prev,p,next,reach)}.getOrNull()?:return@execute
            main.post{if(token==dragToken&&dragLatest==move&&controller.state.dragging)controller.previewReroute(d.before,d.after)}
        }
    }
    private fun endDrag(done:Boolean){
        val graph=dragGraph;val p=dragAt;dragToken++;dragLatest=++dragMoves;dragGraph=null;dragAt=null
        if(!done){controller.cancelDrag();return}
        // The final place, worked out now (a move still on its way would be dropped).
        if(graph!=null&&p!=null)controller.dragNeighbours()?.let{(prev,next)->
            runCatching{TrackFollow.drag(graph,prev,p,next,reach(p))}.getOrNull()?.let{controller.previewReroute(it.before,it.after)}}
        controller.finishDrag()
    }
    /** The way along the tracks (MapLayers.followTracks): set by the activity. */
    var trackWay:(Coordinate,Coordinate,Double,(List<Coordinate>?)->Unit)->Unit={_,_,_,done->done(null)}
    /** Taps waiting to be added, in order: each tap close to a track is reached
     * from the route's last point along the tracks (point to point, ending on
     * the track); any other tap is a straight line, as before. */
    private class Tap(val at:Coordinate,val reach:Double,val hut:Boolean)
    private val taps=ArrayDeque<Tap>()
    /** The hut (name, place) whose dot or name is under a tap: set by the activity. */
    var hutAt:(Double,Double)->Pair<String,Coordinate>? = {_,_->null}
    private var following=false;private var followToken=0
    /** True while the way to a tap is being found (shown on the drawing note). */
    var onFollowing:(Boolean)->Unit={}
    /** How close (metres) a tap must be to a track to follow it: a finger's
     * width on screen at the current zoom, 10 to 150 m. */
    private fun reach(at:Coordinate):Double{
        val metresPerDp=40_075_016.686*cos(Math.toRadians(at.latitude))/(512.0*2.0.pow(terrain.cameraPose.zoom))
        return (FOLLOW_DP*metresPerDp).coerceIn(10.0,150.0)
    }
    /** [hut]: [to] is a hut's place: reached along the tracks to the track
     * nearest it (within [HUT_REACH_METERS]), then to the hut itself. */
    private fun follow(to:Coordinate,hut:Boolean=false){taps.addLast(Tap(to,if(hut)HUT_REACH_METERS else reach(to),hut));nextTap()}
    private fun nextTap(){
        if(following||closed)return
        val tap=taps.removeFirstOrNull()?:return;val to=tap.at;val reach=tap.reach
        val state=controller.state
        if(!state.drawing){taps.clear();return}
        if(state.points.isEmpty()){report(controller.append(to));nextTap();return}
        val from=state.points.last();val epoch=state.revision;val token=++followToken
        following=true;onFollowing(true)
        fun finish(way:List<Coordinate>?){
            if(token!=followToken||!following)return
            following=false;onFollowing(false)
            val now=controller.state
            if(closed||!now.drawing||now.revision!=epoch){taps.clear();return}
            val path=if(way!=null&&way.size>=2)(if(tap.hut)way+to else way)else null
            report(if(path!=null)controller.appendPath(path)else controller.append(to))
            nextTap()
        }
        trackWay(from,to,reach){finish(it)}
        // The map's tracks not to hand at all (no connection): a straight line.
        // Long legs read many tiles; they used to be cut off after 3 s.
        main.postDelayed({finish(null)},FOLLOW_WAIT_MILLIS)
    }
    private fun nearestSegment(x:Double,y:Double):Int {
        val values=terrain.projectedWaypoints();var best=(12*terrain.pixelScale).pow(2);var found=-1
        for(i in 0 until values.size/3-1){
            if(values[i*3+2]==0f||values[(i+1)*3+2]==0f)continue
            val ax=values[i*3].toDouble();val ay=values[i*3+1].toDouble();val dx=values[(i+1)*3]-ax;val dy=values[(i+1)*3+1]-ay
            val length=dx*dx+dy*dy;if(length==0.0)continue
            val t=((x-ax)*dx+(y-ay)*dy)/length
            if(t<=0||t>=1)continue
            val d=(x-ax-dx*t).pow(2)+(y-ay-dy*t).pow(2);if(d<best){best=d;found=i}
        };return found
    }
    private fun syncRoutes(){
        val state=controller.state
        val paths=ArrayList<Triple<List<Coordinate>,Int,Int>>()
        paths.add(Triple(state.points,if(isRecording(state.id))FieldUi.RECORD_LINE else Color.rgb(232,121,68),state.selected))
        for(key in state.opened)if(key!=state.id){
            val points=passive[key]
            if(points!=null)paths.add(Triple(points,if(isRecording(key))Color.argb(230,190,78,66)else Color.argb(230,81,137,153),-1))
            else if(loading.add(key))controller.loadOther(key){route->loading.remove(key);if(!closed&&route!=null&&key in controller.state.opened){passive[key]=route.points;syncRoutes();if(fitOpenedPending)fitOpened()}}
        }
        // The map draws at most 2,000 points a line (a longer one is refused, and
        // with it every line): long walks are simplified for drawing only.
        trackLine?.let{paths.add(Triple(DocTracks.simplify(it),if(trackPart!=null)trackDim else trackColor,-1))}
        trackPart?.let{paths.add(Triple(DocTracks.simplify(it),trackColor,-1))}
        // Compare's lines: all of them highlighted while its page is up (as a tapped track).
        for(l in compareLines)paths.add(Triple(DocTracks.simplify(l),trackColor,-1))
        paths.addAll(extraPaths)
        val gradient=gradient()
        if(paths!=lastPaths||state.shape!=lastShape||gradient!==lastPainted){lastPaths=paths;lastShape=state.shape;lastPainted=gradient;terrain.routes(paths,state.shape,gradient);onGradient(gradient!=null)}
    }
    /** [points] highlighted; [part] (a section of it) brighter, the rest dimmed. */
    fun highlightTrack(points:List<Coordinate>?,part:List<Coordinate>?=null){
        val p=part?.takeIf{it.size>=2};if(trackLine==points&&trackPart==p)return
        trackLine=points?.takeIf{it.size>=2};trackPart=p;syncRoutes()}
    /** Every compared line highlighted (empty: none), while Compare is up. */
    fun highlightCompare(lines:List<List<Coordinate>>){val l=lines.filter{it.size>=2};if(l==compareLines)return;compareLines=l;syncRoutes()}
    /** Sizes the map for the route sheet again (after the track sheet closes). */
    fun relayout()=sheet.refresh()
    fun showRoutes(){
        if(drawer!=null){dismissDrawer();return}
        val overlay=FrameLayout(activity);overlay.addView(View(activity).apply{setBackgroundColor(Color.argb(40,16,40,35));setOnClickListener{dismissDrawer()}},FrameLayout.LayoutParams(-1,-1).apply{topMargin=-terrain.topExtra})
        overlay.clipChildren=false
        // Compact floating card, as Capacitor's mobile sidebar.
        val sidebar=NativeUi.column(activity).apply{setPadding(dp(14),dp(4),dp(14),dp(10));background=NativeUi.background(activity,NativeUi.paper,14,true);elevation=dp(12).toFloat();isClickable=true;clipToOutline=true}
        // Capacitor "Saved routes" sidebar.
        // Search (places, huts, tracks) above the saved routes, with the close button.
        val top=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(8),0,dp(2))}
        val field=EditText(activity).apply{
            hint="Search places, huts, tracks";textSize=14f;setSingleLine();imeOptions=android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH
            setTextColor(NativeUi.ink);setHintTextColor(NativeUi.hint);setPadding(dp(12),0,dp(34),0)
            background=NativeUi.background(activity,NativeUi.chip,10,true);contentDescription="Search places, huts and tracks"
            setText(searchQuery);setOnEditorActionListener{_,_,_->hideKeyboard();true}
            addTextChangedListener(object:android.text.TextWatcher{
                override fun beforeTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
                override fun onTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
                override fun afterTextChanged(t:android.text.Editable?){searchQuery=t?.toString().orEmpty();main.removeCallbacks(searchRun);main.postDelayed(searchRun,120)}
            })
        }
        // A small ✕ inside the field clears the search (shown only while it has text).
        val clear=TextView(activity).apply{text="✕";textSize=13f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);contentDescription="Clear search"
            background=NativeUi.pressable(activity,null);isClickable=true;visibility=if(searchQuery.isEmpty())View.GONE else View.VISIBLE
            setOnClickListener{field.setText("");field.requestFocus()}}
        field.addTextChangedListener(object:android.text.TextWatcher{
            override fun beforeTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
            override fun onTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
            override fun afterTextChanged(t:android.text.Editable?){clear.visibility=if(t.isNullOrEmpty())View.GONE else View.VISIBLE}
        })
        val fieldBox=FrameLayout(activity).apply{addView(field,FrameLayout.LayoutParams(-1,-1));addView(clear,FrameLayout.LayoutParams(dp(32),dp(32),Gravity.END or Gravity.CENTER_VERTICAL).apply{marginEnd=dp(4)})}
        top.addView(fieldBox,LinearLayout.LayoutParams(0,dp(40),1f))
        top.addView(TextView(activity).apply{text="✕";textSize=18f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);contentDescription="Close saved routes";background=NativeUi.pressable(activity,null);isClickable=true;setOnClickListener{hideKeyboard();dismissDrawer()}},LinearLayout.LayoutParams(dp(40),dp(40)).apply{marginStart=dp(4)});sidebar.addView(top)
        // Create new, above the tabs: a small menu of everything to make (route, track, waypoint,
        // offline map, Import GPX, measure).
        val createButton=button("＋  Create new"){}.apply{textSize=13f}
        createButton.setOnClickListener{onCreateNew(createButton)}
        val buttons=LinearLayout(activity).apply{addView(createButton,LinearLayout.LayoutParams(0,dp(38),1f))}
        sidebar.addView(buttons,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8)});routesButtons=buttons
        // Two tabs: Routes and Offline maps (⚠ on it while a download is unfinished). The
        // sidebar opens on the tab used last.
        val tabs=LinearLayout(activity).apply{background=NativeUi.background(activity,NativeUi.chip,11);setPadding(dp(3),dp(3),dp(3),dp(3))}
        val routesTabView=TextView(activity).apply{text="Routes"};val offlineTabView=TextView(activity)
        for(v in listOf(routesTabView,offlineTabView)){v.textSize=13f;v.gravity=Gravity.CENTER;v.isClickable=true;tabs.addView(v,LinearLayout.LayoutParams(0,dp(34),1f))}
        sidebar.addView(tabs,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8);bottomMargin=dp(6)})
        unfinishedView=offlineTabView
        // Combine with…: a dark strip naming the first route, and Cancel; tap a route below to join it.
        val banner=TextView(activity).apply{textSize=13.5f;setTextColor(NativeUi.onInk);setTypeface(null,android.graphics.Typeface.BOLD);maxLines=2}
        val bannerRow=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(12),dp(6),dp(4),dp(6));background=NativeUi.background(activity,NativeUi.ink,10);visibility=View.GONE
            addView(banner,LinearLayout.LayoutParams(0,-2,1f))
            addView(TextView(activity).apply{text="Cancel";textSize=13.5f;setTextColor(NativeUi.onInk);alpha=.8f;gravity=Gravity.CENTER;setPadding(dp(10),0,dp(10),0);isClickable=true;background=NativeUi.pressable(activity,null)
                setOnClickListener{combineFrom=null;drawerStamp=null;renderDrawer()}},LinearLayout.LayoutParams(-2,dp(36)))}
        sidebar.addView(bannerRow,LinearLayout.LayoutParams(-1,-2));combineBanner=banner
        drawerList=NativeUi.column(activity)
        val results=NativeUi.column(activity).apply{visibility=View.GONE};searchResults=results
        val regions=NativeUi.column(activity)
        // Waypoints under the saved routes (Routes tab).
        val waypointBox=NativeUi.column(activity)
        // No saved routes: what goes here, and a button to start one.
        val empty=NativeUi.emptyState(activity,NativeUi.EmptyIcon.Kind.ROUTE,"No saved routes yet","Plan a route by tapping points on the map, or import a GPX file. Saved routes show here.","Plan a route"){newRoute()}.apply{visibility=View.GONE};routesEmpty=empty
        sidebar.addView(ScrollView(activity).apply{addView(NativeUi.column(activity).apply{addView(results);addView(drawerList);addView(empty);addView(waypointBox);addView(regions)})},LinearLayout.LayoutParams(-1,0,1f))
        savedWaypoints(waypointBox){dismissDrawer()}
        savedRegions(regions){dismissDrawer()}
        val list=drawerList!!
        applyTab={
            val offline=preferences.getBoolean("offlineTab",false)
            for((v,on)in listOf(routesTabView to !offline,offlineTabView to offline)){v.isSelected=on;v.setTextColor(if(on)NativeUi.onInk else NativeUi.ink);v.setTypeface(null,if(on)android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                v.background=if(on)NativeUi.background(activity,NativeUi.ink,8) else NativeUi.pressable(activity,null)}
            list.visibility=if(offline)View.GONE else View.VISIBLE;waypointBox.visibility=list.visibility
            regions.visibility=if(offline)View.VISIBLE else View.GONE
            showRoutesEmpty()
            showUnfinished()
        }
        routesTabView.setOnClickListener{preferences.edit().putBoolean("offlineTab",false).apply();applyTab()}
        offlineTabView.setOnClickListener{preferences.edit().putBoolean("offlineTab",true).apply();applyTab()}
        applyTab()
        routesContent=listOf(buttons,tabs,list,empty,regions)
        loadSearch()
        overlay.addView(sidebar,FrameLayout.LayoutParams(minOf(dp(300),activity.resources.displayMetrics.widthPixels-dp(64)),-1,Gravity.START).apply{setMargins(dp(10),dp(10),0,dp(10))})
        // Above any bottom bar (they are raised 12 dp), as the layers panel: the menu
        // and its shade open in front of the route bar and summaries.
        overlay.elevation=dp(30).toFloat()
        root.addView(overlay,FrameLayout.LayoutParams(-1,-1));drawer=overlay;drawerStamp=null;renderDrawer();if(searchQuery.isNotBlank())runSearch()
    }
    private fun renderDrawer(){
        val list=drawerList?:return;val state=controller.state
        val from=combineFrom?.takeIf{f->state.records.any{it.id==f}};if(from==null)combineFrom=null
        val stamp=listOf(state.records,state.id,state.opened,from)
        if(stamp==drawerStamp)return;drawerStamp=stamp
        if(list.childCount==0)NativeUi.space(list,4)
        val ids=state.records.map{it.id}.toSet()
        for(id in drawerCards.keys.toList())if(id !in ids){list.removeView(drawerCards.remove(id)!!.view)}
        updatingCards=true
        for((index,row)in state.records.withIndex()){
            val card=drawerCards.getOrPut(row.id){
                // A route: its preview, name and length; tap to open it, ⋯ for the rest.
                val view=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(9),0,dp(9));isClickable=true;background=NativeUi.pressable(activity,null)
                    setOnClickListener{val first=combineFrom
                        if(first!=null){combineFrom=null;dismissDrawer();combiningPending=true;controller.combine(listOf(first to false,row.id to false))}
                        else{fitOpenedPending=true;controller.open(row.id);dismissDrawer()}}}
                val thumb=RouteThumbnailView(activity).apply{importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO;background=NativeUi.background(activity,NativeUi.chip,8,true)}
                view.addView(thumb,LinearLayout.LayoutParams(dp(50),dp(42)))
                val details=NativeUi.column(activity)
                val name=NativeUi.text(activity,"",13.5f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END};details.addView(name)
                val summary=NativeUi.text(activity,"",11.5f).apply{setTextColor(NativeUi.detail)};details.addView(summary)
                view.addView(details,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(10)})
                val pill=TextView(activity).apply{text="Open";textSize=11f;setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.orange);setPadding(dp(8),dp(2),dp(8),dp(2))
                    background=NativeUi.background(activity,(NativeUi.orange and 0x00ffffff) or (0x1a shl 24),9)}
                view.addView(pill,LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(6)})
                val more=TextView(activity).apply{text="⋯";textSize=19f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);isClickable=true;background=NativeUi.pressable(activity,null);contentDescription="More for ${row.name}"}
                more.setOnClickListener{routeMenu(more,row.id)}
                view.addView(more,LinearLayout.LayoutParams(dp(36),dp(36)))
                val wrap=NativeUi.column(activity);wrap.addView(view);wrap.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
                Card(wrap,name,thumb,summary,pill,more)
            }
            if(list.getChildAt(index+1)!==card.view){(card.view.parent as? LinearLayout)?.removeView(card.view);list.addView(card.view,index+1)}
            if(card.name.text.toString()!=row.name)card.name.text=row.name
            val summaryText="${formatDistance(row.lengthMeters)} · opened ${NativeUi.ago(row.updatedMillis)}";if(card.summary.text.toString()!=summaryText)card.summary.text=summaryText
            card.pill.visibility=if(from==null&&(row.id in state.opened||state.id==row.id))View.VISIBLE else View.GONE
            // Picking a route to combine with: the first one is left out, and no ⋯.
            card.view.visibility=if(row.id==from)View.GONE else View.VISIBLE;card.more.visibility=if(from==null)View.VISIBLE else View.GONE
            card.view.getChildAt(0).contentDescription="${row.name}, $summaryText. Opens the route."
            card.thumb.tint=if(isRecording(row.id))FieldUi.RECORD_LINE else RouteThumbnailView.RUST
            passive[row.id]?.let{card.thumb.data(it)}?:run{if(loading.add(row.id))controller.loadOther(row.id){route->
                loading.remove(row.id);if(!closed&&route!=null){val points=if(controller.state.id==row.id)controller.state.points else route.points;passive[row.id]=points;drawerCards[row.id]?.thumb?.data(points);syncRoutes();if(fitOpenedPending)fitOpened()}
            }}
        }
        updatingCards=false
        combineBanner?.let{b->val first=state.records.firstOrNull{it.id==from}
            (b.parent as? View)?.visibility=if(first!=null)View.VISIBLE else View.GONE
            if(first!=null)b.text="Combine ${first.name} with…"}
        routesButtons?.visibility=if(from!=null)View.GONE else View.VISIBLE
        showRoutesEmpty()
    }
    private var routesEmpty:View?=null
    /** The empty Routes tab's note: on that tab, not searching, with no saved routes. */
    private fun showRoutesEmpty(){
        val v=if(searchQuery.isBlank()&&!preferences.getBoolean("offlineTab",false)&&controller.state.records.isEmpty())View.VISIBLE else View.GONE
        routesEmpty?.let{if(it.visibility!=v)it.visibility=v}
    }
    /** A route's ⋯: Close (when open), Rename, Combine with…, Export GPX and Delete. */
    private fun routeMenu(anchor:View,id:String){
        val row=controller.state.records.firstOrNull{it.id==id}?:return
        val open=id in controller.state.opened||controller.state.id==id
        Popups.menu(anchor,listOfNotNull(
            if(open)Popups.Item("Close"){controller.closeOther(id)} else null,
            Popups.Item("Rename"){renameRoute(row)},Popups.Item("Combine with…"){combineWith(row)},Popups.Item("Export GPX"){exportRoute(id)},
            Popups.Item("Delete",danger=true){deleteRoute(row)}))
    }
    /** Combine with…: the other routes; the chosen one joins this one's end. */
    private fun combineWith(row:RouteSummary){
        val others=controller.state.records.filter{it.id!=row.id}
        if(others.isEmpty()){toast("No other routes to combine with.");return}
        // The sidebar's own list picks the second route (on the Routes tab).
        combineFrom=row.id;preferences.edit().putBoolean("offlineTab",false).apply();applyTab();drawerStamp=null;renderDrawer()
    }
    /** Export GPX for any saved route (the open one as it stands). */
    private fun exportRoute(id:String){
        if(controller.state.id==id){exportGpx();return}
        controller.loadOther(id){route->
            if(route==null||route.points.size<2){toast("This route could not be exported.");return@loadOther}
            export=Triple(id,route.summary.name,route.points.toList())
            activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply{type="application/gpx+xml";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_TITLE,GpxCodec.exportName(route.summary.name))},4102)
        }
    }
    private fun renameRoute(route:RouteSummary)=Popups.input(activity,"Rename route",route.name,80){name->try{controller.rename(route.id,name)}catch(e:Exception){toast(e.message?:"Invalid name")}}
    private fun deleteRoute(route:RouteSummary)=Popups.confirm(activity,"Delete ${route.name}?","Delete",danger=true){controller.delete(route.id)}
    fun importGpx(){activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply{type="*/*";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_MIME_TYPES,arrayOf("application/gpx+xml","application/xml","text/xml","application/octet-stream"))},4101)}
    private fun shareGpx(){
        val state=controller.state;if(state.points.size<2){toast("Add at least two waypoints first.");return}
        val id=state.id;val name=state.name;val points=state.points.toList()
        files.execute{try{
            val folder=java.io.File(activity.cacheDir,"route-share").apply{mkdirs()}
            folder.listFiles()?.filter{it.name.matches(Regex("[a-f0-9-]{36}\\.gpx"))}?.sortedByDescending{it.lastModified()}?.drop(19)?.forEach{it.delete()}
            val file=java.io.File(folder,java.util.UUID.randomUUID().toString()+".gpx");file.writeBytes(TrackLog.gpxOf(activity,id,name,points))
            val uri=android.net.Uri.Builder().scheme("content").authority(activity.packageName+".routes").appendPath("gpx").appendPath(file.name).appendQueryParameter("name",GpxCodec.exportName(name)).build()
            main.post{if(!closed)runCatching{activity.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply{type="application/gpx+xml";putExtra(Intent.EXTRA_STREAM,uri);clipData=android.content.ClipData.newRawUri("GPX route",uri);addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)},"Share GPX"))}.onFailure{toast("No app is available to share GPX. Use Export GPX to save it.")}}
        }catch(_:Exception){main.post{if(!closed)toast("GPX could not be prepared for sharing.")}}}
    }
    private fun exportGpx(){
        val state=controller.state;if(state.points.size<2){toast("Add at least two waypoints first.");return}
        export=Triple(state.id,state.name,state.points.toList())
        activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply{type="application/gpx+xml";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_TITLE,GpxCodec.exportName(state.name))},4102)
    }
    fun result(request:Int,result:Int,data:Intent?){
        if(request !in 4101..4102||result!=Activity.RESULT_OK)return
        val uri=data?.data?:return;val snapshot=export
        files.execute{try{
            if(request==4101){
                val name=activity.contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)?.use{if(it.moveToFirst())it.getString(0)else"route.gpx"}?:"route.gpx"
                val route=activity.contentResolver.openInputStream(uri)?.use{GpxCodec.decode(it,name)}?:error("GPX could not be opened")
                main.post{if(!closed)controller.import(route)}
            }else if(snapshot!=null){activity.contentResolver.openOutputStream(uri,"wt")?.use{it.write(TrackLog.gpxOf(activity,snapshot.first,snapshot.second,snapshot.third))}?:error("GPX could not be saved");main.post{toast("GPX saved")}}
        }catch(e:Exception){main.post{if(!closed)toast(e.message?:"File operation failed")}}}
    }
    /** Closes the route bar (the route stays saved; the routes drawer opens it again). */
    /** Closes the route; its saved id (to come back to with [reopen]), or null. */
    fun closeRoute():String?{parked=false;val key=controller.state.id;val level=if(sheet.expanded())2 else 1
        if(controller.state.drawing)controller.drawing(false);if(controller.state.id!=null||controller.state.points.isNotEmpty())controller.unload()
        if(key!=null)reopenLevel=level;return key}
    private var reopenLevel=2
    /** Back to a route closed by [closeRoute] (a track, hut or waypoint tapped over it). */
    fun reopen(key:String){if(!controller.state.records.any{it.id==key})return;restoreId=key;controller.open(key);val level=reopenLevel;main.post{sheet.settle(level)}}
    /** The route stays loaded and drawn with its sheet put away (a waypoint being placed). */
    private var parked=false;private var parkedLevel=2
    private fun park(){if(parked)return;parkedLevel=if(sheet.expanded())2 else 1;if(controller.state.drawing)controller.drawing(false);parked=true;sheet.show(false)}
    private fun unpark(){if(!parked)return;parked=false;if(routeSheetOpen){val level=parkedLevel;sheet.show(true);main.post{sheet.settle(level)}}}
    /** A track or hut opened over the route: the route stays open and drawn, its sheet put
     * away until [returnToRoute] (the track's × or Back). False when no route is open. */
    fun parkRoute():Boolean{if(!routeSheetOpen)return false;park();return true}
    fun returnToRoute()=unpark()
    /** Other routes are open (drawn blue). */
    val hasOtherRoutes get()=controller.state.let{s->s.opened.any{it!=s.id}}
    /** The open route (blue) whose line is within a finger of [p], other than the one shown. */
    fun otherRouteAt(p:Coordinate):String?{
        val state=controller.state
        val reach=reach(p)
        return state.opened.filter{it!=state.id}.mapNotNull{key->passive[key]?.takeIf{it.size>=2}?.let{key to DocTracks.distanceTo(it,p)}}
            .filter{it.second<=reach}.minByOrNull{it.second}?.first
    }
    /** Makes an open (blue) route the one shown, the map left where it is. */
    fun switchTo(key:String){parked=false;if(controller.state.drawing)controller.drawing(false);restoreId=key;controller.open(key)}
    fun back():Boolean{if(dismissDrawer())return true;if(sheet.lower())return true;if(controller.state.drawing){controller.drawing(false);return true};if(controller.state.id!=null||controller.state.points.isNotEmpty()){controller.unload();return true};return false}
    fun pause(){controller.cancelDrag();controller.flush();loader.cancelProfile();profileDirty=true}
    fun resume(){if(profileDirty)controller.drawing(controller.state.drawing)}
    override fun close(){closed=true;dragWork.shutdownNow();main.removeCallbacks(settle);loader.cancelProfile();controller.close();files.shutdown()}
    private fun formatDistance(m:Double)=if(m>=1000)String.format(java.util.Locale.ROOT,"%.2f km",m/1000)else"${m.roundToInt()} m"
    private companion object{
        val SAVED_GREEN=android.graphics.Color.rgb(46,139,78)
        /** A tap within this distance (dp on screen) of a track follows it. */
        const val FOLLOW_DP=22.0
        /** Longest wait for the map's tracks before a tap is drawn straight. */
        const val FOLLOW_WAIT_MILLIS=20_000L
        /** A hut this close to a track is reached along it. */
        const val HUT_REACH_METERS=200.0
    }
}
