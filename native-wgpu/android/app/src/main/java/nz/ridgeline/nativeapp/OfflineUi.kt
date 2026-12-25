package nz.ridgeline.nativeapp
import android.app.Activity
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*
import kotlin.math.*

class OfflineUi(private val activity:Activity,private val root:FrameLayout,private val terrain:TerrainView,private val loader:TileLoader,attachLauncher:Boolean=true){
    private var downloading=false
    private var attaching=false
    private val attachRequest=4301
    private fun addImagery(){
        if(attaching){Popups.toast(activity,"Imagery attachment is still being checked.",false);return}
        val intent=android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply{
            addCategory(android.content.Intent.CATEGORY_OPENABLE);type="*/*"
            putExtra(android.content.Intent.EXTRA_MIME_TYPES,arrayOf("application/zip","application/x-zip-compressed","application/octet-stream"))
            putExtra(android.content.Intent.EXTRA_ALLOW_MULTIPLE,true)
            addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or android.content.Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        runCatching{activity.startActivityForResult(intent,attachRequest)}.onFailure{Popups.toast(activity,"No file picker is available.",true)}
    }
    fun result(request:Int,result:Int,data:android.content.Intent?){
        pdfResult(request,result,data)
        if(request!=attachRequest||result!=Activity.RESULT_OK||data==null)return
        val uris=if(data.clipData!=null)(0 until data.clipData!!.itemCount).map{data.clipData!!.getItemAt(it).uri}else listOfNotNull(data.data)
        val selected=uris.distinct().take(loader.overviews.total);if(selected.isEmpty())return
        attaching=true
        val dialog=Popups.dialog(activity,"Add imagery","",buttons=emptyList(),cancelable=false);val progress=dialog.message;progress.visibility=View.VISIBLE
        var complete=0;val errors=ArrayList<String>()
        fun next(){
            if(complete==selected.size){attaching=false;dialog.dismiss();Popups.toast(activity,if(errors.isEmpty())"Imagery attached · ${loader.overviews.list().size}/${loader.overviews.total} packs"else errors.distinct().joinToString("\n"),true);startRegion();return}
            progress.text="Checking ZIP ${complete+1}/${selected.size}…\nOriginal files stay at their selected location."
            val uri=selected[complete]
            try{activity.contentResolver.takePersistableUriPermission(uri,android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)}catch(_:SecurityException){errors.add("Choose ZIPs stored in Files or Downloads so Ridgeline can retain access.");complete++;next();return}
            loader.attachOverview(uri){error->
                if(error!=null){errors.add(error);if(loader.overviews.list().none{it.uri==uri.toString()})runCatching{activity.contentResolver.releasePersistableUriPermission(uri,android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)}}
                complete++;next()
            }
        };next()
    }
    private fun dp(value:Int)=(value*activity.resources.displayMetrics.density+.5f).toInt()
    private fun button(label:String,action:()->Unit)=Button(activity).apply{text=label;textSize=12f;setOnClickListener{action()}}
    init{if(attachLauncher)root.addView(button("Offline maps"){startRegion()},FrameLayout.LayoutParams(-2,dp(48),Gravity.TOP or Gravity.START).apply{leftMargin=dp(12);topMargin=dp(114)})}
    /** Live loading diagnostics (copyable). */
    fun diagnostics(){
        val snapshot=TextView(activity).apply{setPadding(dp(16),dp(12),dp(16),dp(12));setTextIsSelectable(true)}
        val loading=Popups.dialog(activity,"Loading diagnostics",view=snapshot,scroll=true,buttons=listOf(Popups.Button("Copy"){
            activity.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("Razorback Maps loading",snapshot.text))},Popups.Button("Close")))
        fun refresh(){if(loading.dialog.isShowing){snapshot.text=loader.loadingDiagnostics();snapshot.postDelayed({refresh()},1000)}}
        refresh()
    }
    /** GPU texture mode picker; [changed] runs after a choice. */
    fun gpuTextures(changed:()->Unit){
        Popups.choose(activity,"GPU textures",listOf("Automatic","Compatibility","Texture arrays"),loader.textureBackend.coerceIn(0,2)){mode->loader.textureBackend(mode);changed()}
    }

    // ---- Offline: one bottom bar with two tabs. "Paint": paint the detail
    // you want onto the 2D or 3D map (one finger paints, two move it).
    // "Topo map": a page-shaped frame for NZ Topo regions and PDFs. ----
    /** Opened route and saved routes, for painting along a route. */
    var routes:RouteController?=null
    private var frame:RegionFrame?=null
    private var bar:View?=null
    private var pageSize="A4";private var landscape=false
    private var progressText=""
    private val pageNames=RegionFrame.PAPER.keys.toList()+CUSTOM
    private val prefs=activity.getSharedPreferences("offline-paint",0)
    // The Paint tab's Maps row: what a painted area saves (PaintMaps). Until the user picks, it
    // follows the map on show; picking NZ Topo alone switches the map to it, and closing the page
    // brings back the map there was.
    private var paintChoice:List<MapSettings.Base>?=null
    /** The map before the Paint tab switched it, and what it switched it to. */
    private var paintSwitch:Pair<MapSettings.Base,MapSettings.Base>?=null
    private fun paintMaps():List<MapSettings.Base> =editing?.maps?:paintChoice?:PaintMaps.following(loader.mapSettings.state.base,prefs.getBoolean("paintTopo",true))
    /** The base map a painted download is saved as (an old satellite region stays one). */
    private fun paintBase(maps:List<MapSettings.Base> =paintMaps())=if(MapSettings.Base.LINZ !in maps)MapSettings.Base.TOPO
        else editing?.base?.takeIf{it!=MapSettings.Base.TOPO}?:MapSettings.Base.LINZ
    /** Names, tracks and huts are saved with the photos, unless the region being edited has none. */
    private val paintLabels get()=editing?.let{it.base==MapSettings.Base.TOPO||it.overlays}?:true
    private fun showPaintMap(base:MapSettings.Base){
        val now=loader.mapSettings.state.base;if(now==base)return
        paintSwitch=(paintSwitch?.takeIf{it.second==now}?.first?:now) to base
        loader.mapSettings.change{it.copy(base=base)}
    }
    private fun pickPaintMaps(maps:List<MapSettings.Base>){
        val before=paintMaps();val e=editing
        if(e!=null)e.maps=maps else{paintChoice=maps
            if(MapSettings.Base.LINZ in maps)prefs.edit().putBoolean("paintTopo",MapSettings.Base.TOPO in maps).apply()}
        showPaintMap(PaintMaps.show(loader.mapSettings.state.base,before,maps))
        refreshPaintMaps()
    }
    private var paintMapsShown:List<MapSettings.Base>?=null
    /** Keeps the Maps row and the size with the maps chosen (the map can also be changed in Layers). */
    private fun refreshPaintMaps(){
        val now=loader.mapSettings.state.base
        // A new painting saves the map it is painted on: one put on in Layers joins those picked.
        if(editing==null&&draftId==null)paintChoice?.let{paintChoice=PaintMaps.with(it,now)}
        val maps=paintMaps();PaintMaps.name(maps).let{n->paintMapsValue?.apply{if(text.toString()!=n){text=n;(parent as? View)?.contentDescription="Maps to download: $n"}}}
        if(maps!=paintMapsShown){paintMapsShown=maps;if(!area.isEmpty())scheduleEstimate()}
    }
    /** The Paint tab is done with: its choice is forgotten and the map is as it was before it. */
    private fun paintMapBack(){
        val s=paintSwitch;paintSwitch=null;paintChoice=null
        if(s!=null&&loader.mapSettings.state.base==s.second)loader.mapSettings.change{it.copy(base=s.first)}
    }
    /** What is painted and the maps it saves, to tell whether an opened painting was changed. */
    private fun paintState()=area.encode()+"|"+PaintMaps.encode(paintMaps())
    private var regionName=""
    /** A saved region open for editing on the Paint tab: Save changes downloads the new area
     * as that region (what is already on the phone is reused) and then replaces it. */
    private class Editing(val id:String,val name:String,val base:MapSettings.Base,val overlays:Boolean,val draft:Map<Int,Int>){
        /** The maps it saves, as it was saved until changed. */
        var maps:List<MapSettings.Base> = emptyList()
        /** A rectangular region: it opens on the Region tab with its own bounds, detail
         * and labels (the Region tab's own choices come back when the edit ends). */
        var rect:TileLoader.Bounds?=null
        var zoomBefore=0;var labelsBefore=true
    }
    private var editing:Editing?=null
    private var topoTab=false
    private fun row(vararg views:View)=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;views.forEachIndexed{i,v->addView(v,LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(8)})}}
    private fun toggle(label:String,body:View):TextView{
        val header=TextView(activity).apply{text="$label ▸";textSize=13f;setTextColor(NativeUi.ink);setPadding(0,dp(8),0,dp(6));isClickable=true;background=NativeUi.pressable(activity,null)}
        body.visibility=View.GONE
        header.setOnClickListener{val open=body.visibility!=View.VISIBLE;body.visibility=if(open)View.VISIBLE else View.GONE;header.text=(if(open)"$label ▾" else "$label ▸")}
        return header
    }
    private fun bold(text:String)=NativeUi.text(activity,text,13f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setPadding(0,dp(8),0,dp(2))}
    private fun km(v:Double)=if(v<10)String.format(java.util.Locale.ROOT,"%.1f",v)else String.format(java.util.Locale.ROOT,"%.0f",v)
    /** Width and height of [b] in kilometres (at its middle latitude). */
    private fun extentKm(b:TileLoader.Bounds):Pair<Double,Double>{
        val lat=Math.toRadians((b.south+b.north)/2)
        return (b.east-b.west)*111.32*cos(lat) to (b.north-b.south)*110.57
    }
    /** Back closes the offline bar. */
    fun back():Boolean{if(bar==null)return false;if(bar===regionBar)closeRegion() else{closeBar();discardDraft()};return true}
    /** The Paint and Region page's bar (null when another page shows). */
    private var regionBar:View?=null
    /** Closing the Paint and Region page: with a painting not yet downloaded or saved, asks first. */
    private fun closeRegion(){
        // Nothing painted, or a draft or saved painting left as it was opened: closes without asking.
        if(area.isEmpty()||(unchanged!=null&&paintState()==unchanged)){closeBar();discardDraft();return}
        val e=editing
        if(e!=null)Popups.dialog(activity,"Discard your changes?","Your changes to ${e.name} have not been saved.",buttons=listOf(
            Popups.Button("Keep editing"),Popups.Button("Discard",Popups.Kind.DANGER){closeBar();discardDraft()}))
        else Popups.dialog(activity,"Discard this map?","Your painted area hasn't been downloaded or saved as a draft.",buttons=listOf(
            Popups.Button("Keep editing"),
            Popups.Button("Save draft"){saveDraft(paintName?.text?.toString().orEmpty());closeBar()},
            Popups.Button("Discard",Popups.Kind.DANGER){closeBar();discardDraft()}))
    }
    /** How to open the page shown now again, as it is (set by each page). */
    private var reopen:(()->Unit)?=null
    /** A page put away for a track, waypoint or route tapped over it, and how to bring it back. */
    private var parked:(()->Unit)?=null
    private var reopening=false
    /** A track, waypoint or route opening over an offline page: the page goes away keeping
     * what was painted (and a region being edited), and the call returned brings it back as
     * it was (that bar's Back). Null when no offline page is open. Any other offline page
     * opening first drops what was kept, as closing the page does. */
    fun detour():(()->Unit)?{
        if(bar==null)return null
        val again=reopen?:run{back();return null}
        // The map is glided back to where it was on the page, as a route or track opening glides.
        val view=terrain.cameraPose
        closeBar(endEdit=false);parked=again
        return {if(parked===again){reopening=true;try{again()}finally{reopening=false;parked=null};root.post{terrain.glideTo(view)}}}
    }
    /** What a page put away kept, dropped (its bar went another way). */
    fun dropParked(){if(parked!=null&&bar==null){parked=null;endEditing();paintMapBack();discardDraft();regionName="";paintName=null}}
    /** Closing the offline page drops what was painted and not downloaded: it does not come
     * back the next time the page opens. */
    private fun discardDraft(){
        root.removeCallbacks(draftRun)
        if(!area.isEmpty())area.replace(emptyMap())
        forgetLines();draftId=null;unchanged=null
        runCatching{draftWriter.execute{prefs.edit().remove("cells").apply()}}
    }

    // ---- Drafts: a painting saved to finish later (Save draft on the Paint tab) ----
    private class Draft(val id:String,val name:String,val cells:String,val saved:Long,/** The maps it is to save (null: a draft from before the choice). */ val maps:List<MapSettings.Base>?)
    private val draftPrefs=activity.getSharedPreferences("offline-drafts",0)
    /** The draft the Paint tab is showing (saved again in its place), or null. */
    private var draftId:String?=null
    /** The painting as a draft or saved region was opened (or last saved as a draft): closing
     * with it unchanged does not ask to discard. Null for a new painting. */
    private var unchanged:String?=null
    private fun drafts():List<Draft> = runCatching{
        val a=org.json.JSONArray(draftPrefs.getString("list","[]"))
        (0 until a.length()).map{val o=a.getJSONObject(it);Draft(o.getString("id"),o.getString("name"),o.getString("cells"),o.getLong("saved"),PaintMaps.decode(o.optString("maps")))}
    }.getOrDefault(emptyList()).sortedByDescending{it.saved}
    private fun storeDrafts(list:List<Draft>){
        val a=org.json.JSONArray()
        for(d in list)a.put(org.json.JSONObject().put("id",d.id).put("name",d.name).put("cells",d.cells).put("saved",d.saved).apply{d.maps?.let{put("maps",PaintMaps.encode(it))}})
        draftPrefs.edit().putString("list",a.toString()).apply()
    }
    /** Keeps what is painted (and its name) as a draft, in the menu under Drafts. */
    private fun saveDraft(name:String){
        if(area.isEmpty()){Popups.toast(activity,"Paint the area you want first.",false);return}
        val all=drafts();val id=draftId?:java.util.UUID.randomUUID().toString()
        val title=name.trim().ifBlank{all.firstOrNull{it.id==id}?.name?:("Draft "+java.text.SimpleDateFormat("d MMM",java.util.Locale.getDefault()).format(java.util.Date()))}
        storeDrafts(listOf(Draft(id,title,area.encode(),System.currentTimeMillis(),paintMaps()))+all.filter{it.id!=id})
        paintChoice=paintMaps();draftId=id;regionName=name.trim();unchanged=paintState()
        Popups.toast(activity,"Draft saved: $title",false)
        refreshRegions()
    }
    /** A draft back on the Paint tab, as it was saved, the map glided over it. */
    private fun openDraft(d:Draft){
        val cells=PaintedArea.decode(d.cells)?:run{Popups.toast(activity,"This draft cannot be opened.",false);return}
        endEditing();closeBar()
        // The painting in place before the page opens (as editing a saved region does), so the
        // map shows it and no "hold to paint" hint covers it.
        area.replace(cells);forgetLines();topoTab=false;regionName=d.name
        paintChoice=d.maps;draftId=d.id;startRegion()
        showBrush();areaChanged(true);unchanged=paintState()
        PaintedArea.boundsOf(cells)?.let{b->terrain.focus(listOf(Coordinate(b.west,b.south),Coordinate(b.east,b.north)),17.0,animate=true,glide=true)}
    }
    private fun draftBase(d:Draft)=d.maps?.first()?:loader.mapSettings.state.base
    private fun dropDraft(id:String){storeDrafts(drafts().filter{it.id!=id});if(draftId==id)draftId=null;refreshRegions()}
    /** A draft in the menu: its painted shape, name and when it was saved; tap to paint on, ⋯ for the rest. */
    private fun draftCard(d:Draft,close:()->Unit):View{
        val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(9),0,dp(9));isClickable=true;background=NativeUi.pressable(activity,null)
            setOnClickListener{close();openDraft(d)};contentDescription="${d.name}, draft"}
        val image=ImageView(activity).apply{scaleType=ImageView.ScaleType.CENTER_CROP;clipToOutline=true;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO;background=NativeUi.background(activity,NativeUi.chip,8,true)}
        // As a saved region's: the map with the painted cells on top.
        PaintedArea.decode(d.cells)?.let{cells->PaintedArea.boundsOf(cells)?.let{b->
            mapThumbnail("draft:${d.id}:${d.saved}",b,draftBase(d),loader.printMaxZoom(draftBase(d)),cells){image.setImageBitmap(it)}}}
        row.addView(image,LinearLayout.LayoutParams(dp(50),dp(42)))
        val details=NativeUi.column(activity)
        details.addView(NativeUi.text(activity,d.name,13.5f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
        details.addView(NativeUi.text(activity,"Draft · saved ${NativeUi.ago(d.saved)}",11.5f).apply{setTextColor(NativeUi.detail)})
        row.addView(details,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(10)})
        row.addView(TextView(activity).apply{text="⋯";textSize=19f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);isClickable=true;background=NativeUi.pressable(activity,null);contentDescription="More for ${d.name}"
            setOnClickListener{Popups.menu(this,listOf(
                Popups.Item("Rename"){Popups.input(activity,"Rename draft",d.name,60){name->storeDrafts(drafts().map{if(it.id==d.id)Draft(it.id,name,it.cells,it.saved,it.maps) else it});refreshRegions()}},
                Popups.Item("Delete",danger=true){Popups.confirm(activity,"Delete the draft ${d.name}?","Delete",danger=true){dropDraft(d.id)}}))}},LinearLayout.LayoutParams(dp(36),dp(36)))
        val view=NativeUi.column(activity);view.addView(row);view.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        return view
    }
    /** An offline bar opening (other bottom bars close). */
    var onOpened:()->Unit={}
    /** Height of the map the offline bar covers (px): the map and its controls keep above it. */
    var onCover:(Int)->Unit={}
    var onInset:(Int)->Unit={}
    private var tick:Runnable?=null
    /** A closed bar sliding away. */
    private var leaving:View?=null
    /** A saved region's detail key, on the map above its bar. */
    private var mapKey:View?=null
    private fun closeBar(endEdit:Boolean=true){
        regionBar=null
        if(!reopening)dropParked()
        reopen=null
        if(endEdit){endEditing();paintMapBack();discardDraft()}
        // A closed page forgets its name: the next download starts without one.
        if(endEdit){regionName="";paintName=null}
        stopPainting();removeFrame();root.removeCallbacks(hideHint);hintView?.let{detach(it)};hintView=null;mapKey?.let{detach(it)};mapKey=null
        if(bar!=null){onCover(0);onInset(0)}
        // Closed, the bar slides down off the screen (a page opening in its place removes it at once).
        bar?.let{v->leaving=v;v.isEnabled=false;SheetMotion.slide(v,v.height.toFloat()+dp(12),SheetMotion.CLOSE_MS,{}){if(leaving===v)leaving=null;root.removeView(v)}};bar=null;footers.clear()
        tick?.let{root.removeCallbacks(it)};tick=null
        restoreStyle();loader.coverageOverride=false
        if(taBarOpen){taBarOpen=false;onHighlight(null);terrain.coverage(null,null)}
        tintSource=null;root.removeCallbacks(tintWatch)
        showStatusChip()
    }
    private fun restoreStyle(){loader.mapSettings.flat(false)}
    private fun removeFrame(){frame?.let{root.removeView(it)};frame=null;frameCover=null}
    /** The bar's height the Region frame was last fitted above (null until it is placed). */
    private var frameCover:Int?=null
    /** The ground under the frame's centre and the frame's width (dp), before the bar moves. */
    private fun frameHold():Pair<CameraMath.Anchor,Double>?{
        val f=frame?:return null;if(frameCover==null||f.isDragging)return null
        val c=f.corners();val s=terrain.pixelScale;if(c[2]<=c[0])return null
        val w=(terrain.width/s).roundToInt();val h=(terrain.height/s).roundToInt()
        val a=CameraMath.anchor(terrain.cameraPose,w,h,1.0,(c[0]+c[2])*.5/s,((c[1]+c[3])*.5+terrain.topExtra)/s,0.0)?:return null
        return a to (c[2]-c[0])/s
    }
    /** The bar moved: the frame fills the map above it again and the map zooms with it, so
     * the frame's corners stay on the same places on the ground (a lowered bar, a bigger frame). */
    private fun frameFollow(held:Pair<CameraMath.Anchor,Double>?,shown:Int){
        val (anchor,before)=held?:return;val f=frame?:return;val last=frameCover?:return
        if(last==shown)return
        frameCover=shown;f.bottomInset=shown;f.refit()
        // While the map glides (back from Te Araroa) the frame only refits: moving the map here
        // stopped the glide, leaving the map where Te Araroa had put it.
        if(terrain.gliding){refreshTopoInfo();return}
        val s=terrain.pixelScale;val c0=f.corners();if(c0[2]<=c0[0]||before<=0)return
        val pose=terrain.cameraPose
        val zoom=(pose.zoom+ln((c0[2]-c0[0])/s/before)/ln(2.0)).coerceIn(4.0,terrain.maxZoom)
        // At the zoom limit the frame grows only as far as the map does.
        f.scale(2.0.pow(zoom-pose.zoom)*before/((c0[2]-c0[0])/s))
        val c=f.corners();val w=(terrain.width/s).roundToInt();val h=(terrain.height/s).roundToInt()
        val next=pose.copy(zoom=zoom)
        terrain.place(CameraMath.anchored(next,anchor,w,h,1.0,(c[0]+c[2])*.5/s,((c[1]+c[3])*.5+terrain.topExtra)/s)?:next)
        refreshTopoInfo()
    }
    /** Opens the offline bar. */
    /** Opens the Te Araroa download chooser (TrackSheet); false while the trail loads. */
    // ---- Te Araroa: its own bottom bar. The trail as legs between food stops
    // (TeAraroaOffline.legs), for the whole trail or an island; tap a leg to see it on
    // the map and choose it; the chosen legs download at the chosen detail. ----
    /** The trail's data (TrackSheet's, once loaded). */
    internal var teAraroaData:()->TeAraroa?={null}
    /** Highlights a stretch of trail on the map (null: none). */
    var onHighlight:(List<Coordinate>?)->Unit={}
    /** Downloads parts one after another (TrackSheet.downloadTaParts). */
    internal var teAraroaParts:(List<TrackSheet.TaPart>,MapSettings.Base,(Boolean,String)->Unit)->Boolean={_,_,_->false}
    /** Unfinished saved regions (partial), for the warning in the sidebar. */
    var onUnfinished:(Int)->Unit={}
    private var taDetail=1;private val taOpenIslands=hashSetOf("NI");private val taOpenRegions=HashSet<String>();private var taFocus:TeAraroaOffline.Leg?=null;private val taChosen=LinkedHashSet<String>();private var taBarOpen=false
    private var taEstimate=0L
    private val taWorker=java.util.concurrent.Executors.newSingleThreadExecutor()
    /** Opens the Te Araroa page; with [sectionSlug], on the leg holding that section. [back]:
     * the page it was opened from (its ← returns there). */
    /** The map's view on Paint or Region before their Te Araroa tab moved it: going back
     * to Paint or Region glides there again (a tap on Te Araroa by mistake costs nothing). */
    private var taReturnView:CameraPose?=null
    /** Returning from Te Araroa with a view to glide back to: Region skips its own north-up ease. */
    private var returning=false
    fun openTeAraroa(sectionSlug:String?,backLabel:String="Back",fromTab:Int?=null,back:(()->Unit)?=null){
        if(fromTab==null)taReturnView=null
        val d=teAraroaData()?:run{Popups.toast(activity,"Te Araroa is still loading. Try again in a moment.",false);return}
        // From the Paint or Region tab, what was painted stays for when that tab comes back.
        closeBar(endEdit=fromTab==null)
        if(!loader.mapSettings.state.teAraroa)loader.mapSettings.change{it.copy(teAraroa=true)}
        val legs=TeAraroaOffline.legs(d)
        sectionSlug?.let{slug->d.bySlug[slug]}?.let{s->legs.firstOrNull{l->minOf(l.end,s.to)-maxOf(l.start,s.from)>.3}}?.let{l->taChosen.clear();taChosen+=l.key;taOpenIslands+=l.island;taFocus=l}
        if(taDetail !in 1..3)taDetail=2
        val content=NativeUi.column(activity)
        val list=NativeUi.column(activity)
        val estimate=NativeUi.text(activity,"",12.5f).apply{maxLines=3}
        estimate.setOnClickListener{infoCard(estimate,"Saved with these legs",listOf("${photoName(taBase())} photos (your photo map)","NZ Topo50, the whole band along the trail",
            "DOC tracks you can tap, with their profiles","Labels, huts and hut pages","Elevation for 3D and profiles","The Trust’s current alerts"),
            "Te Araroa’s sections, food stops and your own routes are always in the app.")}
        val download=NativeUi.button(activity,"Download",true){}.apply{textSize=14f;setTypeface(null,android.graphics.Typeface.BOLD)}
        fun chosen()=legs.filter{it.key in taChosen}
        fun line(ls:List<TeAraroaOffline.Leg>)=ls.flatMap{TeAraroaOffline.legLine(d,it)}
        val panelRef=arrayOfNulls<View>(1)
        fun open()=bar!=null&&bar===panelRef[0]
        // The map: the chosen legs shaded in the detail colours (overview band and detail strip),
        // as Paint shades a painting; with none chosen, the island's trail highlighted.
        fun showOnMap(ls:List<TeAraroaOffline.Leg>,move:Boolean){
            val l=line(ls.ifEmpty{legs.filter{it.island in taOpenIslands}.ifEmpty{legs}})
            if(l.size>=2){onHighlight(l);if(move)terrain.focus(l,13.0,animate=true)}
            val pick=chosen();val detail=taDetail
            if(pick.isEmpty()){tintCells(null);return}
            runCatching{taWorker.execute{val cells=TeAraroaOffline.legCells(d,pick,detail);root.post{if(open())tintCells(cells){open()}}}}
        }
        fun refreshEstimate(){
            val pick=chosen();val detail=taDetail;val generation=++taEstimate
            val ok=pick.isNotEmpty()||downloading;download.isEnabled=ok;download.alpha=if(ok)1f else .45f
            if(pick.isEmpty()){estimate.setTextColor(NativeUi.muted);estimate.text="Tick legs or regions below.";return}
            estimate.setTextColor(NativeUi.ink)
            val km=pick.sumOf{it.length};val lo=Math.round(pick.sumOf{it.days.first});val hi=Math.round(pick.sumOf{it.days.second})
            val sub="${pick.size} leg${if(pick.size==1)"" else "s"} · ${km.toInt()} km · ${if(hi>lo)"$lo–$hi" else "$hi"} days · ${PaintedArea.NAMES[detail]}"
            twoLines(estimate,"Working out the size…",sub)
            runCatching{taWorker.execute{
                val parts=TeAraroaOffline.legParts(d,pick,detail,TileLoader.MAX_PAINTED_TILES)
                var mib=0.0;var known=true
                for(part in parts){val e=runCatching{loader.estimateTiles(PaintedArea.tilesOf(TeAraroaOffline.legCells(d,part,detail)),taBase(),true)}.getOrNull();if(e==null)known=false else mib+=e.mib}
                root.post{if(generation==taEstimate&&open())twoLines(estimate,if(known)String.format(java.util.Locale.ROOT,"About %,.0f MB",mib)else "Size not known yet",sub+(if(parts.size>1)" · ${parts.size} parts" else ""))}
            }}
        }
        // Which legs are saved, and at what detail: from the saved regions' names ("Te Araroa ·
        // A → B", a part's own ends) and their painted cells (the strip's detail is their highest).
        val saved=HashMap<String,Int>()
        fun legLabel(l:TeAraroaOffline.Leg)="${l.from} to ${l.to}"
        fun regionOf(l:TeAraroaOffline.Leg)=d.mains.firstOrNull{(l.start+l.end)/2 in it.from..it.to}?.region?.ifBlank{null}?:l.sections.firstOrNull()?.region?.ifBlank{null}?:(if(l.island=="SI")"South Island" else "North Island")
        val islands=listOf("NI" to "North Island","SI" to "South Island")
        // Each island's regions in trail order, each with its legs.
        val groups=islands.map{(isl,_)->val byRegion=LinkedHashMap<String,MutableList<TeAraroaOffline.Leg>>();for(l in legs.filter{it.island==isl})byRegion.getOrPut(regionOf(l)){ArrayList()}+=l;isl to byRegion.toList()}
        taFocus?.let{f->taOpenRegions+="${f.island}:${regionOf(f)}";taFocus=null}
        fun savedNote(detail:Int):CharSequence=android.text.SpannableStringBuilder().apply{val k=detail.coerceIn(0,3)
            append("● ");setSpan(android.text.style.ForegroundColorSpan(PaintedArea.COLORS[k]),0,1,0);append("Saved · ${PaintedArea.NAMES[k]}")}
        fun tick(state:Int)=TextView(activity).apply{textSize=14f;gravity=Gravity.CENTER;setTextColor(android.graphics.Color.WHITE);setTypeface(null,android.graphics.Typeface.BOLD)
            text=when(state){2->"✓";1->"–";else->""};importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
            background=android.graphics.drawable.GradientDrawable().apply{cornerRadius=dp(5).toFloat();if(state>0)setColor(NativeUi.orange)else{setColor(android.graphics.Color.TRANSPARENT);setStroke(dp(2),NativeUi.hint)}}}
        fun divider(indent:Int)=View(activity).apply{setBackgroundColor(NativeUi.line);layoutParams=LinearLayout.LayoutParams(-1,1).apply{marginStart=dp(indent)}}
        // A row: a tick box (its own tap), a name over a muted line, and a chevron or a detail bar.
        fun row(indent:Int,state:Int,title:String,sub:CharSequence,size:Float,end:View?,onTick:()->Unit,onRow:()->Unit,description:String):View{
            val r=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(indent),dp(8),0,dp(8));isClickable=true;isFocusable=true;background=NativeUi.pressable(activity,null);contentDescription=description}
            r.addView(FrameLayout(activity).apply{isClickable=true;setOnClickListener{onTick()};contentDescription=if(state==2)"Unchoose $title" else "Choose $title"
                addView(tick(state),FrameLayout.LayoutParams(dp(20),dp(20),Gravity.CENTER))},LinearLayout.LayoutParams(dp(36),dp(36)).apply{marginStart=-dp(8)})
            val text=NativeUi.column(activity)
            text.addView(NativeUi.text(activity,title,size).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=2})
            text.addView(NativeUi.text(activity,"",11.5f).apply{this.text=sub;setTextColor(NativeUi.muted)},LinearLayout.LayoutParams(-2,-2).apply{topMargin=dp(1)})
            r.addView(text,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(4)})
            if(end!=null)r.addView(end)
            r.setOnClickListener{onRow()}
            return r
        }
        fun chevron(open:Boolean)=TextView(activity).apply{text=if(open)"⌄" else "›";textSize=17f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);layoutParams=LinearLayout.LayoutParams(dp(28),-2)}
        fun kmText(ls:List<TeAraroaOffline.Leg>)=String.format(java.util.Locale.ROOT,"%,d km",ls.sumOf{it.length}.toInt())
        fun fillList(){
            list.removeAllViews()
            for((isl,regions) in groups){
                val all=regions.flatMap{it.second};if(all.isEmpty())continue
                val open=isl in taOpenIslands;val islandName=islands.first{it.first==isl}.second
                val picked=all.count{it.key in taChosen};val savedRegions=regions.count{(_,ls)->ls.all{saved[it.key]!=null}}
                val meta=buildString{append("${regions.size} regions · ${kmText(all)}");if(picked>0)append(" · $picked chosen");if(savedRegions>0)append(" · $savedRegions saved")}
                // The island: a grey heading that opens and closes.
                val head=LinearLayout(activity).apply{gravity=Gravity.BOTTOM;setPadding(0,dp(14),0,dp(8));isClickable=true;background=NativeUi.pressable(activity,null)
                    contentDescription="$islandName, $meta. ${if(open)"Close" else "Open"}"
                    setOnClickListener{if(!taOpenIslands.remove(isl))taOpenIslands+=isl;fillList();showOnMap(chosen().ifEmpty{all},true)}}
                val words=NativeUi.column(activity)
                words.addView(NativeUi.text(activity,islandName,15f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.muted)})
                words.addView(NativeUi.text(activity,meta,12f).apply{setTextColor(NativeUi.muted)})
                head.addView(words,LinearLayout.LayoutParams(0,-2,1f))
                head.addView(TextView(activity).apply{text=if(open)"⌃" else "⌄";textSize=17f;setTextColor(NativeUi.muted);gravity=Gravity.CENTER},LinearLayout.LayoutParams(dp(28),-2))
                list.addView(head)
                if(!open)continue
                for((name,ls) in regions){
                    val n=ls.count{it.key in taChosen};val state=if(n==0)0 else if(n==ls.size)2 else 1
                    val key="$isl:$name";val rOpen=key in taOpenRegions
                    val details=ls.mapNotNull{saved[it.key]}
                    val sub=android.text.SpannableStringBuilder("${ls.size} leg${if(ls.size==1)"" else "s"} · ${kmText(ls)}")
                    if(n>0)sub.append(" · $n chosen") else if(details.size==ls.size)sub.append(" · ").append(savedNote(details.minOrNull()!!))
                    val toggleAll={if(state==2)taChosen-=ls.map{it.key}.toSet() else taChosen+=ls.map{it.key};fillList();refreshEstimate();showOnMap(ls,true)}
                    list.addView(row(14,state,name,sub,15f,chevron(rOpen),toggleAll,{if(!taOpenRegions.remove(key))taOpenRegions+=key;fillList();showOnMap(ls,true)},
                        "$name, ${ls.size} legs. ${if(rOpen)"Close" else "Open"}"))
                    list.addView(divider(14))
                    if(!rOpen)continue
                    for(l in ls){
                        val on=l.key in taChosen
                        val days=if(l.days.second-l.days.first<.5)"${Math.round(l.days.second)} days" else "${Math.round(l.days.first)}–${Math.round(l.days.second)} days"
                        val lsub=android.text.SpannableStringBuilder("${l.length.toInt()} km · $days")
                        saved[l.key]?.let{lsub.append(" · ").append(savedNote(it))}
                        // The chosen detail's colour beside a chosen leg (the map shades it the same).
                        val bar=View(activity).apply{background=NativeUi.background(activity,if(on)PaintedArea.COLORS[taDetail]else android.graphics.Color.TRANSPARENT,3);layoutParams=LinearLayout.LayoutParams(dp(6),dp(28)).apply{marginStart=dp(8)}}
                        val choose={if(!taChosen.remove(l.key))taChosen+=l.key;fillList();refreshEstimate();showOnMap(listOf(l),true)}
                        list.addView(row(48,if(on)2 else 0,legLabel(l),lsub,14.5f,bar,choose,choose,"${legLabel(l)}, ${l.length.toInt()} kilometres. ${if(on)"Chosen" else "Not chosen"}."))
                        list.addView(divider(48))
                    }
                }
            }
        }
        loader.regions{rows->
            runCatching{taWorker.execute{
                val found=HashMap<String,Int>()
                for(r in rows){
                    if(!r.name.startsWith("Te Araroa · "))continue
                    val span=r.name.removePrefix("Te Araroa · ").substringBefore(" · part ").split(" → ")
                    if(span.size!=2)continue
                    val a=legs.indexOfFirst{it.from==span[0]};val b=legs.indexOfLast{it.to==span[1]}
                    if(a<0||b<a)continue
                    val detail=r.metadata?.cells?.let{PaintedArea.decode(it)}?.values?.maxOrNull()?:continue
                    for(k in a..b){val key=legs[k].key;found[key]=maxOf(found[key]?:0,detail)}
                }
                root.post{if(open()){saved.clear();saved.putAll(found);fillList()}}
            }}
        }
        // The offline tabs on top, as on Paint and Region (Te Araroa chosen; the pill slides over from [fromTab]).
        val tabs=segmented(listOf("Paint","Region","Te Araroa"),{2},from=fromTab){i->if(i<2){topoTab=i==1;val view=taReturnView?.let{v->if(topoTab)v.copy(bearing=0f,pitch=0f)else v};taReturnView=null
            // Back to Region: the map glides to the earlier view, already north up and flat (no ease of its own).
            root.post{returning=view!=null;startRegion(fromTab=2);returning=false;if(view!=null)root.post{terrain.glideTo(view)}}}}
        content.addView(NativeUi.text(activity,"Detail for new downloads",14.5f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.muted);setPadding(dp(2),dp(8),0,dp(6))})
        val cards=LinearLayout(activity).apply{isBaselineAligned=false}
        val detailCards=(1..3).map{k->detailCard(k)}
        fun styleDetails(){for((i,c)in detailCards.withIndex())styleCard(c,i+1==taDetail)}
        for((i,c)in detailCards.withIndex()){c.setOnClickListener{taDetail=i+1;styleDetails();fillList();refreshEstimate();showOnMap(chosen(),false)};cards.addView(c,LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(6)})}
        styleDetails();content.addView(cards)
        content.addView(View(activity),LinearLayout.LayoutParams(-1,dp(4)))
        val legsScroll=ScrollView(activity).apply{addView(list)}
        content.addView(legsScroll,LinearLayout.LayoutParams(-1,dp(230)))
        download.setOnClickListener{
            if(downloading){stopDownload();return@setOnClickListener}
            if(justFinished)return@setOnClickListener
            val pick=chosen();if(pick.isEmpty())return@setOnClickListener
            val detail=taDetail
            download.isEnabled=false;twoLines(estimate,"Preparing…","")
            runCatching{taWorker.execute{
                val parts=TeAraroaOffline.legParts(d,pick,detail,TileLoader.MAX_PAINTED_TILES)
                val name=if(pick.size==1)"${pick[0].from} → ${pick[0].to}" else "${pick.first().from} → ${pick.last().to}"
                val tasks=parts.mapIndexed{k,part->
                    val title="Te Araroa · "+(if(parts.size==1)name else "${part.first().from} → ${part.last().to} · part ${k+1} of ${parts.size}")
                    TrackSheet.TaPart(title,TeAraroaOffline.withBypasses(d,part.flatMap{it.sections}.distinctBy{it.slug})){TeAraroaOffline.legCells(d,part,detail)}}
                root.post{
                    if(!teAraroaParts(tasks,taBase()){ok,message->if(!ok)Popups.toast(activity,message,true);refreshRegions();if(open())refreshEstimate()})
                        {Popups.toast(activity,"Another map download is running. Try again when it finishes.",true);refreshEstimate()}
                }
            }}
        }
        content.addView(footer(estimate,download),LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(10)})
        // The download bar at the foot, under Download, as on every offline page.
        // No back arrow: the tabs lead to the other offline pages; × closes.
        val panel=bottomPanel(null,"Close Te Araroa offline",.62f,{closeBar();discardDraft()},content,under=tabs,
            tallFraction=TALL_FRACTION,onTall={on->val screen=(root.height.takeIf{it>0}?:activity.resources.displayMetrics.heightPixels)
                legsScroll.layoutParams=legsScroll.layoutParams.apply{height=dp(230)+if(on)((TALL_FRACTION-.62f)*screen).toInt() else 0}})
        panelRef[0]=panel
        root.addView(panel,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));bar=panel;taBarOpen=true;reopen={openTeAraroa(sectionSlug,backLabel,back=back)}
        loader.coverageOverride=true
        fillList();refreshEstimate();showProgress()
        showOnMap(chosen(),true)
    }
    private fun taBase()=loader.mapSettings.state.let{if(it.base==MapSettings.Base.TOPO)it.lastPhoto else it.base}
    fun startRegion(fromTab:Int?=null){
        closeBar(endEdit=false)
        val content=NativeUi.column(activity)
        val paintPane=paintPane()
        val topoPane=NativeUi.column(activity)
        // The download bar at the foot, under Download (shared by both tabs).
        content.addView(paintPane);content.addView(topoPane);showProgress()
        // Tabs under the heading: Paint, Topo map, and Te Araroa (its own page; ← comes back here).
        fun select(topo:Boolean,glide:Boolean=false){
            topoTab=topo
            // Switching tabs: the bar glides to its new height and the page fades in.
            val p=bar;if(glide&&p!=null)android.transition.TransitionManager.beginDelayedTransition(root,android.transition.TransitionSet()
                .setOrdering(android.transition.TransitionSet.ORDERING_TOGETHER)
                .addTransition(android.transition.ChangeBounds().addTarget(p)).addTransition(android.transition.Fade(android.transition.Fade.IN).addTarget(if(topo)topoPane else paintPane))
                .setDuration(SheetMotion.SLIDE_MS).setInterpolator(SheetMotion.interpolator()))
            paintPane.visibility=if(topo)View.GONE else View.VISIBLE;topoPane.visibility=if(topo)View.VISIBLE else View.GONE
            if(topo){stopPainting();openTopo(topoPane)}else{removeFrame();restoreStyle();topoPane.removeAllViews();startPainting()}
        }
        val e=editing
        // The same tabs while a saved region is edited: it can be redone as a painting or a frame.
        val tabs=segmented(listOf("Paint","Region","Te Araroa"),{if(topoTab)1 else 0},from=fromTab){i->
            when(i){0->if(topoTab)select(false,true);1->if(!topoTab)select(true,true);else->{val from=if(topoTab)1 else 0;val view=terrain.cameraPose;root.post{openTeAraroa(null,fromTab=from);taReturnView=view}}}}
        val heading=if(e!=null)NativeUi.text(activity,"Editing ${e.name}",13.5f) else null
        val panel=bottomPanel(heading,"Close offline maps",.5f,{closeRegion()},content,under=tabs)
        root.addView(panel,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));bar=panel;regionBar=panel;reopen={startRegion()}
        loader.coverageOverride=true
        select(topoTab)
        val poll=object:Runnable{override fun run(){if(bar!==panel)return;if(topoTab)refreshTopoInfo()else{refreshPaintMaps();refreshOverlay(false)};root.postDelayed(this,300)}}
        tick=poll;root.postDelayed(poll,300)
        loader.storedCoverage{stored=it;refreshOverlay(true)}
        // The saved regions tune the size estimate to what downloads really come to.
        loader.regions{if(bar===panel&&!area.isEmpty())scheduleEstimate()}
    }
    /** A saved region on the map: framed, its area shaded in the detail colours it
     * was saved at (as on the Paint tab), with its name and a key. ✕ or Back closes. */
    private fun viewRegion(region:OfflineStore.Region,meta:OfflineStore.Metadata){
        closeBar()
        val b=meta.bounds
        val cells=meta.cells?.let{PaintedArea.decode(it)}
        val whole=PaintedArea.detailForZoom(meta.zoom).coerceAtLeast(0)
        val x0=(b.west+180)/360;val x1=(b.east+180)/360;val y0=CameraMath.mercatorY(b.north);val y1=CameraMath.mercatorY(b.south)
        val cx=(x0+x1)/2;val cy=(y0+y1)/2;val half=max(x1-x0,y1-y0)/2*1.02
        val content=NativeUi.column(activity)
        // The name up beside the close button (over the grip row), then what was saved and when.
        val title=NativeUi.text(activity,region.name,18f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=2;ellipsize=android.text.TextUtils.TruncateAt.END;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_YES}
        fun mapName(name:String)=when(runCatching{MapSettings.Base.valueOf(name)}.getOrNull()){MapSettings.Base.SATELLITE->"Satellite";MapSettings.Base.TOPO->"NZ Topo";else->"Aerial"}
        val maps=(listOf(mapName(meta.basemap))+meta.also.map(::mapName)+(if(meta.basemap!="TOPO"&&(meta.topo?:meta.overlays))listOf("NZ Topo")else emptyList())).distinct()
        content.addView(NativeUi.text(activity,(listOf(maps.joinToString(" + "))+listOfNotNull(meta.saved?.let{"saved ${NativeUi.ago(it)}"})).joinToString(" · "),12.5f).apply{setTextColor(NativeUi.muted)})
        Weather.regionLine(region.id)?.let{content.addView(NativeUi.text(activity,it,12.5f).apply{setTextColor(NativeUi.muted)})}
        // Size, area, best detail and status between rules, as the route and track bars' stats.
        val counts=cells?.values?.groupingBy{it}?.eachCount()?:mapOf(whole to 1)
        val km2=if(cells!=null){val side=40075.017*cos(Math.toRadians((b.south+b.north)/2))/PaintedArea.GRID;cells.size*side*side}else extentKm(b).let{it.first*it.second}
        val stats=LinearLayout(activity).apply{setPadding(0,dp(8),0,dp(8))}
        for((k,v) in listOf("Size" to String.format(java.util.Locale.ROOT,"%.0f MB",region.bytes/1048576.0),"Area" to "${km(km2)} km²","Best detail" to PaintedArea.NAMES[counts.keys.max()],"Status" to if(unfinished(region)||activeRegion()==region.id)"" else region.status.substringBefore(" ·").ifBlank{"Saved"})){
            // How far a download has got is said once, beside its bar below.
            if(v.isEmpty())continue
            val cell=NativeUi.column(activity)
            cell.addView(NativeUi.text(activity,k,11.5f).apply{setTextColor(NativeUi.muted)})
            cell.addView(NativeUi.text(activity,v,15f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
            stats.addView(cell,LinearLayout.LayoutParams(0,-2,1f))
        }
        fun rule()=View(activity).apply{setBackgroundColor(NativeUi.line)}
        content.addView(rule(),LinearLayout.LayoutParams(-1,1).apply{topMargin=dp(12)});content.addView(stats);content.addView(rule(),LinearLayout.LayoutParams(-1,1))
        val buttons=row(
            NativeUi.button(activity,"Edit area",primary=true){editRegion(region,meta)}.apply{contentDescription="Edit ${region.name}"},
            NativeUi.button(activity,"Rename"){Popups.input(activity,"Rename region",region.name,60){name->loader.renameRegion(region.id,name){refreshRegions()};closeBar();viewRegion(region.copy(name=name),meta)}},
            NativeUi.button(activity,"Delete"){Popups.confirm(activity,"Delete ${region.name} from this device?","Delete",danger=true){
                closeBar();loader.removeRegion(region.id){refreshRegions();loader.storedCoverage{stored=it;refreshOverlay(true)}}}}.apply{setTextColor(NativeUi.link)})
        for(i in 0 until buttons.childCount)buttons.getChildAt(i).minimumHeight=0
        // Unfinished, or downloading now: how far it got and Resume (Stop while it runs), as the
        // other offline pages' footers.
        if(activeRegion()==region.id||unfinished(region)){
            val percent=percentOf(region)
            val info=NativeUi.column(activity)
            info.addView(NativeUi.text(activity,stoppedNote(region),13f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.orange);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
            info.addView(downloadBar(dp(6)).apply{isIndeterminate=false;progress=(percent?:0)*10},LinearLayout.LayoutParams(-1,dp(6)).apply{topMargin=dp(5);bottomMargin=dp(4)})
            info.addView(NativeUi.text(activity,"${percent?:0}% downloaded",11.5f).apply{setTextColor(NativeUi.muted);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
            val go=NativeUi.button(activity,"Resume",true){if(downloading){if(activeRegion()==region.id)stopDownload()}else resume(region,meta)}.apply{textSize=14f;setTypeface(null,android.graphics.Typeface.BOLD);contentDescription="Resume downloading ${region.name}"}
            content.addView(footer(info,go,region=region.id),LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(12)})
        }
        content.addView(buttons,LinearLayout.LayoutParams(-1,dp(40)).apply{topMargin=dp(12)})
        val panel=bottomPanel(null,"Close ${region.name}",.4f,{closeBar()},content,under=title)
        (title.layoutParams as LinearLayout.LayoutParams).apply{topMargin=-dp(14);bottomMargin=dp(2);marginEnd=dp(46)}
        // The detail key sits on the map, above the bar's top left: each detail and its share of the area.
        val total=counts.values.sum().coerceAtLeast(1)
        val key=NativeUi.column(activity).apply{setPadding(dp(11),dp(6),dp(11),dp(6));elevation=dp(3).toFloat()
            background=NativeUi.background(activity,(NativeUi.paper and 0xFFFFFF) or (240 shl 24),12)}
        for(d in counts.keys.sortedDescending()){
            val line=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(2),0,dp(2))}
            line.addView(View(activity).apply{background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(PaintedArea.COLORS[d])}},LinearLayout.LayoutParams(dp(11),dp(11)).apply{marginEnd=dp(7)})
            line.addView(NativeUi.text(activity,PaintedArea.NAMES[d],12.5f))
            // Its share of the area, where there is more than one (a lone "100%" read as the download's progress).
            if(counts.size>1)line.addView(NativeUi.text(activity," · ${(counts[d]!!*100.0/total).roundToInt().coerceAtLeast(1)}% of area",12.5f).apply{setTextColor(NativeUi.muted)})
            key.addView(line)
        }
        val keyParams=FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.START).apply{marginStart=dp(12)}
        root.addView(key,keyParams);mapKey=key
        panel.addOnLayoutChangeListener{_,_,top,_,bottom,_,_,_,_->val m=bottom-top+dp(40)-panel.translationY.toInt();if(keyParams.bottomMargin!=m){keyParams.bottomMargin=m;key.layoutParams=keyParams}}
        root.addView(panel,FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));bar=panel;reopen={viewRegion(region,meta)};showProgress()
        loader.coverageOverride=true
        terrain.coverage(null,null)
        terrain.focus(listOf(Coordinate(b.west,b.south),Coordinate(b.east,b.north)),17.0,animate=true,glide=true)
        runCatching{overlayWorker.execute{
            val rect=(PaintedArea.COLORS[whole.coerceAtLeast(0)] and 0xffffff) or (120 shl 24)
            val (out,bounds)=PaintedArea.raster(cells?:emptyMap(),cx,cy,half,CacheCoverage.SIZE,120,
                if(cells==null)({mx:Double,my:Double->if(mx in x0..x1&&my in y0..y1)rect else 0}) else null)
            root.post{if(bar===panel)terrain.coverage(out,bounds)}
        }}
    }
    /** Opens [region] for editing with the offline pages' own tabs: a painted region on the
     * Paint tab (its area painted at the detail it was saved at), a rectangular one on the
     * Region tab (its bounds, maps and detail; on Paint as its painted cells). Save changes
     * replaces it. */
    private fun editRegion(region:OfflineStore.Region,meta:OfflineStore.Metadata){
        val cells=meta.cells?.let{PaintedArea.decode(it)}?:rectangleCells(meta)
        if(cells.isEmpty()&&meta.cells!=null){Popups.toast(activity,"This region cannot be edited.",false);return}
        closeBar()
        val base=runCatching{MapSettings.Base.valueOf(meta.basemap)}.getOrDefault(MapSettings.Base.LINZ)
        editing=Editing(region.id,region.name,base,meta.overlays,area.snapshot())
        editing?.maps=PaintMaps.of(base,meta.topo?:meta.overlays)
        area.replace(cells);forgetLines();topoTab=false;unchanged=if(meta.cells!=null)paintState() else null
        // A rectangle opens on the Region tab (Paint and Te Araroa a tab away), as it was made.
        if(meta.cells==null)editing?.let{e->
            e.rect=meta.bounds;e.zoomBefore=zoomChoice;e.labelsBefore=regionOverlays
            zoomChoice=zooms.indexOfFirst{it>=meta.zoom}.let{if(it<0)zooms.lastIndex else it};regionOverlays=meta.overlays
            topoTab=true}
        // Painted along a track or route: opens in Line mode, its cards recolouring the line.
        meta.line?.let{PaintedArea.decode(it)}?.keys?.filter{it in cells}?.takeIf{it.isNotEmpty()}?.let{line->
            lineCells+=line;lineMode=true;erasing=false
            lineDetail=line.groupingBy{cells[it]!!}.eachCount().maxByOrNull{it.value}!!.key}
        startRegion();scheduleEstimate()
        terrain.focus(listOf(Coordinate(meta.bounds.west,meta.bounds.south),Coordinate(meta.bounds.east,meta.bounds.north)),17.0,animate=true,glide=true)
    }
    /** A rectangular region as painted cells, at the paint detail that keeps its zoom (zoom 16 becomes Maximum). */
    private fun rectangleCells(meta:OfflineStore.Metadata):Map<Int,Int>{
        val b=meta.bounds;val grid=PaintedArea.GRID.toDouble()
        val detail=PaintedArea.DETAILS.indexOfFirst{it>=meta.zoom}.let{if(it<0)PaintedArea.DETAILS.lastIndex else it}
        val x0=floor((b.west+180)/360*grid).toInt();val x1=floor((b.east+180)/360*grid).toInt()
        val y0=floor(CameraMath.mercatorY(b.north)*grid).toInt();val y1=floor(CameraMath.mercatorY(b.south)*grid).toInt()
        if((x1-x0+1).toLong()*(y1-y0+1)>400_000)return emptyMap()
        val out=HashMap<Int,Int>()
        for(y in y0..y1)for(x in x0..x1)out[PaintedArea.key(x,y)]=detail
        return out
    }
    /** Ends an edit without saving (or after Save changes started): the user's own painting returns. */
    private fun endEditing(){
        val e=editing?:return;editing=null;unchanged=null;paintMapBack()
        if(e.rect!=null){zoomChoice=e.zoomBefore;regionOverlays=e.labelsBefore}
        area.replace(e.draft);forgetLines();undoButton?.let{it.isEnabled=area.canUndo();it.alpha=if(it.isEnabled)1f else .45f};scheduleEstimate();refreshOverlay(true)
    }
    /** After an edit is saved the bar stays open on an ordinary Paint tab. */
    private fun tabsAfterEdit(){if(bar!=null)startRegion()}
    /** Saved regions, refreshed after downloads and edits (the drawer's list). */
    private var refreshRegions:()->Unit={}
    /** Saved downloads' weather, updated where older than 3 hours (Weather.refreshRegions). */
    fun refreshWeather(){Weather.refreshRegions(activity,loader){refreshRegions()}}
    private val thumbs=java.util.concurrent.Executors.newSingleThreadExecutor{r->Thread({android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);r.run()},"RidgelineRegionThumbs").apply{isDaemon=true}}
    private val thumbCache=object:LinkedHashMap<String,android.graphics.Bitmap>(16,.75f,true){override fun removeEldestEntry(e:MutableMap.MutableEntry<String,android.graphics.Bitmap>)=size>24}
    /** Fills [list] with saved-region cards for the routes drawer: an overview
     * image, name, status and size; View, Resume, Rename and Delete. [close]
     * closes the drawer (before View). */
    fun fillSavedRegions(list:LinearLayout,close:()->Unit){
        refreshRegions={fillSavedRegions(list,close)}
        loader.regions{rows->
            if(!list.isAttachedToWindow&&list.parent==null)return@regions
            list.removeAllViews()
            // Unfinished (stopped, interrupted or failed part way): flagged in the sidebar.
            onUnfinished(rows.count{unfinished(it)})
            // Drafts first: paintings saved to finish later.
            val saved=drafts()
            if(saved.isNotEmpty()){
                list.addView(NativeUi.text(activity,"Drafts",17f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setPadding(0,dp(16),0,dp(2))})
                for(d in saved)list.addView(draftCard(d,close))
            }
            if(rows.isEmpty()){
                // Nothing saved: what goes here, and a button to start a download.
                if(saved.isEmpty())list.addView(NativeUi.emptyState(activity,NativeUi.EmptyIcon.Kind.MAP,"No offline maps yet","Download an area before you go. The map, terrain and track weather then work with no signal.","Download an area"){close();startRegion()})
                return@regions
            }
            list.addView(NativeUi.text(activity,"Saved regions",17f).apply{setTypeface(null,android.graphics.Typeface.BOLD);setPadding(0,dp(16),0,dp(2))})
            for(region in rows)list.addView(regionCard(region,close))
        }
    }
    /** Stopped, interrupted or failed part way (not the one downloading now). */
    private fun unfinished(region:OfflineStore.Region)=region.status.startsWith("Partial")||region.status.startsWith("Downloading")&&!downloading
    /** How far an unfinished download got (the store keeps "… · 41%"). */
    private fun percentOf(region:OfflineStore.Region)=Regex("(\\d+)%").find(region.status)?.groupValues?.get(1)?.toIntOrNull()
    /** Why an unfinished download stopped (the bar under it says how far it got). */
    private fun stoppedNote(region:OfflineStore.Region):String=when{
        region.status.contains("storage full")->"Phone storage full"
        region.status.contains("missing")->Regex("(\\d+) tiles missing").find(region.status)?.let{val n=it.groupValues[1];if(n=="1")"1 map tile missing" else "$n map tiles missing"}?:"Some tiles missing"
        region.status.contains("cancelled")->"Download stopped"
        region.status.contains("interrupted")||region.status.startsWith("Downloading")->"Download interrupted"
        else->"Download failed"}
    /** The sidebar row's ring for the download now running. */
    private var sidebarRing:ProgressRing?=null
    private fun link(text:String,action:()->Unit)=TextView(activity).apply{this.text=text;textSize=13f;setTextColor(NativeUi.link);gravity=Gravity.CENTER_VERTICAL;setPadding(0,0,dp(14),0);isClickable=true;isFocusable=true;background=NativeUi.pressable(activity,null);setOnClickListener{action()}}
    /** A saved region: its overview, name and size; tap to see it on the map, ⋯ for the rest.
     * Downloading: a ring filling as it goes; unfinished: ⚠. */
    private fun regionCard(region:OfflineStore.Region,close:()->Unit):View{
        val meta=region.metadata
        val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(9),0,dp(9));isClickable=true;background=NativeUi.pressable(activity,null)
            if(meta!=null)setOnClickListener{close();viewRegion(region,meta)}
            contentDescription="${region.name}, ${String.format(java.util.Locale.ROOT,"%.0f MB",region.bytes/1048576.0)}${if(unfinished(region))", unfinished" else ""}"}
        val image=ImageView(activity).apply{scaleType=ImageView.ScaleType.CENTER_CROP;clipToOutline=true;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO;background=NativeUi.background(activity,NativeUi.chip,8,true)}
        row.addView(image,LinearLayout.LayoutParams(dp(50),dp(42)))
        val details=NativeUi.column(activity)
        details.addView(NativeUi.text(activity,region.name,13.5f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
        val size=String.format(java.util.Locale.ROOT,"%.0f MB",region.bytes/1048576.0)
        val sub=if(unfinished(region))"$size · ${percentOf(region)?.let{"$it% downloaded"}?:"part downloaded"}" else meta?.saved?.let{"$size · saved ${NativeUi.ago(it)}"}?:size
        details.addView(NativeUi.text(activity,sub,11.5f).apply{setTextColor(if(unfinished(region))NativeUi.orange else NativeUi.detail)})
        row.addView(details,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(10)})
        val active=downloading&&region.status.startsWith("Downloading")
        when{
            active->row.addView(ProgressRing(activity).apply{fraction=mapFraction();contentDescription="Downloading";sidebarRing=this},LinearLayout.LayoutParams(dp(22),dp(22)).apply{marginEnd=dp(7)})
            unfinished(region)->row.addView(TextView(activity).apply{text="⚠";textSize=15f;gravity=Gravity.CENTER;setTextColor(NativeUi.orange);isClickable=true;contentDescription="Unfinished. More for ${region.name}"
                setOnClickListener{regionMenu(this,region,close)}},LinearLayout.LayoutParams(dp(36),dp(36)))
            else->row.addView(TextView(activity).apply{text="⋯";textSize=19f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);isClickable=true;background=NativeUi.pressable(activity,null);contentDescription="More for ${region.name}"
                setOnClickListener{regionMenu(this,region,close)}},LinearLayout.LayoutParams(dp(36),dp(36)))
        }
        val view=NativeUi.column(activity);view.addView(row);view.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        if(meta!=null)thumbnail(region.id,meta){image.setImageBitmap(it)}
        return view
    }
    /** A saved region's ⋯: Resume (when unfinished), Rename and Delete. */
    private fun regionMenu(anchor:View,region:OfflineStore.Region,close:()->Unit){
        val meta=region.metadata
        Popups.menu(anchor,listOfNotNull(
            if(unfinished(region))Popups.Item(stoppedNote(region),note=true) else null,
            if(meta!=null&&!downloading&&unfinished(region))Popups.Item("Resume"){resume(region,meta)} else null,
            Popups.Item("Rename"){Popups.input(activity,"Rename region",region.name,60){name->loader.renameRegion(region.id,name){refreshRegions()}}},
            Popups.Item("Delete",danger=true){Popups.confirm(activity,"Delete ${region.name} from this device?","Delete",danger=true){
                loader.removeRegion(region.id){refreshRegions();loader.storedCoverage{stored=it;refreshOverlay(true)}}}}))
    }
    /** A small overview: the region's imagery (from its own saved tiles) with
     * the painted cells or the region's outline on top. */
    private fun thumbnail(id:String,meta:OfflineStore.Metadata,show:(android.graphics.Bitmap)->Unit)=
        mapThumbnail(id,meta.bounds,runCatching{MapSettings.Base.valueOf(meta.basemap)}.getOrDefault(MapSettings.Base.LINZ),meta.zoom,meta.cells?.let{PaintedArea.decode(it)},show)
    /** The thumbnail of a region or draft: the map's imagery over [b] (memory, disk, saved
     * regions or network) with [cells] shaded on top, or the whole bounds when there are none. */
    private fun mapThumbnail(id:String,b:TileLoader.Bounds,base:MapSettings.Base,zoom:Int,cells:Map<Int,Int>?,show:(android.graphics.Bitmap)->Unit){
        thumbCache[id]?.let{show(it);return}
        runCatching{thumbs.execute{
            val bitmap=runCatching{
                val padX=(b.east-b.west)*.08;val padY=(b.north-b.south)*.08
                val area=TileLoader.Bounds(max(165.0,b.west-padX),max(-49.0,b.south-padY),min(180.0,b.east+padX),min(-33.0,b.north+padY))
                val plan=PrintMap.plan(area,160/PrintMap.DPI*72,minOf(loader.printMaxZoom(base),zoom),maxTiles=6,maxPixels=40_000)
                val out=PrintMap.render(plan,{z,x,y->loader.printTile(base,z,x,y)},emptyList(),0f){_,_->true}?:return@runCatching null
                val canvas=android.graphics.Canvas(out)
                fun px(mx:Double)=((mx-plan.x0)/(plan.x1-plan.x0)*plan.width).toFloat()
                fun py(my:Double)=((my-plan.y0)/(plan.y1-plan.y0)*plan.height).toFloat()
                if(cells!=null){
                    val fill=android.graphics.Paint();val n=PaintedArea.GRID.toDouble()
                    for((k,d)in cells){if(d<0)continue;val x=(k and 0xffff)/n;val y=(k ushr 16)/n
                        fill.color=(PaintedArea.COLORS[d] and 0x00ffffff) or (0x88 shl 24)
                        canvas.drawRect(px(x),py(y),max(px(x+1/n),px(x)+1f),max(py(y+1/n),py(y)+1f),fill)}
                }else{
                    // A whole region: its area shaded in the detail colour it was saved at, as painted ones are.
                    val d=PaintedArea.detailForZoom(zoom).coerceAtLeast(0)
                    val fill=android.graphics.Paint().apply{color=(PaintedArea.COLORS[d] and 0x00ffffff) or (0x88 shl 24)}
                    canvas.drawRect(px((b.west+180)/360),py(CameraMath.mercatorY(b.north)),px((b.east+180)/360),py(CameraMath.mercatorY(b.south)),fill)
                }
                out
            }.getOrNull()?:return@execute
            root.post{thumbCache[id]=bitmap;show(bitmap)}
        }}
    }
    private fun resume(region:OfflineStore.Region,meta:OfflineStore.Metadata){
        val base=runCatching{MapSettings.Base.valueOf(meta.basemap)}.getOrDefault(MapSettings.Base.LINZ)
        val cells=meta.cells?.let{PaintedArea.decode(it)}
        if(meta.cells!=null&&cells==null){Popups.toast(activity,"This region can't be resumed.",true);return}
        downloading=true;downloadTitle=region.name;progressText="Preparing…";currentReplaces=meta.replaces;showProgress()
        // The region's own choices, not the panel's current ones.
        val also=meta.also.mapNotNull{runCatching{MapSettings.Base.valueOf(it)}.getOrNull()}
        runCatching{loader.downloadRegion(region.name,meta.bounds,meta.zoom,base,meta.topo?:meta.overlays,resume=region.id,painted=cells,also=also,labels=if(meta.topo!=null)meta.overlays else null,replaces=meta.replaces,progress={progressText=it;showProgress()}){downloadDone()}}
            .onFailure{downloading=false;currentReplaces=null;showProgress();Popups.toast(activity,it.message?:"Could not resume.",true)}
        refreshRegions()
        Popups.toast(activity,"Resuming ${region.name}",false)
    }
    /** A download started elsewhere (a Te Araroa section's): painted [cells] with
     * [extra] walker data and [profiles]. False when one is already running. */
    internal fun startCorridor(title:String,cells:Map<Int,Int>,base:MapSettings.Base,extra:((String)->ByteArray?)->Unit,profiles:List<List<Coordinate>>,progress:(String)->Unit,done:()->Unit):Boolean{
        if(downloading)return false
        val bounds=PaintedArea.boundsOf(cells)?:return false
        downloading=true;downloadTitle=title;progressText="Preparing…";showProgress();progress(progressText)
        try{
            loader.downloadRegion(title,bounds,cells.values.maxOf{PaintedArea.DETAILS[it]},base,true,painted=cells,extra=extra,profiles=profiles,
                progress={progressText=it;showProgress();progress(it)}){downloadDone();done()}
        }catch(e:Exception){downloading=false;showProgress();throw e}
        return true
    }
    /** A download just finished: "Download complete" in the footer for a few seconds (and a message). */
    private var completeUntil=0L;private var completeTitle=""
    /** Stop turned back into Download a moment ago: a tap meant for Stop starts nothing. */
    private var finishedAt=-10_000L;private val justFinished get()=android.os.SystemClock.uptimeMillis()-finishedAt<1200
    private fun downloadDone(){
        val outcome=loader.lastDownloadOutcome;val id=loader.downloadRegionId;val original=currentReplaces
        val next=afterStop;afterStop=null;if(next==null)finishedAt=android.os.SystemClock.uptimeMillis();val discard=discardStopped;discardStopped=false;currentReplaces=null
        if(outcome!="Ready"&&next==null){
            // Stopped or failed: its own page (percent and Resume), not the page it was started from.
            // A discarded edit goes, and the region it was an edit of shows (unchanged).
            fun show(target:String?){if(target!=null&&bar!=null&&!taBarOpen&&editing==null)loader.regions{rows->
                if(!downloading&&bar!=null&&!taBarOpen&&editing==null)rows.firstOrNull{it.id==target&&it.metadata!=null}?.let{viewRegion(it,it.metadata!!)}}}
            if(discard&&id!=null)loader.removeRegion(id){refreshRegions();loader.storedCoverage{stored=it;refreshOverlay(true)};show(original);Popups.toast(activity,"Changes discarded",false)}
            else show(id)
        }
        if(outcome=="full")Popups.toast(activity,"The phone's storage is full. Free some space, then resume $downloadTitle.",true)
        if(outcome=="Ready"&&id!=null)loader.regions{rows->rows.firstOrNull{it.id==id&&it.metadata!=null}?.let{Weather.saveRegion(activity,loader,id,it.metadata!!){refreshRegions()}}}
        if(outcome=="Ready"){completeTitle=downloadTitle.ifBlank{"Map"};completeUntil=android.os.SystemClock.uptimeMillis()+4000
            Popups.toast(activity,"$completeTitle downloaded",false);root.postDelayed({showProgress()},4100)
            // A second later, the new region's own page (while the offline pages are still open
            // and no further part has started).
            val title=downloadTitle
            root.postDelayed({if(!downloading&&bar!=null&&editing==null)loader.regions{rows->
                if(!downloading&&bar!=null&&editing==null)(rows.firstOrNull{it.id==id&&it.status=="Ready"&&it.metadata!=null}?:rows.filter{it.name==title&&it.status=="Ready"&&it.metadata!=null}.maxByOrNull{it.metadata?.saved?:0L})?.let{viewRegion(it,it.metadata!!)}}},1000)}
        downloading=false;progressText="";showProgress();updatePaintInfo();loader.cameraChanged();refreshRegions();loader.storedCoverage{stored=it;refreshOverlay(true)}
        // Save changes was waiting for that download to stop: the edit starts now.
        if(next!=null&&editing!=null)next()}
    /** The region the running download replaces when complete (an edit), or null. */
    private var currentReplaces:String?=null
    /** Runs once the running download has stopped (an edit's Save changes waiting for it). */
    private var afterStop:(()->Unit)?=null
    /** The stopped edit's copy is to be deleted (Discard). */
    private var discardStopped=false
    /** Stop: an edit's download asks whether to keep what it has (to resume later) or discard it. */
    private fun stopDownload(){
        if(!downloading)return
        if(currentReplaces==null){loader.cancelDownload();return}
        val name=downloadTitle.removeSuffix(TileLoader.UNSAVED)
        Popups.dialog(activity,"Stop saving changes?","$name stays as it was before the edit. Keep the changes downloaded so far to resume later, or discard them.",buttons=listOf(
            Popups.Button("Continue"),
            Popups.Button("Discard",Popups.Kind.DANGER){if(downloading){discardStopped=true;loader.cancelDownload()}},
            Popups.Button("Keep",Popups.Kind.PRIMARY){if(downloading)loader.cancelDownload()}))
    }
    /** Save changes while another download runs: that one stops (kept to resume), then [save] runs. */
    private fun saveAfterStop(save:()->Unit){
        Popups.dialog(activity,"Stop the current download?","${downloadTitle.ifBlank{"The download"}} stops and is kept to resume later. Then the changes to ${editing?.name.orEmpty()} download.",buttons=listOf(
            Popups.Button("Cancel"),
            Popups.Button("Stop and save",Popups.Kind.PRIMARY){if(downloading){afterStop=save;loader.cancelDownload()}else{finishedAt=-10_000L;save()}}))
    }
    /** Overview imagery ZIPs: attached packs (detach) and Add (Layers > Advanced). */
    fun imageryPacks(){
        val packs=loader.overviews.list()
        val list=NativeUi.column(activity);lateinit var h:Popups.Handle
        for(pack in packs)list.addView(TextView(activity).apply{text="Detach ${pack.name}";textSize=15f;setTextColor(NativeUi.ink);gravity=Gravity.CENTER_VERTICAL;minHeight=dp(44);isClickable=true;background=NativeUi.pressable(activity,null)
            setOnClickListener{h.dismiss();loader.detachOverview(pack.payload){Popups.toast(activity,"Detached ${pack.name}",false)}}})
        h=Popups.dialog(activity,"Overview imagery · ${packs.size}/${loader.overviews.total} packs",view=list,buttons=listOfNotNull(
            if(loader.overviewsOnline&&packs.size<loader.overviews.total)Popups.Button("Download all"){downloadImagery()} else null,
            Popups.Button("Close"),Popups.Button("Add ZIPs",Popups.Kind.PRIMARY){closeBar();addImagery()}))
    }
    /** All six overview ZIPs from where the imagery is served, kept for offline use. */
    private fun downloadImagery(){
        hint("Downloading overview imagery…")
        loader.downloadOverviews({got,total->hint("Overview imagery ${got*100/maxOf(1L,total)}% · ${got/1_000_000}/${total/1_000_000} MB")}){error->
            Popups.toast(activity,error?:"Overview imagery saved for offline use · ${loader.overviews.list().size}/${loader.overviews.total} packs",true)}
    }
    /** A short note at the top of the map, styled like the map status ("Terrain load failed…"). */
    private var hintView:TextView?=null
    private val hideHint=Runnable{hintView?.animate()?.alpha(0f)?.setDuration(250)?.withEndAction{hintView?.let{detach(it)};hintView=null}?.start()}
    private fun hint(text:String){
        root.removeCallbacks(hideHint)
        val view=hintView?:TextView(activity).apply{
            textSize=12f;setPadding(dp(10),dp(6),dp(10),dp(6));setTextColor(NativeUi.ink);elevation=dp(4).toFloat()
            background=NativeUi.background(activity,NativeUi.glass,14)
            Popups.add(activity,this)
        }.also{hintView=it}
        view.text=text;view.animate().cancel();view.alpha=0f;view.animate().alpha(1f).setDuration(200).start()
        root.postDelayed(hideHint,4000)
    }
    private fun detach(v:View){(v.parent as? ViewGroup)?.removeView(v)}
    /** "Hold, then drag to paint": shown over the map when the Paint tab opens, below the
     * map's buttons (clear of the compass and layers), in the light or dark theme, until the first
     * stroke (or a tap on it). */
    private var paintHintView:View?=null
    private val hidePaintHint=Runnable{paintHintView?.let{v->paintHintView=null;v.animate().alpha(0f).setDuration(250).withEndAction{detach(v)}.start()}}
    private fun paintHint(){
        root.removeCallbacks(hidePaintHint);paintHintView?.let{detach(it)}
        val view=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(16),dp(9),dp(16),dp(9));elevation=dp(6).toFloat()
            background=NativeUi.background(activity,NativeUi.glass,18)
            addView(TextView(activity).apply{text="Hold, then drag to paint";textSize=13.5f;setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.ink)})
            isClickable=true;setOnClickListener{hidePaintHint.run()}}
        root.addView(view,FrameLayout.LayoutParams(-2,-2,Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply{topMargin=dp(PAINT_HINT_TOP_DP)})
        paintHintView=view;view.alpha=0f;view.animate().alpha(1f).setDuration(200).start()
    }
    /** Adds [view] above the map but under the offline bar. */
    private fun addOverMap(view:View){root.addView(view,bar?.let{root.indexOfChild(it)}?.takeIf{it>=0}?:root.childCount,FrameLayout.LayoutParams(-1,-1))}
    /** Each page's footer: its size line or, while downloading, the download bar in its place, and
     * its Download button, which becomes Stop. */
    private class Footer(val info:View,val progress:View,val title:TextView,val bar:ProgressBar,val count:TextView,val button:TextView,val label:CharSequence,val region:String?=null)
    /** The saved region being downloaded now (null when none, or not yet begun). */
    private fun activeRegion()=if(downloading)loader.downloadRegionId else null
    private val footers=ArrayList<Footer>()
    /** Asked once: without it Android hides the download's progress when the app is not in front. */
    private fun askNotify(){
        if(android.os.Build.VERSION.SDK_INT<33||activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)==android.content.pm.PackageManager.PERMISSION_GRANTED)return
        val asked=activity.getSharedPreferences("offline",0);if(asked.getBoolean("notifyAsked",false))return
        asked.edit().putBoolean("notifyAsked",true).apply();activity.requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),4310)
    }
    /** An offline page is open over the map. */
    val showing get()=bar!=null
    private fun showProgress(){
        if(downloading)askNotify()
        val complete=!downloading&&android.os.SystemClock.uptimeMillis()<completeUntil
        // While a saved region is edited its footer keeps its size and Save changes (which stops
        // the running download first); a region's page shows the bar only for its own download.
        // Editing the region that is downloading: the Paint page shows its download, as just after Download.
        for(f in footers){val busy=downloading&&(if(editing==null)f.region==null||f.region==activeRegion() else f.region==null&&editing?.id==activeRegion())
            f.progress.visibility=if(busy||complete&&f.region==null)View.VISIBLE else View.GONE;f.info.visibility=if(busy||complete&&f.region==null)View.GONE else View.VISIBLE
            f.title.text=if(complete)completeTitle else downloadTitle.ifBlank{"Map"};f.count.text=if(busy)withPercent(progressText) else if(complete)"✓ Downloaded" else ""
            if(complete){f.bar.isIndeterminate=false;f.bar.progress=1000}else showFraction(f.bar)
            f.button.text=if(busy)"Stop" else f.label;f.button.contentDescription=if(busy)"Stop the download" else null
            if(busy){f.button.isEnabled=true;f.button.alpha=1f}
            else if(f.region!=null){val ok=!downloading;f.button.isEnabled=ok;f.button.alpha=if(ok)1f else .45f}
        }
        sidebarRing?.let{r->if(downloading)r.fraction=mapFraction()};showStatusChip()}
    /** A footer: [info] (the size) with the download bar beside it in its place, then [extra]
     * buttons and [download] (Stop while a download runs). */
    private fun footer(info:View,download:TextView,vararg extra:Pair<View,Int>,region:String?=null):LinearLayout{
        val slot=FrameLayout(activity)
        slot.addView(info,FrameLayout.LayoutParams(-1,-2,Gravity.CENTER_VERTICAL))
        val progress=NativeUi.column(activity).apply{visibility=View.GONE}
        val title=NativeUi.text(activity,"",13f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
        val bar=downloadBar(dp(6));val count=NativeUi.text(activity,"",11.5f).apply{setTextColor(NativeUi.muted);maxLines=1}
        progress.addView(title);progress.addView(bar,LinearLayout.LayoutParams(-1,dp(6)).apply{topMargin=dp(5);bottomMargin=dp(4)});progress.addView(count)
        slot.addView(progress,FrameLayout.LayoutParams(-1,-2,Gravity.CENTER_VERTICAL))
        footers+=Footer(info,progress,title,bar,count,download,download.text,region)
        return LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;tag="footer"
            addView(slot,LinearLayout.LayoutParams(0,-2,1f))
            for((v,w)in extra)addView(v,LinearLayout.LayoutParams(dp(w),dp(46)).apply{marginStart=dp(8)})
            addView(download,LinearLayout.LayoutParams(dp(if(extra.isEmpty())124 else 104),dp(46)).apply{marginStart=dp(if(extra.isEmpty())10 else 8)})}
    }
    private fun downloadBar(height:Int)=ProgressBar(activity,null,android.R.attr.progressBarStyleHorizontal).apply{
        max=1000;minimumHeight=height;progressTintList=android.content.res.ColorStateList.valueOf(NativeUi.orange)
        progressBackgroundTintList=android.content.res.ColorStateList.valueOf(NativeUi.chip);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO}
    /** Done so far (0..1) from "1,234 / 5,678", or null while it cannot be told (preparing, huts and pages). */
    private fun fraction(text:String):Double?{
        val m=Regex("([\\d,]+) / ([\\d,]+)").find(text)?:return null
        val done=m.groupValues[1].replace(",","").toDoubleOrNull()?:return null;val total=m.groupValues[2].replace(",","").toDoubleOrNull()?:return null
        return if(total>0)(done/total).coerceIn(0.0,1.0)else null
    }
    /** The same bar on every page: it fills as files arrive, and waits empty (not animated) while
     * the huts, pages and DOC tracks come first. */
    private fun showFraction(bar:ProgressBar){val f=if(progressText.startsWith("Map"))fraction(progressText) else null;bar.isIndeterminate=false;bar.progress=((f?:0.0)*1000).toInt()}
    private fun mapFraction()=(if(progressText.startsWith("Map"))fraction(progressText)?:0.0 else 0.0).toFloat()
    /** The download's name, for the status on the map. */
    private var downloadTitle=""
    /** One figure for how far it is: "42%" (the map), or the step before it ("DOC tracks"), and
     * what it is waiting for. */
    private fun withPercent(text:String):String{
        val parts=text.split(" · ");val f=fraction(text)?:return text
        val now=if(parts[0]=="Map")"${(f*100).toInt()}%" else parts[0]
        return if(parts.size>2)"$now · ${parts.drop(2).joinToString(" · ")}" else now
    }
    /** The running download's own page (the offline pages when it has not begun yet). */
    private fun openActive(){
        val id=loader.downloadRegionId?:run{startRegion();return}
        loader.regions{rows->val r=rows.firstOrNull{it.id==id&&it.metadata!=null};if(r!=null)viewRegion(r,r.metadata!!)else startRegion()}
    }
    /** Download status on the map, wherever you are, while the Offline maps panel (which
     * shows its own progress row) is closed; tap it to open the panel. */
    private var statusChip:LinearLayout?=null;private var statusText:TextView?=null;private var statusBar:ProgressBar?=null
    private fun showStatusChip(){
        if(!downloading||bar!=null){statusChip?.let{detach(it)};statusChip=null;statusText=null;statusBar=null;return}
        val chip=statusChip?:LinearLayout(activity).apply{
            orientation=LinearLayout.VERTICAL;setPadding(dp(12),dp(7),dp(12),dp(8));elevation=dp(4).toFloat()
            background=NativeUi.background(activity,NativeUi.glass,14);isClickable=true;setOnClickListener{openActive()}
            contentDescription="Download status. Opens the region."
            val t=TextView(activity).apply{textSize=12f;setTextColor(NativeUi.ink);maxLines=2};statusText=t;addView(t)
            val b=downloadBar(dp(4));statusBar=b;addView(b,LinearLayout.LayoutParams(-1,dp(4)).apply{topMargin=dp(5)})
            Popups.add(activity,this,first=true)
        }.also{statusChip=it}
        val name=downloadTitle.ifBlank{"map"}
        statusText?.text="Downloading $name · ${withPercent(progressText)}"
        statusBar?.let{showFraction(it)}
    }
    /** Bottom bar in the route bar's style: paper, rounded top, [heading] and ✕,
     * scrolling content up to [maxFraction] of the screen. */
    /** The offline pages' bottom sheet, built like the route and track bars: a 28 dp grip
     * row holding ← (where there is a page before), the heading and ×; a vertical drag on
     * the grip row, or anywhere in the top [DRAG_ZONE_DP] of the sheet, moves it down out
     * of the way and back up (a tap on the grip row toggles); then an optional row (tabs)
     * and the scrolling [content]. */
    private fun bottomPanel(heading:View?,closeLabel:String,maxFraction:Float,close:()->Unit,content:LinearLayout,back:(()->Unit)?=null,backLabel:String="Back",under:View?=null,
                            /** A third, taller stop (a fraction of the screen for the content); [onTall] when it changes. */
                            tallFraction:Float?=null,onTall:(Boolean)->Unit={}):LinearLayout{
        onOpened()
        // A page replacing another takes its place at once; from closed, it slides up.
        // The page it replaces stays under it a moment so the bar glides from its height to the new one.
        val old=leaving;val replacing=old!=null;leaving=null
        val oldShown=old?.let{it.animate().cancel();(it.height-it.translationY).coerceAtLeast(0f)}?:0f
        var tall=false
        val grip=FrameLayout(activity).apply{contentDescription="Move the panel";isClickable=true}
        var startY=0f;var startT=0f;var moved=false
        lateinit var panelRef:LinearLayout
        val tracker=SheetMotion.Tracker()
        // Stops: lowered (the grip and tabs only), open, and on Te Araroa tall; only × closes.
        var lowered=false
        // Lowered: the grab handle only; the heading, back, × and tabs fade away.
        fun peek():Int=dp(SheetMotion.STRIP_DP).coerceAtMost(panelRef.height)
        fun stripViews()=(1 until grip.childCount).map{grip.getChildAt(it)}+listOfNotNull(under)
        fun begin(rawY:Float){startY=rawY;startT=panelRef.translationY;moved=false;panelRef.animate().cancel();tracker.clear();tracker.add(rawY)}
        // The map keeps to the space above the bar, as with the route and track bars.
        fun report(){if(bar===panelRef){val shown=(panelRef.height-panelRef.translationY).toInt().coerceAtLeast(0);val held=frameHold();onCover(shown);onInset(shown);frameFollow(held,shown)}}
        fun drag(rawY:Float){tracker.add(rawY);val dy=rawY-startY;if(abs(dy)>dp(4))moved=true;panelRef.translationY=(startT+dy).coerceIn(0f,(panelRef.height-peek()).toFloat().coerceAtLeast(0f));report()}
        fun setTall(value:Boolean){if(tall==value)return;tall=value;onTall(value);panelRef.requestLayout()}
        fun finish(fromBody:Boolean,rawY:Float){
            tracker.add(rawY)
            val dy=rawY-startY;val h=panelRef.height
            val target=when{
                // A tap on the grip row: lowered → open; open ⇄ tall (where there is a tall stop), else open → lowered.
                !moved&&!fromBody->{if(lowered){lowered=false}else if(tallFraction!=null)setTall(!tall) else lowered=true;if(lowered)(h-peek()).toFloat() else 0f}
                // Pulled up from open: the tall stop.
                tallFraction!=null&&!tall&&dy< -dp(30)->{setTall(true);0f}
                // Pulled down from the tall stop: open.
                tall&&dy>dp(30)->{setTall(false);0f}
                else->{
                    // As every bar: pulled down it lowers to the tabs; up again it opens.
                    val i=SheetMotion.release(intArrayOf(peek(),h),h-panelRef.translationY,tracker.speed(),-dy,if(startT>1f)0 else 1,dp(1).toFloat(),false)
                    lowered=i==0;if(lowered)(h-peek()).toFloat() else 0f}}
            lowered=target>.5f
            SheetMotion.stripHeader(stripViews(),lowered)
            SheetMotion.slide(panelRef,target,update={report()})
        }
        val panel=object:LinearLayout(activity){
            private val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop
            private var downX=0f;private var downY=0f;private var candidate=false;private var owning=false
            override fun onInterceptTouchEvent(event:android.view.MotionEvent):Boolean{
                when(event.actionMasked){
                    // The grip row handles its own drags; below it, a clearly vertical drag in the top of the sheet moves it.
                    android.view.MotionEvent.ACTION_DOWN->{downX=event.rawX;downY=event.rawY;owning=false;candidate=event.y>=grip.bottom&&event.y<dp(DRAG_ZONE_DP)}
                    android.view.MotionEvent.ACTION_MOVE->if(candidate&&!owning){val dy=event.rawY-downY;val dx=event.rawX-downX
                        if(abs(dy)>slop&&abs(dy)>abs(dx)){owning=true;begin(downY);return true}}
                    android.view.MotionEvent.ACTION_UP,android.view.MotionEvent.ACTION_CANCEL->candidate=false
                }
                return false
            }
            override fun onTouchEvent(event:android.view.MotionEvent):Boolean{
                if(!owning)return super.onTouchEvent(event)
                when(event.actionMasked){
                    android.view.MotionEvent.ACTION_MOVE->drag(event.rawY)
                    android.view.MotionEvent.ACTION_UP,android.view.MotionEvent.ACTION_CANCEL->{owning=false;finish(true,event.rawY)}
                }
                return true
            }
        }.apply{
            orientation=LinearLayout.VERTICAL;setPadding(0,0,0,dp(12));isClickable=true;elevation=dp(12).toFloat()
            background=android.graphics.drawable.GradientDrawable().apply{setColor(NativeUi.paper);val r=dp(20).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)}
        }
        panelRef=panel
        // The grip row exactly as the track bar's: the notch in the middle, × at the end, and
        // at the start "‹ page" back (orange) or the page's name.
        grip.addView(View(activity).apply{background=NativeUi.background(activity,NativeUi.grip,3)},FrameLayout.LayoutParams(dp(32),dp(4),Gravity.CENTER))
        grip.addView(NativeUi.button(activity,"×"){close()}.apply{contentDescription=closeLabel;background=null;textSize=19f;setPadding(0,0,0,0)},FrameLayout.LayoutParams(dp(46),dp(GRIP_DP),Gravity.END))
        if(back!=null)grip.addView(NativeUi.backLabel(activity,""){back()}.apply{contentDescription="Back to $backLabel"},FrameLayout.LayoutParams(-2,dp(GRIP_DP),Gravity.START))
        else if(heading!=null){(heading as? TextView)?.apply{textSize=13.5f;setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.ink);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;maxWidth=dp(150);gravity=Gravity.CENTER_VERTICAL}
            grip.addView(heading,FrameLayout.LayoutParams(-2,dp(GRIP_DP),Gravity.START).apply{marginStart=dp(16)})}
        panel.addView(grip,LinearLayout.LayoutParams(-1,dp(GRIP_DP)))
        grip.setOnTouchListener{_,e->when(e.actionMasked){
            android.view.MotionEvent.ACTION_DOWN->{begin(e.rawY);true}
            android.view.MotionEvent.ACTION_MOVE->{drag(e.rawY);true}
            android.view.MotionEvent.ACTION_UP,android.view.MotionEvent.ACTION_CANCEL->{finish(false,e.rawY);true}
            else->true}}
        if(under!=null)panel.addView(under,LinearLayout.LayoutParams(-1,-2).apply{bottomMargin=dp(6);marginStart=dp(16);marginEnd=dp(16)})
        val limit={((root.height-root.paddingTop-root.paddingBottom).takeIf{it>0}?:activity.resources.displayMetrics.heightPixels)*(if(tall)tallFraction?:maxFraction else maxFraction)}
        panel.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->if(lowered&&abs(panel.translationY-(panel.height-peek()))>1f)panel.translationY=(panel.height-peek()).toFloat();report()}
        // Typing in a box: the bar rises as far as its content needs (at most to just under the top)
        // and its paper runs on behind the keyboard
        // (no gap at the keyboard's corners); the content scrolls so the box sits just above it.
        var typing=0
        val full={((root.height-root.paddingTop-root.paddingBottom).takeIf{it>0}?:activity.resources.displayMetrics.heightPixels)-dp(GRIP_DP)-(under?.let{it.height+dp(6)}?:0)-dp(24)-typing}
        val scroll=object:ScrollView(activity){override fun onMeasure(w:Int,h:Int){super.onMeasure(w,if(typing>0)MeasureSpec.makeMeasureSpec(full().coerceAtLeast(dp(80)),MeasureSpec.AT_MOST) else MeasureSpec.makeMeasureSpec(limit().toInt(),MeasureSpec.AT_MOST))}}.apply{addView(content)}
        panel.addView(scroll,LinearLayout.LayoutParams(-1,-2).apply{marginStart=dp(16);marginEnd=dp(16)})
        panel.setOnApplyWindowInsetsListener{v,insets->
            if(android.os.Build.VERSION.SDK_INT>=30){val ime=insets.getInsets(android.view.WindowInsets.Type.ime()).bottom;val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars()).bottom
                val lift=max(0,ime-bars)
                if(lift!=typing){typing=lift;v.setPadding(0,0,0,dp(12)+lift)
                    // The size and Download wait below while a name is typed (they were cut in half by the keyboard).
                    content.findViewWithTag<View>("footer")?.visibility=if(lift>0)View.GONE else View.VISIBLE
                    if(lift>0&&lowered){lowered=false;SheetMotion.stripHeader(stripViews(),false);v.translationY=0f}
                    scroll.requestLayout()
                    if(lift>0)v.post{val f=v.findFocus();if(f!=null&&f!==v){val r=android.graphics.Rect();f.getDrawingRect(r);scroll.offsetDescendantRectToMyCoords(f,r);val over=r.bottom+dp(16)-scroll.height;if(over>0)scroll.smoothScrollTo(0,scroll.scrollY+over) else if(r.top<0)scroll.smoothScrollTo(0,scroll.scrollY+r.top)}}}}
            insets}
        // From closed it slides up into place, as every bottom bar.
        if(!replacing)panel.viewTreeObserver.addOnPreDrawListener(object:android.view.ViewTreeObserver.OnPreDrawListener{
            override fun onPreDraw():Boolean{panel.viewTreeObserver.removeOnPreDrawListener(this)
                if(panel.height>0){panel.translationY=panel.height.toFloat();SheetMotion.slide(panel,0f,update={report()})};return true}})
        else if(old!=null)panel.viewTreeObserver.addOnPreDrawListener(object:android.view.ViewTreeObserver.OnPreDrawListener{
            override fun onPreDraw():Boolean{panel.viewTreeObserver.removeOnPreDrawListener(this)
                val h=panel.height.toFloat()
                // Taller: it rises from the old page's top. Shorter: the old page slides down behind it.
                if(h>oldShown+1f){root.removeView(old);panel.translationY=h-oldShown;SheetMotion.slide(panel,0f,update={report()})}
                else{old.isEnabled=false;SheetMotion.slide(old,(old.height-h).coerceAtLeast(0f),update={}){root.removeView(old)}}
                // The new page's content fades in.
                for(k in 1 until panel.childCount){val c=panel.getChildAt(k);if(c!==under){c.alpha=0f;c.animate().alpha(1f).setDuration(SheetMotion.SLIDE_MS).start()}}
                return true}})
        return panel
    }
    /** A small heading above a group (LEGS BETWEEN FOOD STOPS), with optional links on the right. */
    private fun label(text:String,vararg links:Pair<String,()->Unit>):LinearLayout{
        val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(2),dp(6),0,dp(4))}
        row.addView(NativeUi.text(activity,text.uppercase(),11.5f).apply{setTextColor(NativeUi.muted);setTypeface(null,android.graphics.Typeface.BOLD);letterSpacing=.03f},LinearLayout.LayoutParams(0,-2,1f))
        for((l,a)in links)row.addView(link(l,a))
        return row
    }
    /** A detail choice: its colour, name and zoom; the chosen one outlined. */
    private fun detailCard(d:Int)=LinearLayout(activity).apply{
        orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER;isClickable=true;setPadding(dp(2),dp(9),dp(2),dp(8))
        contentDescription="${PaintedArea.NAMES[d]} detail"
        clipChildren=false
        addView(DetailMark(activity,PaintedArea.COLORS[d]).apply{tag="mark"},LinearLayout.LayoutParams(dp(16),dp(16)))
        addView(NativeUi.text(activity,PaintedArea.NAMES[d],11.5f).apply{gravity=Gravity.CENTER;setPadding(0,dp(4),0,0);tag="name"})
    }
    /** [brush]: a brush dipped in the card's colour in place of its dot (what a finger paints with now). */
    private fun styleCard(card:View,on:Boolean,brush:Boolean=false){
        card.findViewWithTag<DetailMark>("mark")?.brush=on&&brush
        card.background=android.graphics.drawable.GradientDrawable().apply{cornerRadius=dp(11).toFloat();setColor(NativeUi.surface);setStroke(if(on)dp(2)+dp(1)/2 else dp(1)+dp(1)/2,if(on)NativeUi.ink else NativeUi.line)}
        (card.findViewWithTag<View>("name") as? TextView)?.setTypeface(null,if(on)android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
    }
    /** Segmented choice (tabs, Line / Brush): the chosen one filled ([from] is unused: the
     * tabs no longer slide a pill, as in the builds before 0.1.118). */
    @Suppress("UNUSED_PARAMETER")
    private fun segmented(labels:List<String>,selected:()->Int,height:Int=34,size:Float=13f,from:Int?=null,choose:(Int)->Unit):LinearLayout{
        val row=LinearLayout(activity).apply{background=NativeUi.background(activity,NativeUi.chip,if(height<34)9 else 11);setPadding(dp(3),dp(3),dp(3),dp(3))}
        val views=labels.map{l->TextView(activity).apply{text=l;textSize=size;gravity=Gravity.CENTER;isClickable=true;maxLines=1}}
        fun style(){for((i,v)in views.withIndex()){val on=i==selected();v.setTextColor(if(on)NativeUi.onInk else NativeUi.ink);v.setTypeface(null,if(on)android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL);v.background=if(on)NativeUi.background(activity,NativeUi.ink,8)else NativeUi.pressable(activity,null)}}
        for((i,v)in views.withIndex()){v.setOnClickListener{choose(i);style()};row.addView(v,LinearLayout.LayoutParams(0,dp(height),1f))}
        style();row.tag=Runnable{style()};return row
    }
    /** Bold first line (the size), plain second (files, legs). */
    private fun twoLines(view:TextView,head:String,sub:String){
        val text=android.text.SpannableStringBuilder(head)
        text.setSpan(android.text.style.StyleSpan(android.graphics.Typeface.BOLD),0,head.length,0)
        text.setSpan(android.text.style.RelativeSizeSpan(1.18f),0,head.length,0)
        withDot(text)
        if(sub.isNotEmpty())text.append("\n").append(sub)
        view.text=text
    }
    /** A small ⓘ after [text]'s first line: its line opens what the download saves. */
    private fun withDot(text:android.text.SpannableStringBuilder):android.text.SpannableStringBuilder{
        val d=InfoDot(activity,NativeUi.muted).apply{setBounds(0,0,intrinsicWidth,intrinsicHeight)}
        val at=text.length;text.append("  \u200b")
        text.setSpan(android.text.style.ImageSpan(d,android.text.style.DynamicDrawableSpan.ALIGN_BASELINE),at+1,at+2,0)
        return text
    }
    /** What a download saves, in a small card (light or dark theme) above [anchor]; a tap anywhere closes it. */
    private fun infoCard(anchor:View,title:String,items:List<String>,note:String?=null){
        val card=NativeUi.column(activity).apply{setPadding(dp(15),dp(13),dp(15),dp(12));background=NativeUi.background(activity,NativeUi.surface,14);elevation=dp(10).toFloat()
            addView(TextView(activity).apply{text=title;textSize=13.5f;setTypeface(null,android.graphics.Typeface.BOLD);setTextColor(NativeUi.ink)},LinearLayout.LayoutParams(-2,-2).apply{bottomMargin=dp(6)})
            for(item in items)addView(LinearLayout(activity).apply{gravity=Gravity.TOP
                addView(View(activity).apply{background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(NativeUi.orange)}},LinearLayout.LayoutParams(dp(7),dp(7)).apply{topMargin=dp(6);marginEnd=dp(9)})
                addView(TextView(activity).apply{text=item;textSize=13f;setTextColor(NativeUi.ink)})},LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(3)})
            if(note!=null)addView(TextView(activity).apply{text=note;textSize=11.5f;setTextColor(NativeUi.ink);alpha=.7f},LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(7)})}
        val popup=android.widget.PopupWindow(card,root.width-dp(24),-2,true).apply{isOutsideTouchable=true;elevation=dp(10).toFloat();setBackgroundDrawable(android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT))}
        card.setOnClickListener{popup.dismiss()}
        card.measure(View.MeasureSpec.makeMeasureSpec(root.width-dp(24),View.MeasureSpec.EXACTLY),View.MeasureSpec.UNSPECIFIED)
        val at=IntArray(2);anchor.getLocationInWindow(at)
        popup.showAtLocation(root,Gravity.TOP or Gravity.START,dp(12),(at[1]-card.measuredHeight-dp(8)).coerceAtLeast(dp(8)))
    }
    private fun photoName(base:MapSettings.Base)=if(base==MapSettings.Base.SATELLITE)"Satellite" else "LINZ aerial"
    /** The detail colours of [cells] shaded on the map, as the Paint tab shades a painting. */
    /** The detail colours of [cells] shaded on the map, as the Paint tab shades a painting: drawn for
     * the area in view (as sharp at any zoom however much is chosen), again when the map moves. */
    private var tintSource:Map<Int,Int>?=null;private var tintDone:()->Boolean={true}
    private var tintArea:DoubleArray?=null;private var tintBusy=false;private var tintAgain=false
    private val tintWatch=object:Runnable{override fun run(){if(tintSource==null)return;tint(false);root.postDelayed(this,300)}}
    private fun tintCells(cells:Map<Int,Int>?,done:()->Boolean={true}){
        root.removeCallbacks(tintWatch)
        if(cells.isNullOrEmpty()){tintSource=null;tintArea=null;terrain.coverage(null,null);return}
        tintSource=cells;tintDone=done;tintArea=null;tint(true);root.postDelayed(tintWatch,300)
    }
    private fun tint(force:Boolean){
        val cells=tintSource?:return
        if(!tintDone()){tintSource=null;root.removeCallbacks(tintWatch);return}
        val b=PaintedArea.boundsOf(cells)?:return
        val x0=(b.west+180)/360;val x1=(b.east+180)/360;val y0=CameraMath.mercatorY(b.north);val y1=CameraMath.mercatorY(b.south)
        val whole=max(x1-x0,y1-y0)/2*1.04
        val pose=terrain.planningPose;val view=4.0/2.0.pow(pose.zoom)
        // All of it when it fits the view's window; else the window around the view.
        val (cx,cy,half)=if(whole<=view)Triple((x0+x1)/2,(y0+y1)/2,whole) else Triple((pose.longitude+180)/360,CameraMath.mercatorY(pose.latitude),view)
        val a=tintArea
        val moved=a==null||abs(a[0]-cx)>a[2]/4||abs(a[1]-cy)>a[2]/4||abs(ln(a[2]/half)/ln(2.0))>=.5
        if(!force&&!moved)return
        if(tintBusy){tintAgain=true;return}
        tintBusy=true;val done=tintDone
        runCatching{overlayWorker.execute{
            val (out,bounds)=PaintedArea.raster(cells,cx,cy,half,CacheCoverage.SIZE,120)
            root.post{tintBusy=false
                if(tintSource===cells&&done()){terrain.coverage(out,bounds);tintArea=doubleArrayOf(cx,cy,half)}
                if(tintAgain){tintAgain=false;tint(true)}}
        }}.onFailure{tintBusy=false}
    }

    // ---- Paint tab ----
    /** What is painted lives only while the Paint page is open: leaving it in any way drops it,
     * so it never comes back unasked (an older app version's saved draft is dropped too). */
    private val area=PaintedArea().also{prefs.edit().remove("cells").apply()
        // A brush over a track's line only raises its detail: a lower (or the same) detail leaves the line as it is.
        it.keep={key,detail->key in lineCells&&detail<=it.detailAt(key)}}
    private var brush=prefs.getInt("brush",2).coerceIn(0,3)
    private var erasing=false
    /** Cells painted along tracks and routes, which the cards recolour in Line mode; a
     * brush stroke over one makes it the brush's, so the line keeps what was added. */
    private val lineCells=HashSet<Int>()
    private var lineMode=false
    private var lineDetail=1
    private var paintMapsValue:TextView?=null;private var lineToggle:LinearLayout?=null
    private fun forgetLines(){lineCells.clear();lineMode=false}
    /** Paints along [points] at the line detail (or erases along it) and starts Line mode. */
    private fun addLine(points:List<Coordinate>,erase:Boolean){
        val keys=PaintedArea.corridorKeys(points,ROUTE_HALF_WIDTH)
        // A new line starts at Standard detail (its cards then recolour it).
        if(!erase&&lineCells.isEmpty())lineDetail=1
        area.corridor(points,ROUTE_HALF_WIDTH,if(erase)-1 else lineDetail)
        if(erase)lineCells-=keys else{lineCells+=keys;lineMode=true;erasing=false}
        showBrush();areaChanged(true)
    }
    private var stored:CacheCoverage?=null
    private var info:TextView?=null
    private var undoButton:Button?=null
    private var swatches:List<View> = emptyList()
    private var eraseChip:TextView?=null
    private var cursor:BrushCursor?=null
    private val brushDp=26f
    private var paintTabOn=false
    private fun paintPane():LinearLayout{
        val pane=NativeUi.column(activity)
        // The paint controls, and in their place while choosing one, the routes to paint along.
        val controls=NativeUi.column(activity);paintControls=controls
        val routesTab=NativeUi.column(activity).apply{visibility=View.GONE};routesPane=routesTab
        // The maps saved, over a card per detail colour (the brush).
        // Line | Brush, once a track or route is painted: Line recolours the whole line.
        val heading=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        val value=NativeUi.text(activity,"",14f).apply{setTextColor(NativeUi.muted);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END};paintMapsValue=value
        heading.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;isClickable=true;background=NativeUi.pressable(activity,null);contentDescription="Maps to download"
            addView(NativeUi.text(activity,"Maps",14.5f).apply{maxLines=1})
            addView(value,LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(11)})
            addView(NativeUi.text(activity,"›",18f).apply{setTextColor(NativeUi.hint);includeFontPadding=false},LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(6)})
            setOnClickListener{val now=paintMaps()
                Popups.tick(activity,"Maps to download",PaintMaps.ALL.map(::regionMapName),listOf("Photos of the ground, with 3D and labels","The Topo50 map, smallest to save"),BooleanArray(PaintMaps.ALL.size){PaintMaps.ALL[it] in now}){on->
                    val chosen=PaintMaps.ALL.filterIndexed{i,_->on[i]};if(chosen.isNotEmpty())pickPaintMaps(chosen)}}
        },LinearLayout.LayoutParams(0,-1,1f))
        val toggle=segmented(listOf("Line","Brush"),{if(lineMode)0 else 1},height=22,size=12f){i->lineMode=i==0;if(lineMode)erasing=false;showBrush()}
        lineToggle=toggle;heading.addView(toggle,LinearLayout.LayoutParams(dp(118),-2))
        // As much room as the small heading that was here: the bar covers no more of the map.
        controls.addView(heading,LinearLayout.LayoutParams(-1,dp(35)).apply{topMargin=-dp(3)})
        val cards=LinearLayout(activity).apply{isBaselineAligned=false}
        swatches=PaintedArea.NAMES.indices.map{i->detailCard(i).also{v->v.setOnClickListener{
            if(lineMode&&lineCells.isNotEmpty()){lineDetail=i
                area.recolor(lineCells.filter{area.detailAt(it)>=0},i);areaChanged(true);showBrush()}
            else{brush=i;erasing=false;prefs.edit().putInt("brush",i).apply();showBrush()}}}}
        for((i,v)in swatches.withIndex())cards.addView(v,LinearLayout.LayoutParams(0,-2,1f).apply{if(i>0)marginStart=dp(6)})
        controls.addView(cards)
        // Tools: Undo, the eraser (on or off), and painting along a route.
        val undo=NativeUi.button(activity,"Undo"){if(area.undo()){lineCells.removeAll{area.detailAt(it)<0};showBrush();areaChanged(true)}};undoButton=undo
        // A drawn undo arrow at icon size, centred on the word without changing its line.
        undo.text=android.text.SpannableString("\u200b  Undo").apply{setSpan(CentredIconSpan(LineIcon(activity,NativeUi.ink,LineIcon.UNDO,18f)),0,1,0)}
        val erase=NativeUi.button(activity,"Erase"){erasing=!erasing;if(erasing)lineMode=false;showBrush()}.apply{contentDescription="Eraser"};eraseChip=erase
        val clear=NativeUi.button(activity,"Clear"){if(!area.isEmpty())Popups.confirm(activity,"Clear the painted area?","Clear",danger=true){area.clear();showBrush();areaChanged(true)}}
        val route=NativeUi.button(activity,"Route…"){paintRoute()}.apply{contentDescription="Paint along a route"}
        // Four columns, as the detail cards above.
        controls.addView(LinearLayout(activity).apply{
            for((i,v)in listOf(undo,erase,clear,route).withIndex())addView(v.apply{minimumHeight=0;minHeight=0;textSize=13f;setPadding(0,0,0,0)},LinearLayout.LayoutParams(0,dp(40),1f).apply{if(i>0)marginStart=dp(6)})},
            LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
        val name=EditText(activity).apply{setSingleLine();hint="Name (optional)";setTextColor(NativeUi.ink);setHintTextColor(NativeUi.muted);setText(editing?.name?:regionName);textSize=14f;filters=arrayOf(android.text.InputFilter.LengthFilter(60));setPadding(paddingLeft,(paddingTop-dp(5)).coerceAtLeast(0),paddingRight,paddingBottom)};paintName=name
        controls.addView(name,LinearLayout.LayoutParams(-1,-2))
        // The size and Download, at the bottom.
        val line=NativeUi.text(activity,"",12.5f).apply{maxLines=3};info=line
        line.setOnClickListener{val maps=paintMaps();val base=paintBase(maps)
            infoCard(line,"Saved with the painted area",if(base==MapSettings.Base.TOPO)listOf("NZ Topo50 at each colour’s detail","DOC tracks you can tap, with their profiles","No photos or 3D: tick LINZ aerial in Maps for those")
                else listOfNotNull("${photoName(base)} photos at each colour’s detail",if(MapSettings.Base.TOPO in maps)"NZ Topo50" else null,"DOC tracks you can tap, with their profiles",if(paintLabels)"Labels and huts" else null,"Elevation for 3D and profiles"))}
        val download=NativeUi.button(activity,if(editing!=null)"Save changes" else "Download",true){downloadPainted(name.text.toString())}.apply{textSize=14f;setTypeface(null,android.graphics.Typeface.BOLD)};paintDownload=download
        // Save draft beside Download: what is painted kept to finish later (not while a saved
        // region is being edited: Save changes is its save).
        val extra=if(editing!=null)emptyArray() else arrayOf<Pair<View,Int>>(NativeUi.button(activity,"Save draft"){saveDraft(name.text.toString())}.apply{textSize=13f;minimumHeight=0;minHeight=0;setPadding(0,0,0,0);contentDescription="Save draft"} to 96)
        controls.addView(footer(line,download,*extra),LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(2)})
        pane.addView(controls);pane.addView(routesTab)
        showBrush();updatePaintInfo();refreshPaintMaps()
        return pane
    }
    private var paintDownload:Button?=null
    private fun showBrush(){
        if(lineCells.isEmpty())lineMode=false
        for((i,v)in swatches.withIndex())styleCard(v,if(lineMode)i==lineDetail else !erasing&&i==brush,brush=!lineMode)
        lineToggle?.let{it.visibility=if(lineCells.isEmpty())View.GONE else View.VISIBLE;(it.tag as? Runnable)?.run()}
        eraseChip?.apply{setTextColor(if(erasing)NativeUi.onInk else NativeUi.ink);background=NativeUi.pressable(activity,NativeUi.background(activity,if(erasing)NativeUi.ink else NativeUi.surface,7,true))}
        cursor?.color=if(erasing)android.graphics.Color.WHITE else PaintedArea.COLORS[brush]
    }
    private fun startPainting(){
        // The map shows one of those being saved (the Region tab may have changed it).
        if(editing!=null||paintChoice!=null){val maps=paintMaps();showPaintMap(PaintMaps.show(loader.mapSettings.state.base,maps,maps))}
        // "Hold, then drag to paint" only for a fresh painting, never over a download.
        if(cursor==null){val c=BrushCursor(activity);cursor=c;addOverMap(c);showBrush()}
        if(area.isEmpty()&&!downloading)paintHint()
        paintTabOn=true;terrain.paintTouch={phase,x,y->paintTouch(phase,x,y)}
        refreshOverlay(true)
    }
    private fun stopPainting(){
        paintTabOn=false;terrain.paintTouch=null;finishStroke(false)
        root.removeCallbacks(hidePaintHint);paintHintView?.let{detach(it)};paintHintView=null
        cursor?.let{root.removeView(it)};cursor=null
        terrain.coverage(null,null);overlayArea=null
    }
    // Strokes: ground points come back from the renderer asynchronously, in order.
    private var stroke=0L;private var pending=0;private var closing:Boolean?=null;private var strokeActive=false
    private var strokeStart=0L;private var strokeTravel=0f;private var lastX=0f;private var lastY=0f
    private var lastPickX=0f;private var lastPickY=0f;private var lastGround:DoubleArray?=null
    private fun paintTouch(phase:Int,x:Float,y:Float){
        when(phase){
            TerrainView.PAINT_START->{if(paintHintView!=null)hidePaintHint.run()
                if(lineMode){lineMode=false;showBrush();Popups.toast(activity,(if(erasing)"Erasing" else "Painting ${PaintedArea.NAMES[brush]}")+" over the line",false)}
                if(strokeActive){area.end();strokeActive=false};stroke++;area.begin();strokeActive=true;pending=0;closing=null;lastGround=null
                strokeStart=android.os.SystemClock.uptimeMillis();strokeTravel=0f;lastX=x;lastY=y;pick(x,y);cursor?.show(x,y-terrain.topExtra,brushDp*activity.resources.displayMetrics.density)}
            TerrainView.PAINT_MOVE->{strokeTravel+=hypot(x-lastX,y-lastY);lastX=x;lastY=y;cursor?.show(x,y-terrain.topExtra,brushDp*activity.resources.displayMetrics.density)
                if(hypot(x-lastPickX,y-lastPickY)>=dp(6))pick(x,y)}
            TerrainView.PAINT_END->{cursor?.hide();pick(x,y);finishStroke(true)}
            TerrainView.PAINT_CANCEL->{cursor?.hide();finishStroke(true)}
        }
    }
    private fun pick(x:Float,y:Float){
        lastPickX=x;lastPickY=y;val id=stroke;pending++
        val pose=terrain.cameraPose
        // Fixed on screen: the brush covers more ground when zoomed out.
        val radius=brushDp/(512.0*2.0.pow(pose.zoom))
        terrain.pick(x.toDouble(),y.toDouble()){hit->
            if(id!=stroke)return@pick
            pending--
            if(hit!=null&&closing!=false){
                val mx=(hit[0]+180)/360;val my=CameraMath.mercatorY(hit[1]);val detail=if(erasing)-1 else brush
                val last=lastGround
                if(last==null)area.dab(mx,my,radius,detail)else area.line(last[0],last[1],mx,my,radius,detail)
                lastGround=doubleArrayOf(mx,my);areaChanged(false)
            }
            if(pending==0)closing?.let{keep->closeStroke(keep)}
        }
    }
    /** Ends the current stroke once its pending ground points have arrived. */
    private fun finishStroke(keep:Boolean){if(!strokeActive||closing!=null)return;closing=keep;if(pending==0)closeStroke(keep)}
    private fun closeStroke(keep:Boolean){if(keep&&lineCells.isNotEmpty())lineCells-=area.openKeys();if(keep)area.end()else area.cancel();strokeActive=false;stroke++;pending=0;closing=null;areaChanged(true)}
    /** [settled]: a stroke ended; save the draft and re-estimate. */
    private fun areaChanged(settled:Boolean){
        refreshOverlay(true);undoButton?.let{it.isEnabled=area.canUndo();it.alpha=if(it.isEnabled)1f else .45f}
        if(settled){scheduleEstimate();saveDraft()}
    }
    private val draftWriter=java.util.concurrent.Executors.newSingleThreadExecutor()
    /** The painting is not kept between visits (see [area]). */
    private fun saveDraft(){}
    private val draftRun=Runnable{}
    // Live estimate, off the UI thread.
    private val estimator=java.util.concurrent.Executors.newSingleThreadExecutor()
    private var estimate:TileLoader.RegionEstimate?=null;private var estimateTiles=0;private var estimateRevision=-1L
    private fun scheduleEstimate(){
        val revision=area.revision;val cells=area.snapshot();val maps=paintMaps();val labels=paintLabels
        runCatching{estimator.execute{
            val tiles=PaintedArea.tilesOf(cells)
            val e=if(tiles.size<=TileLoader.MAX_PAINTED_TILES)loader.estimateTiles(tiles,maps,labels)else null
            root.post{if(area.revision==revision){estimate=e;estimateTiles=tiles.size;estimateRevision=revision;updatePaintInfo()}}
        }}
    }
    private fun updatePaintInfo(){
        val line=info?:return
        line.setTextColor(NativeUi.ink)
        when{
            area.isEmpty()->{line.setTextColor(NativeUi.muted);line.text=withDot(android.text.SpannableStringBuilder("Hold, then drag to paint"))}
            estimateRevision!=area.revision&&estimate==null->line.text="Working out the size…"
            estimateTiles>TileLoader.MAX_PAINTED_TILES->{line.setTextColor(NativeUi.orange);line.text="Too large: paint a smaller area or a lower detail"}
            else->estimate?.let{twoLines(line,String.format(java.util.Locale.ROOT,"About %.0f MB",it.mib),String.format(java.util.Locale.ROOT,"%,d files",it.files))}?:run{line.text=""}
        }
        undoButton?.let{it.isEnabled=area.canUndo();it.alpha=if(it.isEnabled)1f else .45f}
        // While a download runs the button is Stop, always usable.
        paintDownload?.let{val ok=downloading||!area.isEmpty()&&estimateTiles<=TileLoader.MAX_PAINTED_TILES;it.isEnabled=ok;it.alpha=if(ok)1f else .45f}
    }
    private fun downloadPainted(name:String){
        // Editing while another download runs: Save changes stops that one first (it is kept to resume).
        // Editing the region that is downloading, its page shows the download and Stop.
        if(downloading){if(editing!=null&&editing?.id!=activeRegion())saveAfterStop{downloadPainted(name)}else stopDownload();return}
        if(justFinished)return
        val cells=area.snapshot();val bounds=PaintedArea.boundsOf(cells)
        if(bounds==null){Popups.toast(activity,"Paint the area you want first.",false);return}
        val edit=editing;val maps=paintMaps();val base=paintBase(maps)
        if(edit==null)regionName=name
        val title=name.ifBlank{edit?.name?:("Painted area "+java.text.SimpleDateFormat("d MMM",java.util.Locale.getDefault()).format(java.util.Date()))}
        try{
            downloading=true;downloadTitle=title;progressText="Preparing…";currentReplaces=edit?.id;showProgress()
            loader.downloadRegion(title,bounds,cells.values.maxOf{PaintedArea.DETAILS[it]},base,MapSettings.Base.TOPO in maps,painted=cells,labels=if(base==MapSettings.Base.TOPO)null else paintLabels,replaces=edit?.id,line=lineCells.filter{it in cells}.toSet(),progress={progressText=it;showProgress()}){downloadDone()}
            if(edit!=null){
                // The edit is saving: back to the painting the user had before it.
                endEditing();tabsAfterEdit()
                Popups.toast(activity,"Saving changes to ${edit.name}",false)
            }else{
                // The painting is now a saved region: clear it (Undo brings it back), and the
                // draft it came from is done with.
                draftId?.let{id->storeDrafts(drafts().filter{it.id!=id});draftId=null;refreshRegions()}
                area.clear();forgetLines();showBrush();areaChanged(true)
            }
        }catch(e:Exception){downloading=false;currentReplaces=null;showProgress();info?.let{it.setTextColor(NativeUi.orange);it.text=e.message?:"Could not start the download."}}
    }
    /** The offline page's Paint tab, painted along a track at the brush's detail and named after it. */
    fun paintTrack(line:List<Coordinate>,title:String){
        if(line.size<2)return
        // A track's download is its own: what was painted before (a draft left on the Paint
        // tab, or a saved region being edited) is not added to it. Undo brings a draft back.
        endEditing()
        topoTab=false;startRegion()
        if(!area.isEmpty()){area.clear();forgetLines()}
        addLine(line,false)
        paintName?.setText(title);regionName=title
        terrain.focus(line,15.0,animate=true)
    }
    private var paintName:EditText?=null
    private var paintControls:View?=null
    private var routesPane:LinearLayout?=null
    /** Paint along a route: the paint controls give way to a tab of the routes, each with
     * its preview (as in the sidebar); choosing one paints (or erases) along it. */
    private fun paintRoute(){
        val controller=routes;val pane=routesPane?:return
        val open=controller?.state?.takeIf{it.points.size>=2}
        val records=controller?.state?.records.orEmpty()
        if(open==null&&records.isEmpty()){Popups.toast(activity,"No routes yet. Draw or import a route first.",true);return}
        fun back(){pane.visibility=View.GONE;pane.removeAllViews();paintControls?.visibility=View.VISIBLE}
        fun along(points:List<Coordinate>,label:String){back();addLine(points,erasing)
            Popups.toast(activity,(if(erasing)"Erased along " else "Painted along ")+label,false)
            if(points.isNotEmpty())terrain.focus(points,15.0,animate=true,glide=true)}
        pane.removeAllViews()
        val heading=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        // The same back arrow as every bar's.
        heading.addView(NativeUi.backLabel(activity,""){back()}.apply{contentDescription="Back to Paint";setPadding(dp(2),0,dp(6),0)},LinearLayout.LayoutParams(-2,dp(40)))
        heading.addView(NativeUi.text(activity,if(erasing)"Erase along a route" else "Paint along a route",16f).apply{setTypeface(null,android.graphics.Typeface.BOLD)},LinearLayout.LayoutParams(0,-2,1f))
        pane.addView(heading)
        pane.addView(label(if(erasing)"Eraser" else "Line detail: ${PaintedArea.NAMES[lineDetail]}"))
        val list=NativeUi.column(activity)
        fun row(name:String,detail:String,points:List<Coordinate>?,choose:()->Unit){
            val r=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(6),0,dp(6));isClickable=true;isFocusable=true;background=NativeUi.pressable(activity,null);setOnClickListener{choose()};contentDescription="Paint along $name"}
            val thumb=RouteThumbnailView(activity).apply{background=NativeUi.background(activity,NativeUi.chip,8,true);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO}
            r.addView(thumb,LinearLayout.LayoutParams(dp(54),dp(44)))
            val text=NativeUi.column(activity)
            text.addView(NativeUi.text(activity,name,13.5f).apply{setTypeface(null,android.graphics.Typeface.BOLD);maxLines=2})
            if(detail.isNotEmpty())text.addView(NativeUi.text(activity,detail,11.5f).apply{setTextColor(NativeUi.detail)})
            r.addView(text,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(12)})
            r.addView(NativeUi.text(activity,if(erasing)"Erase" else "Paint",13f).apply{setTextColor(NativeUi.link);setTypeface(null,android.graphics.Typeface.BOLD);setPadding(dp(8),0,dp(4),0)})
            list.addView(r);if(points!=null)thumb.data(points)
            r.tag=thumb
        }
        fun km(m:Double)=if(m>=10_000)String.format(java.util.Locale.ROOT,"%.0f km",m/1000)else String.format(java.util.Locale.ROOT,"%.1f km",m/1000)
        if(open!=null)row("Open route · ${open.name}","",open.points){along(open.points,open.name)}
        for(r in records)if(r.id!=open?.id){
            var loaded:List<Coordinate>?=null
            row(r.name,"${km(r.lengthMeters)} · opened ${NativeUi.ago(r.updatedMillis)}",null){
                val pts=loaded
                if(pts!=null)along(pts,r.name)else controller!!.loadOther(r.id){route->if(route!=null)along(route.points,route.summary.name)else Popups.toast(activity,"Could not open that route.",false)}}
            val thumb=list.getChildAt(list.childCount-1).tag as RouteThumbnailView
            controller!!.loadOther(r.id){route->if(route!=null){loaded=route.points;thumb.data(route.points)}}
        }
        pane.addView(ScrollView(activity).apply{addView(list)},LinearLayout.LayoutParams(-1,minOf(dp(280),dp(62)*(list.childCount)+dp(8))))
        paintControls?.visibility=View.GONE;pane.visibility=View.VISIBLE
    }
    // Terrain tint: painted cells in their colour, crisp-edged.
    private val overlayWorker=java.util.concurrent.Executors.newSingleThreadExecutor()
    private var overlayArea:DoubleArray?=null;private var overlayRevision=-1L;private var overlayBusy=false;private var overlayAgain=false
    private fun refreshOverlay(force:Boolean){
        if(!paintTabOn)return
        val pose=terrain.planningPose;val cx=(pose.longitude+180)/360;val cy=CameraMath.mercatorY(pose.latitude);val half=4.0/2.0.pow(pose.zoom)
        val a=overlayArea
        val moved=a==null||abs(a[0]-cx)>a[2]/4||abs(a[1]-cy)>a[2]/4||abs(ln(a[2]/half)/ln(2.0))>=.5
        if(!force&&!moved&&overlayRevision==area.revision)return
        if(overlayBusy){overlayAgain=true;return}
        overlayBusy=true;val revision=area.revision
        runCatching{overlayWorker.execute{
            // Only the painting, crisp-edged (as a region's overview shades it): no soft wash of what is already saved under it.
            val (out,bounds)=PaintedArea.raster(area.snapshot(),cx,cy,half,CacheCoverage.SIZE,150)
            root.post{
                overlayBusy=false
                if(paintTabOn){terrain.coverage(out,bounds);overlayArea=doubleArrayOf(cx,cy,half);overlayRevision=revision}
                if(overlayAgain){overlayAgain=false;refreshOverlay(true)}
            }
        }}.onFailure{overlayBusy=false}
    }

    // ---- Topo map tab: a page-shaped (or custom) frame for NZ Topo regions
    // and Save as PDF. ----
    private var topoInfo:TextView?=null
    private var refreshTopoInfo:()->Unit={}
    private val zooms=listOf(13,14,15,16,17)
    private val zoomNames=listOf("Overview","Standard","Detailed","Very detailed","Maximum")
    // Esri's satellite map is no longer offered (Esri fills LINZ's gaps within LINZ aerial).
    private val regionBases=listOf(MapSettings.Base.LINZ,MapSettings.Base.TOPO)
    private fun regionMapName(base:MapSettings.Base)=when(base){MapSettings.Base.LINZ->"LINZ aerial";MapSettings.Base.SATELLITE->"Satellite";MapSettings.Base.TOPO->"NZ Topo"}
    private var zoomChoice=prefs.getInt("regionZoom",2).coerceIn(0,4);private var regionOverlays=prefs.getBoolean("regionOverlays",true)
    /** The maps a region download saves (in the order aerial, satellite, Topo); the map's own layer at first. */
    private fun regionMaps():List<MapSettings.Base>{
        editing?.takeIf{it.rect!=null}?.let{return it.maps}
        val saved=prefs.getString("regionMaps",null)?.split(",")?.mapNotNull{runCatching{MapSettings.Base.valueOf(it)}.getOrNull()}.orEmpty()
        return regionBases.filter{it in saved}.ifEmpty{listOf(loader.mapSettings.state.base)}
    }
    /** The 0.1.36 region download: a page-shaped (or custom) frame over the 2D
     * north-up map; map content and detail; Save as PDF and Download. */
    private fun openTopo(pane:LinearLayout){
        pane.removeAllViews()
        val state=loader.mapSettings.state
        loader.mapSettings.flat(true)
        if(!returning)terrain.northUp()
        terrain.coverage(null,null)
        val overlay=RegionFrame(activity).apply{above=terrain.topExtra.toFloat()};frame=overlay
        addOverMap(overlay)
        // A settings list: one row per choice, its value on the right; a tap picks.
        val list=NativeUi.column(activity)
        fun divider()=list.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        fun setting(title:String,tap:(()->Unit)?):TextView{
            val value=TextView(activity).apply{textSize=14f;setTextColor(NativeUi.muted);gravity=Gravity.END;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END}
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(44)
                addView(TextView(activity).apply{text=title;textSize=14.5f;setTextColor(NativeUi.ink)},LinearLayout.LayoutParams(-2,-2))
                addView(value,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(12)})
                addView(TextView(activity).apply{text=if(tap!=null)"›" else "";textSize=20f;setTextColor(NativeUi.hint)},LinearLayout.LayoutParams(dp(18),-2).apply{marginStart=dp(4)})
                if(tap!=null){isClickable=true;setOnClickListener{tap()};contentDescription=title}}
            if(list.childCount>0)divider();list.addView(row,LinearLayout.LayoutParams(-1,-2));return value
        }
        fun switch(title:String,on:Boolean,note:String?=null,changed:(Boolean)->Unit):View{
            val sw=Switch(activity).apply{isChecked=on;thumbTintList=android.content.res.ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked),intArrayOf()),intArrayOf(NativeUi.orange,NativeUi.surface))
                trackTintList=android.content.res.ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked),intArrayOf()),intArrayOf(NativeUi.orange,NativeUi.grip))
                setOnCheckedChangeListener{_,c->changed(c)}}
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(44)
                addView(NativeUi.column(activity).apply{setPadding(0,dp(6),0,dp(6))
                    addView(TextView(activity).apply{text=title;textSize=14.5f;setTextColor(NativeUi.ink)})
                    if(note!=null)addView(TextView(activity).apply{text=note;textSize=11.5f;setTextColor(NativeUi.detail)})},LinearLayout.LayoutParams(0,-2,1f))
                addView(sw);setOnClickListener{sw.toggle()}}
            if(list.childCount>0)divider();list.addView(row,LinearLayout.LayoutParams(-1,-2));return row
        }
        fun pick(title:String,items:List<String>,selected:Int,chosen:(Int)->Unit){
            Popups.choose(activity,title,items,selected,chosen=chosen)
        }
        val baseNames=regionBases.map(::regionMapName)
        val baseNotes=listOf("Photos of the ground, sharpest in most places","The Topo50 map at full detail")
        // Maps: any of them, saved together in one region. The map shows one of those ticked.
        lateinit var mapValue:TextView;lateinit var pageValue:TextView;lateinit var detailValue:TextView
        lateinit var detailRow:View;lateinit var includeRow:View
        fun pageText()=if(pageSize==CUSTOM)"Custom (drag the corners)" else "$pageSize · ${if(landscape)"landscape" else "portrait"}"
        var pagePicked:()->Unit={}
        fun applyPage(){if(pageSize==CUSTOM)overlay.custom()else overlay.page(pageSize,landscape);pageValue.text=pageText();pagePicked()}
        fun topoOnly(){
            val maps=regionMaps();val topo=maps.all{it==MapSettings.Base.TOPO}
            mapValue.text=maps.joinToString(", "){regionMapName(it)}
            detailValue.text=if(topo)"Full detail (NZ Topo)" else zoomNames[zoomChoice]
            detailRow.isClickable=!topo;includeRow.visibility=if(topo)View.GONE else View.VISIBLE
            (includeRow.parent as? android.view.ViewGroup)?.let{g->val i=g.indexOfChild(includeRow);g.getChildAt(i-1)?.visibility=includeRow.visibility}
        }
        fun showOnMap(){val maps=regionMaps();val now=loader.mapSettings.state.base
            if(now !in maps)loader.mapSettings.change{s->s.copy(base=maps.first())}}
        mapValue=setting("Maps"){
            val ticked=BooleanArray(regionBases.size){regionBases[it] in regionMaps()}
            Popups.tick(activity,"Maps to download",baseNames,baseNotes,ticked){on->val chosen=regionBases.filterIndexed{i,_->on[i]}
                if(chosen.isNotEmpty()){val e=editing;if(e?.rect!=null)e.maps=chosen else prefs.edit().putString("regionMaps",chosen.joinToString(","){it.name}).apply();showOnMap();topoOnly();refreshTopoInfo()}}}
        val pageItems=pageNames.flatMap{n->if(n==CUSTOM)listOf(n) else listOf("$n portrait","$n landscape")}
        pageValue=setting("Page"){
            val now=if(pageSize==CUSTOM)CUSTOM else "$pageSize ${if(landscape)"landscape" else "portrait"}"
            pick("Page",pageItems,pageItems.indexOf(now)){i->val item=pageItems[i]
                if(item==CUSTOM)pageSize=CUSTOM else{pageSize=item.substringBefore(' ');landscape=item.endsWith("landscape")}
                applyPage()}}
        detailValue=setting("Detail"){if(!regionMaps().all{it==MapSettings.Base.TOPO})pick("Detail",zoomNames,zoomChoice){zoomChoice=it;if(editing?.rect==null)prefs.edit().putInt("regionZoom",it).apply();topoOnly();refreshTopoInfo()}}
        detailRow=detailValue.parent as View
        includeRow=switch("Labels, tracks & huts",regionOverlays,"Names, tracks and huts over the aerial"){c->regionOverlays=c;if(editing?.rect==null)prefs.edit().putBoolean("regionOverlays",c).apply();refreshTopoInfo()}
        switch("Magnetic grid on PDF",prefs.getBoolean("magneticGrid",false)){c->prefs.edit().putBoolean("magneticGrid",c).apply()}
        // PDF quality: High keeps every line exact (NZ Topo lossless, no resizing) in a larger file.
        val qualityNames=listOf("Standard · smaller file","High · sharpest, larger file")
        lateinit var qualityValue:TextView
        qualityValue=setting("PDF quality"){pick("PDF quality",qualityNames,if(prefs.getBoolean("pdfHigh",true))1 else 0){i->prefs.edit().putBoolean("pdfHigh",i==1).apply();qualityValue.text=if(i==1)"High" else "Standard"}}
        qualityValue.text=if(prefs.getBoolean("pdfHigh",true))"High" else "Standard"
        val name=EditText(activity).apply{setSingleLine();hint="Region name";setText(editing?.name?:regionName);textSize=14.5f;background=null;setPadding(0,0,0,0);setTextColor(NativeUi.ink);setHintTextColor(NativeUi.hint)
            filters=arrayOf(android.text.InputFilter.LengthFilter(60))}
        divider();list.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(44)
            addView(TextView(activity).apply{text="Name";textSize=14.5f;setTextColor(NativeUi.ink)},LinearLayout.LayoutParams(-2,-2))
            addView(name,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(16)})},LinearLayout.LayoutParams(-1,-2))
        // Exact coordinates, folded away.
        val coords=listOf("West","South","East","North").map{EditText(activity).apply{hint=it;textSize=13f;inputType=android.text.InputType.TYPE_CLASS_NUMBER or android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL or android.text.InputType.TYPE_NUMBER_FLAG_SIGNED}}
        var coordsEdited=false
        fun showCoords(b:TileLoader.Bounds){listOf(b.west,b.south,b.east,b.north).forEachIndexed{i,v->coords[i].setText(String.format(java.util.Locale.ROOT,"%.5f",v))};coordsEdited=false}
        for(field in coords)field.addTextChangedListener(object:android.text.TextWatcher{override fun beforeTextChanged(a:CharSequence?,b:Int,c:Int,d:Int){};override fun onTextChanged(a:CharSequence?,b:Int,c:Int,d:Int){if(field.hasFocus())coordsEdited=true};override fun afterTextChanged(e:android.text.Editable?){if(field.hasFocus())refreshTopoInfo()}})
        val grid=GridLayout(activity).apply{columnCount=2;visibility=View.GONE}
        coords.forEachIndexed{i,field->grid.addView(field,GridLayout.LayoutParams().apply{width=0;columnSpec=GridLayout.spec(i%2,1f)})}
        val coordsValue=setting("Exact coordinates"){grid.visibility=if(grid.visibility==View.GONE)View.VISIBLE else View.GONE}
        coordsValue.text="Optional"
        list.addView(grid,LinearLayout.LayoutParams(-1,-2))
        // An edited rectangle keeps its exact bounds until the frame or the numbers are changed.
        val editRect=editing?.rect
        if(editRect!=null){showCoords(editRect);coordsEdited=true;grid.visibility=View.VISIBLE;coordsValue.text="This region's";showOnMap()}
        fun useFrame(){if(editRect!=null&&coordsEdited){coordsEdited=false;grid.visibility=View.GONE;coordsValue.text="Optional"}}
        overlay.onDrag={useFrame();refreshTopoInfo()};pagePicked={useFrame();refreshTopoInfo()}
        pane.addView(list,LinearLayout.LayoutParams(-1,-2))
        topoOnly()
        val line=NativeUi.text(activity,"",12.5f);topoInfo=line
        line.setOnClickListener{val maps=regionMaps();val imagery=maps.any{it!=MapSettings.Base.TOPO}
            infoCard(line,"Saved with this region",listOfNotNull("The maps ticked: "+maps.joinToString(", "){regionMapName(it)},
                "DOC tracks you can tap, with their profiles",if(imagery&&regionOverlays)"Labels, tracks and huts" else null,if(imagery)"Elevation for 3D and profiles" else null))}
        fun bounds():TileLoader.Bounds{
            if(coordsEdited){
                val v=coords.map{it.text.toString().toDoubleOrNull()?:error("Enter valid coordinates.")}
                val b=TileLoader.Bounds(v[0],v[1],v[2],v[3]);require(b.west>=165&&b.east<=180&&b.south>=-49&&b.north<=-33&&b.west<b.east&&b.south<b.north){"Enter valid coordinates."};return b
            }
            return frameBounds()?:error("Move the frame over New Zealand.")
        }
        fun zoom()=if(regionMaps().all{it==MapSettings.Base.TOPO})TOPO_MAX_ZOOM else zooms[zoomChoice]
        var lastBounds:TileLoader.Bounds?=null
        refreshTopoInfo={
            line.setTextColor(NativeUi.ink)
            try{
                val b=bounds();val (w,h)=extentKm(b)
                if(!coordsEdited&&b!=lastBounds)showCoords(b);lastBounds=b
                val maps=regionMaps();val e=loader.regionEstimate(b,zoom(),maps,regionOverlays)
                val count=if(maps.size>1)" · ${maps.size} maps" else ""
                twoLines(line,String.format(java.util.Locale.ROOT,"About %.0f MB",e.mib),String.format(java.util.Locale.ROOT,"%s × %s km%s · %,d files",km(w),km(h),count,e.files))
            }catch(e:Exception){line.setTextColor(NativeUi.orange);line.text=e.message?:"Choose a smaller area."}
        }
        overlay.onChange={refreshTopoInfo()}
        val pdf=NativeUi.button(activity,"Export PDF"){
            regionName=name.text.toString()
            try{savePdf(bounds(),regionName.ifBlank{"Razorback map"})}catch(e:Exception){Popups.toast(activity,e.message?:"Could not save the PDF.",true)}
        }
        val self=arrayOfNulls<TextView>(1)
        val download=NativeUi.button(activity,if(editing!=null)"Save changes" else "Download",true){
            if(downloading){if(editing!=null&&editing?.id!=activeRegion())saveAfterStop{self[0]?.performClick()}else stopDownload();return@button}
            if(justFinished)return@button
            try{
                val b=bounds();val maps=regionMaps();loader.regionEstimate(b,zoom(),maps,regionOverlays)
                val imagery=maps.filter{it!=MapSettings.Base.TOPO}
                val edit=editing
                val typed=name.text.toString();if(edit==null)regionName=typed
                val title=typed.ifBlank{edit?.name?:("Region "+java.text.SimpleDateFormat("d MMM HH:mm",java.util.Locale.getDefault()).format(java.util.Date()))}
                downloading=true;downloadTitle=title;progressText="Preparing…";currentReplaces=edit?.id;showProgress()
                if(imagery.isEmpty())loader.downloadRegion(title,b,zoom(),MapSettings.Base.TOPO,false,replaces=edit?.id,progress={progressText=it;showProgress()}){downloadDone()}
                else loader.downloadRegion(title,b,zoom(),imagery[0],MapSettings.Base.TOPO in maps,replaces=edit?.id,also=imagery.drop(1),labels=regionOverlays,progress={progressText=it;showProgress()}){downloadDone()}
                if(edit!=null){endEditing();tabsAfterEdit();Popups.toast(activity,"Saving changes to ${edit.name}",false)}
            }catch(e:Exception){downloading=false;currentReplaces=null;showProgress();line.setTextColor(NativeUi.orange);line.text=e.message?:"Region could not be started."}
        }
        self[0]=download
        // Footer: the size on the left, PDF and Download on the right.
        pane.addView(footer(line,download.apply{textSize=14f;setTypeface(null,android.graphics.Typeface.BOLD)},pdf.apply{textSize=13f} to 98),LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)});showProgress()
        overlay.post{val shown=bar?.let{b->(b.height-b.translationY).toInt().coerceAtLeast(0)}?:0;overlay.bottomInset=shown;frameCover=shown;if(pageSize==CUSTOM){overlay.page("A4",landscape);overlay.custom()}else overlay.page(pageSize,landscape);pageValue.text=pageText();refreshTopoInfo()}
    }
    /** The frame's four corners on the map (Mercator), clockwise from the top
     * left as on screen; they need not be north-up (the map may be turned). */
    private fun frameCorners():List<DoubleArray>?{
        val view=frame?:return null;val c=view.corners();val scale=terrain.pixelScale
        val pose=terrain.cameraPose;val w=(terrain.width/scale).roundToInt();val h=(terrain.height/scale).roundToInt()
        fun at(x:Float,y:Float)=CameraMath.anchor(pose,w,h,1.0,x/scale,(y+terrain.topExtra)/scale,0.0)?.let{doubleArrayOf(it.mx,it.my)}
        return listOf(at(c[0],c[1])?:return null,at(c[2],c[1])?:return null,at(c[2],c[3])?:return null,at(c[0],c[3])?:return null)
    }
    /** The north-up box around the frame, clamped to New Zealand. */
    private fun frameBounds():TileLoader.Bounds?{
        val corners=frameCorners()?:return null
        val west=max(165.0,corners.minOf{it[0]}*360-180);val east=min(180.0,corners.maxOf{it[0]}*360-180)
        val south=max(-49.0,CameraMath.latitude(corners.maxOf{it[1]}));val north=min(-33.0,CameraMath.latitude(corners.minOf{it[1]}))
        return if(west<east&&south<north)TileLoader.Bounds(west,south,east,north)else null
    }
    /** The brush outline under the finger while painting (draws only; touches pass through). */
    private class BrushCursor(context:android.content.Context):View(context){
        private val ring=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=2.5f*context.resources.displayMetrics.density}
        private val halo=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;color=0x99000000.toInt();strokeWidth=4.5f*context.resources.displayMetrics.density}
        var color=android.graphics.Color.WHITE;set(v){field=v;invalidate()}
        private var x=0f;private var y=0f;private var r=0f;private var on=false
        init{isClickable=false;isFocusable=false;importantForAccessibility=IMPORTANT_FOR_ACCESSIBILITY_NO}
        fun show(x:Float,y:Float,r:Float){this.x=x;this.y=y;this.r=r;on=true;invalidate()}
        fun hide(){on=false;invalidate()}
        override fun onDraw(canvas:android.graphics.Canvas){if(!on)return;canvas.drawCircle(x,y,r,halo);ring.color=color;canvas.drawCircle(x,y,r,ring)}
        override fun onTouchEvent(event:android.view.MotionEvent)=false
    }

    // ---- Save as PDF: the framed area on the chosen page, from map tiles at print resolution. ----
    private val pdfRequest=4302
    private class PendingPdf(val pieces:List<PrintMap.Piece>,val plan:PrintMap.Plan,val frame:PdfLayout.Frame,val title:String,val paper:String,val landscape:Boolean,val base:MapSettings.Base,val declination:Double?)
    private var pendingPdf:PendingPdf?=null
    private val magnetic by lazy{runCatching{MagneticModel(activity.assets.open("wmm/WMM2025.COF").bufferedReader().use{it.readText()})}.getOrNull()}
    private fun savePdf(bounds:TileLoader.Bounds,title:String){
        val corners=frameCorners()?:error("Move the frame over New Zealand.")
        val paper=if(pageSize==CUSTOM)"A4" else pageSize
        val view=frame!!;val px=view.corners()
        val wide=if(pageSize==CUSTOM)px[2]-px[0]>px[3]-px[1] else landscape
        val base=loader.mapSettings.state.base
        // The frame as on screen: centre, width along its top edge, and the map's turn.
        val cx=corners.sumOf{it[0]}/4;val cy=corners.sumOf{it[1]}/4
        val width=hypot(corners[1][0]-corners[0][0],corners[1][1]-corners[0][1]);val height=hypot(corners[3][0]-corners[0][0],corners[3][1]-corners[0][1])
        val latitude=CameraMath.latitude(cy);val widthMeters=width*40_075_016.686*cos(Math.toRadians(latitude))
        val bearing=terrain.cameraPose.bearing.toDouble()
        val (pw,_)=PdfLayout.pageSize(paper,wide)
        // Tiles for the north-up box around the (possibly turned) frame, at print resolution.
        val boxWidth=(bounds.east-bounds.west)/360
        // High quality: at the tiles' own size (never resized), with room for a large frame before
        // detail drops, NZ Topo lossless. Standard: 400 dpi JPEG, a smaller file.
        val high=prefs.getBoolean("pdfHigh",true)
        val plan=if(high)PrintMap.plan(bounds,boxWidth/width*pw,loader.printMaxZoom(base),dpi=PrintMap.PDF_DPI,maxTiles=2500,maxPixels=100_000_000,native=true)
            else PrintMap.plan(bounds,boxWidth/width*pw,loader.printMaxZoom(base),dpi=PrintMap.PDF_DPI,maxTiles=1600,maxPixels=64_000_000)
        val lossless=high&&base==MapSettings.Base.TOPO
        val declination=if(prefs.getBoolean("magneticGrid",false))magnetic?.declination(latitude,cx*360-180,MagneticModel.year(System.currentTimeMillis())) else null
        val route=routes?.state?.points.orEmpty()
        val cancelled=java.util.concurrent.atomic.AtomicBoolean()
        val dialog=Popups.dialog(activity,"Export PDF","Preparing the map…",buttons=listOf(Popups.Button("Cancel"){cancelled.set(true)}),cancelable=false);val status=dialog.message
        Thread{
            val dir=pdfPieces.also{it.deleteRecursively()}
            val pieces=runCatching{PrintMap.renderPieces(plan,{z,x,y->if(cancelled.get())null else loader.printTile(base,z,x,y,lossless)},route,(plan.width/(boxWidth/width*pw)*2.2).toFloat(),dir,lossless,if(high)PrintMap.PHOTO_QUALITY else 90){i,n->
                if(i%4==0)activity.runOnUiThread{status.text=String.format(java.util.Locale.ROOT,"Preparing the map · %d%%",i*100/max(1,n))}
                !cancelled.get()}}.getOrNull()
            activity.runOnUiThread{
                dialog.dismiss()
                if(pieces==null){dir.deleteRecursively();if(!cancelled.get())Popups.toast(activity,"Could not prepare the map.",true);return@runOnUiThread}
                pendingPdf=PendingPdf(pieces,plan,PdfLayout.Frame(cx,cy,width,height,bearing,widthMeters),title,paper,wide,base,declination)
                val intent=android.content.Intent(android.content.Intent.ACTION_CREATE_DOCUMENT).apply{addCategory(android.content.Intent.CATEGORY_OPENABLE);type="application/pdf";putExtra(android.content.Intent.EXTRA_TITLE,title.replace(Regex("[\\\\/:*?\"<>|]"),"_")+".pdf")}
                runCatching{activity.startActivityForResult(intent,pdfRequest)}.onFailure{Popups.toast(activity,"No file picker is available.",true)}
            }
        }.apply{name="RidgelinePdf"}.start()
    }
    /** The map's JPEG pieces while a PDF is being saved. */
    private val pdfPieces get()=java.io.File(activity.cacheDir,"pdf-pieces")
    private fun writePdf(uri:android.net.Uri){
        val job=pendingPdf?:return;pendingPdf=null
        Thread{
            val ok=runCatching{
                activity.contentResolver.openOutputStream(uri)!!.buffered().use{PdfLayout.write(it,job.pieces,job.plan,job.frame,job.paper,job.landscape,PdfLayout.attribution(job.base),job.declination)}
            }.isSuccess
            pdfPieces.deleteRecursively()
            activity.runOnUiThread{Popups.toast(activity,if(ok)"PDF saved" else "Could not save the PDF.",false)}
        }.start()
    }
    fun pdfResult(request:Int,result:Int,data:android.content.Intent?){
        if(request!=pdfRequest)return
        val uri=data?.data
        if(result!=Activity.RESULT_OK||uri==null){pendingPdf=null;Thread{pdfPieces.deleteRecursively()}.start();return}
        writePdf(uri)
    }
    private companion object{
        /** As the route and track bars (NativeSheet): the grip row, and how far down a drag may start. */
        const val GRIP_DP=28;const val DRAG_ZONE_DP=114
        /** The paint hint's top: below the layers button (52 + 34) on the map. */
        const val PAINT_HINT_TOP_DP=96
        /** The Te Araroa page's tall stop: its content up to this much of the screen. */
        const val TALL_FRACTION=.86f
        const val CUSTOM="Custom"
        /** Half the width of a corridor painted along a route. */
        const val ROUTE_HALF_WIDTH=500.0}
}

/** A detail card's mark: its colour as a dot, or as the brush loaded with it. The brush is
 * larger than the view and drawn over its edges (the card does not clip), so cards keep their size. */
private class DetailMark(context:android.content.Context,private val colour:Int):View(context){
    var brush=false;set(on){if(field!=on){field=on;invalidate()}}
    private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    private val path=android.graphics.Path()
    override fun onDraw(canvas:android.graphics.Canvas){
        val cx=width/2f;val cy=height/2f
        if(!brush){paint.color=colour;canvas.drawCircle(cx,cy,min(cx,cy),paint);return}
        val d=resources.displayMetrics.density
        canvas.save();canvas.translate(cx,cy);canvas.rotate(-45f);canvas.scale(d,d)
        // Along x: the bristles' tip at -15, the handle's end at 13.
        paint.color=NativeUi.ink;path.rewind();path.moveTo(1.3f,-2.3f);path.lineTo(12.7f,-1.7f);path.lineTo(12.7f,1.7f);path.lineTo(1.3f,2.3f);path.close();canvas.drawPath(path,paint);canvas.drawCircle(12.7f,0f,1.7f,paint)
        paint.color=0xff8c9198.toInt();path.rewind();path.moveTo(-2.7f,-3.7f);path.lineTo(2f,-2.7f);path.lineTo(2f,2.7f);path.lineTo(-2.7f,3.7f);path.close();canvas.drawPath(path,paint)
        paint.color=colour;path.rewind();path.moveTo(-2.7f,-4f);path.cubicTo(-6f,-6.4f,-9.5f,-5f,-12f,-2.4f);path.quadTo(-13.2f,-1f,-15.3f,-.6f)
        path.quadTo(-12.6f,3.6f,-9f,4.6f);path.quadTo(-5.4f,5.6f,-2.7f,4f);path.close();canvas.drawPath(path,paint)
        canvas.restore()
    }
}
