package nz.ridgeline.nativeapp

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.text.Html
import android.text.method.LinkMovementMethod
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

class MainActivity:Activity(){
    private lateinit var terrain:TerrainView
    private lateinit var loader:TileLoader
    private lateinit var planner:PlannerUi
    private lateinit var trackSheet:TrackSheet
    private lateinit var location:LocationUi
    private lateinit var offlineUi:OfflineUi
    private lateinit var layersUi:LayersUi
    private var comparePanel:ComparePanel?=null
    /** A tap on the map while comparing: true when it was taken (Compare's add). */
    private var compareTap:(Double,Double,()->Unit)->Boolean={_,_,_->false}
    /** Compare opening over a track: the track's closing leaves a route under it put away. */
    private var compareOpening=false
    private lateinit var mapLayers:MapLayers
    private lateinit var field:FieldUi
    private var capture:CaptureMode?=null
    /** A track kept drawn under a waypoint opened from it. */
    private var keptTrack=false
    /** The trail is loaded: its pages can open (set up once the sheet exists). */
    private var teAraroaReady:(TeAraroa)->Unit={}
    private fun dp(value:Int)=(value*resources.displayMetrics.density+.5f).toInt()
    private fun night(config:android.content.res.Configuration)=(config.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES
    /** Layers > Advanced > Theme: automatic (the phone's dark mode), light or dark. */
    private fun dark(config:android.content.res.Configuration)=when(getSharedPreferences("display",0).getInt("theme",0)){1->false;2->true;else->night(config)}
    /** The phone's status and navigation bars over the app's background, their icons
     * dark on the light theme and light on the dark one (white on white was unreadable). */
    private fun systemBars(){
        val light=!NativeUi.dark
        @Suppress("DEPRECATION") run{window.statusBarColor=if(android.os.Build.VERSION.SDK_INT>=30)android.graphics.Color.TRANSPARENT else NativeUi.paper;window.navigationBarColor=NativeUi.paper}
        if(android.os.Build.VERSION.SDK_INT>=30){
            window.setDecorFitsSystemWindows(false)
            val mask=android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            window.insetsController?.setSystemBarsAppearance(if(light)mask else 0,mask)
        }else @Suppress("DEPRECATION") run{window.decorView.systemUiVisibility=if(light)View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0}
    }
    /** The app follows the phone's dark mode, also when it changes while open. */
    override fun onConfigurationChanged(config:android.content.res.Configuration){
        super.onConfigurationChanged(config)
        // Not while the app is being used (the phone's own evening switch closed it mid-route): on
        // the next return to it with nothing open.
        themeChanged=dark(config)!=NativeUi.dark
    }
    /** Nothing open or under way that starting again would close. */
    private fun idle()=!busy()&&!planner.controller.state.drawing&&!trackSheet.visible&&!offlineUi.showing&&!field.open&&comparePanel?.showing!=true
    private fun busy()=DownloadKeeper.running||Recorder.state!=Recorder.State.IDLE
    /** Layers > Theme: now, or once a download or recording that a restart would stop is over. */
    internal fun chooseTheme(){
        if(dark(resources.configuration)==NativeUi.dark)return
        if(busy()){themeChanged=true;Popups.toast(this,"The theme changes once the ${if(DownloadKeeper.running)"download" else "recording"} is finished and the app is opened again.",true)}
        else restartForTheme()
    }
    private var resumed=false
    private var themeChanged=false
    /** A new theme: every view takes its colours when built, so the app starts again on
     * them, where the map was. A fresh start, not recreate(): tearing the map's renderer
     * and loader threads down and up again in one process crashed. */
    internal fun restartForTheme(){
        if(::terrain.isInitialized)terrain.savePose(true)
        startActivity(android.content.Intent.makeRestartActivityTask(android.content.ComponentName(this,MainActivity::class.java)))
        @Suppress("DEPRECATION") overridePendingTransition(0,0)
        Runtime.getRuntime().exit(0)
    }
    override fun onCreate(state:Bundle?){
        NativeUi.dark=dark(resources.configuration)
        super.onCreate(state)
        terrain=TerrainView(this)
        val root=FrameLayout(this)
        val mapHost=FrameLayout(this)
        root.addView(mapHost,FrameLayout.LayoutParams(-1,-1));tipsHost=mapHost
        mapHost.addView(terrain,FrameLayout.LayoutParams(-1,-1))
        // Everything keeps clear of the system's bars; the map alone runs on up behind the status
        // bar, under a soft fade of the app's background that keeps the clock readable.
        root.clipToPadding=false;root.clipChildren=false;mapHost.clipChildren=false
        val fade=View(this).apply{importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
            background=android.graphics.drawable.GradientDrawable(android.graphics.drawable.GradientDrawable.Orientation.TOP_BOTTOM,intArrayOf((NativeUi.paper and 0xffffff) or (0xD8 shl 24),(NativeUi.paper and 0xffffff) or (0x90 shl 24),NativeUi.paper and 0xffffff))}
        mapHost.addView(fade,FrameLayout.LayoutParams(-1,0,Gravity.TOP))
        fun behindBar(top:Int){
            if(terrain.topExtra==top)return
            terrain.topExtra=top
            terrain.layoutParams=FrameLayout.LayoutParams(-1,-1).apply{topMargin=-top}
            fade.layoutParams=FrameLayout.LayoutParams(-1,top+dp(8),Gravity.TOP).apply{topMargin=-top}
        }
        root.setOnApplyWindowInsetsListener{view,insets->if(android.os.Build.VERSION.SDK_INT>=30){val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout());view.setPadding(bars.left,bars.top,bars.right,bars.bottom);behindBar(bars.top)}else{view.setPadding(insets.systemWindowInsetLeft,insets.systemWindowInsetTop,insets.systemWindowInsetRight,insets.systemWindowInsetBottom)};insets}
        val status=TextView(this).apply{
            text="Loading map…"
            textSize=11f
            setPadding(dp(8),dp(5),dp(8),dp(5))
            background=NativeUi.background(this@MainActivity,NativeUi.glass,14)
            setTextColor(NativeUi.ink)
        }
        // Small notes at the top of the map, one under another: loading and
        // connection messages, and "Drawing route" while a route is drawn.
        topNotes=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER_HORIZONTAL}
        topNotes.addView(status,LinearLayout.LayoutParams(-2,-2))
        mapHost.addView(topNotes,FrameLayout.LayoutParams(-2,-2,Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply{topMargin=dp(62)})
        // A missing source (no connection): shown once, for a few seconds, then
        // not again until the phone's connection comes back.
        val hideFailure=Runnable{status.visibility=View.GONE}
        terrain.onStatus={message->
            val failure=message.startsWith("Terrain load failed")||message=="Imagery metadata unavailable"
            if(!(failure&&failureShown)){
                if(failure){failureShown=true;status.removeCallbacks(hideFailure);status.postDelayed(hideFailure,FAILURE_MILLIS)}
                if(status.text.toString()!=message)status.text=message;status.visibility=if(message.isEmpty())View.GONE else View.VISIBLE
            }
        }
        runCatching{getSystemService(android.net.ConnectivityManager::class.java)?.registerDefaultNetworkCallback(network)}
        val attribution=TextView(this).apply{
            text=Html.fromHtml(
                "<a href=\"https://www.linz.govt.nz/data/linz-data/linz-basemaps/data-attribution\">LINZ imagery, elevation &amp; topography · CC BY 4.0 &amp; contributors</a><br>"+
                "Imagery gaps: <a href=\"https://www.arcgis.com/home/item.html?id=10df2279f9684e4a9f6a7f08febac2a9\">Esri World Imagery &amp; contributors</a><br>"+
                "Hunting areas, tracks &amp; huts: <a href=\"https://www.doc.govt.nz/about-us/our-policies-and-profile/copyright/\">Department of Conservation · CC BY 4.0</a>",
                Html.FROM_HTML_MODE_LEGACY)
            textSize=10f;movementMethod=LinkMovementMethod.getInstance()
            setTextColor(NativeUi.ink);setLinkTextColor(NativeUi.ink)
            setPadding(dp(8),dp(4),dp(8),dp(4))
            background=NativeUi.background(this@MainActivity,NativeUi.glass,12);visibility=View.GONE
        }
        // Capacitor compact attribution: an "i" button toggles the credits.
        val info=MapControls.iconButton(this,MapControls.InfoIcon(this),"Show map attribution"){attribution.visibility=if(attribution.visibility==View.VISIBLE)View.GONE else View.VISIBLE}.apply{background=NativeUi.pressable(this@MainActivity,null);elevation=0f}
        val gradientKey=MapControls.gradientKey(this)
        mapHost.addView(gradientKey,FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.END).apply{marginEnd=dp(44);bottomMargin=dp(13)})
        mapHost.addView(attribution,FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.END).apply{marginStart=dp(60);marginEnd=dp(44);bottomMargin=dp(8)})
        mapHost.addView(info,FrameLayout.LayoutParams(dp(36),dp(36),Gravity.BOTTOM or Gravity.END).apply{marginEnd=dp(6);bottomMargin=dp(6)})
        val scale=MapControls.Scale(this)
        mapHost.addView(scale,FrameLayout.LayoutParams(dp(102),dp(20),Gravity.BOTTOM or Gravity.START).apply{marginStart=dp(12);bottomMargin=dp(14)})
        setContentView(root)
        // Behind the status and navigation bars (the root's padding): the app's background.
        root.setBackgroundColor(NativeUi.paper);systemBars()
        // Scripted flyovers for ad footage: debuggable and capture builds only (CaptureMode).
        if(CaptureMode.enabled(this))capture=CaptureMode(this,root,terrain).also{it.register()}
        loader=TileLoader(this,terrain)
        mapLayers=MapLayers(terrain,loader)
        // Te Araroa (bundled): read once off the main thread, then drawn and opened.
        DocSummaries.preload(applicationContext)
        Thread({runCatching{TeAraroa.parse(assets.open("te-araroa/te-araroa.json").bufferedReader().use{it.readText()})}.getOrNull()?.let{t->
            runOnUiThread{if(!isFinishing){mapLayers.teAraroa=t;teAraroaReady(t)}}}},"ridgeline-te-araroa").apply{isDaemon=true}.start()
        Thread({runCatching{mapLayers.printedNames=PrintedNames.parse(assets.open("search/printed-names.txt").bufferedReader().use{it.readText()})}},"ridgeline-printed-names").apply{isDaemon=true}.start()
        terrain.onCamera={loader.cameraChanged();mapLayers.refresh()};terrain.onData={loader.cameraChanged();mapLayers.refresh()}
        planner=PlannerUi(this,root,terrain,loader,mapHost)
        Weather.init(this)
        offlineUi=OfflineUi(this,root,terrain,loader,false).also{it.routes=planner.controller}
        planner.onOffline={layersUi.dismiss();offlineUi.startRegion()}
        planner.savedRegions={list,close->offlineUi.fillSavedRegions(list,close)}
        // Tap a track name for its summary; tap inside a hunting permit area for its details.
        // A tap elsewhere leaves an open summary as it is (it closes with its X).
        trackSheet=TrackSheet(this,root,loader,mapHost)
        // Te Araroa offline: its own bottom bar (OfflineUi), downloading through the sheet's walker data.
        offlineUi.teAraroaData={trackSheet.teAraroa}
        offlineUi.onHighlight={line->planner.highlightTrack(line,null)}
        offlineUi.teAraroaParts={parts,base,done->trackSheet.downloadTaParts(parts,base,done)}
        offlineUi.onUnfinished={planner.setUnfinished(it)}
        // ← on the Te Araroa page returns to the section (or the trail's page) it was opened from.
        trackSheet.onOpenTaOffline={slug->trackSheet.hide();layersUi.dismiss()
            val name=slug?.let{trackSheet.teAraroa?.bySlug?.get(it)?.name}?.let{if(it.length<=24)it else "Back"}?:"Te Araroa"
            offlineUi.openTeAraroa(slug,name){if(slug!=null)trackSheet.showTaSection(slug)else trackSheet.showTeAraroa()}}
        trackSheet.onOpenTrackOffline={line,title->trackSheet.hide();layersUi.dismiss();offlineUi.paintTrack(line,title)}
        // One bottom bar at a time: a track, a route or an offline page opening closes the others.
        offlineUi.onOpened={comparePanel?.hide(false);trackSheet.hide();planner.closeRoute();if(::field.isInitialized)field.hide()}
        // A track or hut tapped over an open route: the route stays open and drawn; the
        // track's × (or Back, top left) returns to it.
        // One opened over an offline page (a track, waypoint or route tapped by mistake): Back
        // (top left) returns to the page with what was painted still there.
        trackSheet.onShown={comparePanel?.hide(false);val offline=offlineUi.detour();if(::field.isInitialized)field.hide()
            if(offline!=null)trackSheet.backTo("Offline maps",offline) else if(planner.parkRoute())trackSheet.backTo{}}
        planner.onRouteSheet={comparePanel?.hide(false);trackSheet.hide();val offline=offlineUi.detour();if(::field.isInitialized)field.hide()
            if(offline!=null)planner.sheet.backTo(again=offline)}
        loader.powerSaving=terrain.powerSaving
        loader.onMeteredDownload={mb,answer->Popups.dialog(this,"Use mobile data?","This download is about $mb MB.",cancelable=false,buttons=listOf(
            Popups.Button("Download now"){answer(DataSaver.Choice.NOW)},Popups.Button("Wait for Wi-Fi",Popups.Kind.PRIMARY){answer(DataSaver.Choice.WIFI)}))}
        trackSheet.onLine={line,part->planner.highlightTrack(line,part)}
        trackSheet.onHeights={line,values->planner.trackHeights(line,values)};planner.trackSpans={trackSheet.shownSpans()}
        planner.onGradient={gradientKey.visibility=if(it)android.view.View.VISIBLE else android.view.View.GONE}
        trackSheet.gradient(loader.mapSettings.state.gradient);planner.gradientChanged()
        // Not while Compare is up: the route Compare was opened over stays put away under it.
        trackSheet.onClosed={if(comparePanel?.showing!=true&&!compareOpening)planner.returnToRoute();planner.relayout()}
        trackSheet.onPoint={terrain.inspect(it)}
        trackSheet.onHut={mapLayers.hutRing(it)}
        trackSheet.onRange={terrain.rangeMarkers(it)}
        trackSheet.mapLine={name,at,callback->mapLayers.trackLine(name,at,callback)}
        trackSheet.walkRoute={guid,page,callback->mapLayers.walkRoute(guid,page,null,callback=callback)}
        trackSheet.alongLine={corridor,callback->mapLayers.alongLine(corridor,callback)}
        trackSheet.walkOptions={guid,legs,starts,walk,time,doc,callback->mapLayers.walkOptions(guid,legs,starts,walk,time,doc,callback)}
        trackSheet.extendWalk={line,target,callback->mapLayers.extendWalk(line,target,callback)}
        trackSheet.closeWalk={line,target,way,callback->mapLayers.closeWalk(line,target,way,callback)}
        val walkRecords=WalkRecordStore(assets)
        trackSheet.walkRecord={guid,callback->walkRecords.get(guid,callback)}
        trackSheet.followWalk={sections,walk,distance,time,doc,current,callback->mapLayers.followWalk(sections,walk,distance,time,doc,current,callback)}
        // Frame the track once the map has its new size (the sheet resizes it).
        trackSheet.onOfflineDownload={title,cells,base,extra,profiles,progress,done->offlineUi.startCorridor(title,cells,base,extra,profiles,progress,done)}
        trackSheet.onFit={line->mapHost.post{terrain.post{terrain.focus(line,animate=true)}}}
        // Search: DOC walks (by their page's id) and huts open their summaries.
        planner.onPlace={place->
            val at=Coordinate(place.longitude,place.latitude)
            val guid=DocTracks.guidOf(place.link)
            when{
                place.kind=="walk"&&guid!=null->{trackSheet.showWalk(guid,place.name,at,true);true}
                place.kind=="hut"->{trackSheet.showHut(place.name,at);true}
                place.kind=="te-araroa"->{trackSheet.showTeAraroa();true}
                place.kind=="te-araroa-section"->{trackSheet.showTaSection(place.alternatives.firstOrNull().orEmpty());true}
                else->false
            }
        }
        trackSheet.walkInfo={mapLayers.walkInfo(it)}
        // Te Araroa: its pages once the trail is read; a section saved as a route opens in the planner.
        teAraroaReady={trackSheet.teAraroa=it}
        mapLayers.teAraroa?.let{trackSheet.teAraroa=it}
        // Search: "Te Araroa" first for the trail, and its sections by name (all of them
        // when the query names the trail).
        planner.extraResults={query,near->
            val t=trackSheet.teAraroa;val q=query.trim().lowercase()
            if(t==null||q.length<3)emptyList()else{
                val trail=q.contains("araroa");val words=q.replace("te araroa","").replace("araroa","").split(' ').filter{it.length>=3}
                val out=ArrayList<PlaceSearch.Result>()
                fun result(kind:String,name:String,slug:String,p:Coordinate,detail:String,score:Double)=PlaceSearch.Result(PlaceSearch.Place(kind,name,listOf(slug),p.latitude,p.longitude,0.0,detail,""),score,PlaceSearch.distanceKm(near,p.latitude,p.longitude))
                if(trail)t.pointAt(1.0)?.let{out.add(result("te-araroa","Te Araroa","",it,"Cape Reinga to Bluff",1e9))}
                for(s in t.sections){val name=s.name.lowercase()
                    val hit=if(words.isEmpty())trail else words.all{name.contains(it)}
                    if(hit)t.lines(s).firstOrNull()?.firstOrNull()?.let{out.add(result("te-araroa-section",s.name,s.slug,it,if(s.alternative)TeAraroa.optionKind(s).first else "Section ${s.n} · ${s.region}",1e8-s.from))}}
                out.take(if(trail&&words.isEmpty())12 else 6)
            }
        }
        trackSheet.saveRoute={name,line->trackSheet.hide();planner.controller.import(GpxCodec.Imported(name,line))}
        planner.hutAt={x,y->mapLayers.hutAt(x,y)}
        // Another open route (drawn blue) tapped: it becomes the route shown.
        planner.onIdleTap=onIdleTap@{x,y->
          // A tapped hut opens, and slides to the middle of the map above its page.
          fun openHut(name:String,at:Coordinate){trackSheet.showHut(name,at);terrain.pick(x,y){ground->terrain.slideTo(at,ground?.get(2))}}
          fun idleTap(){
            val label=mapLayers.labelAt(x,y)
            val at=label?.let{Coordinate(it.point.x*360-180,CameraMath.latitude(it.point.y))}
            // A hut's dot (not only its name) opens the hut, marked on the map.
            // On NZ Topo, a printed name opens its hut, or the track beside it.
            val printed=if(label==null)mapLayers.printedNameAt(x,y)else null
            val hut=if(label==null)mapLayers.hutAt(x,y)?:printed?.hut?.let{it to printed.at}else null
            // Te Araroa's dots and name: its pages (an index after the key's colon).
            val ta=label?.key?.takeIf{it.startsWith("te-araroa")}
            val taIndex=ta?.substringAfterLast(':')?.toIntOrNull()
            when{
                ta!=null&&ta.startsWith(MapLayers.TA_NAME+":")->trackSheet.showTeAraroa()
                ta!=null&&ta.startsWith(MapLayers.TA_STOP)&&taIndex!=null->trackSheet.showTaStop(taIndex)
                ta!=null&&ta.startsWith(MapLayers.TA_SHOP)&&taIndex!=null->trackSheet.showTaShop(taIndex)
                ta!=null&&ta.startsWith(MapLayers.TA_PLACE)&&taIndex!=null->trackSheet.showTaPlace(taIndex)
                hut!=null->openHut(hut.first,hut.second)
                label!=null&&at!=null&&label.key.startsWith(TopographyStyle.HUT_LABELS+":")->openHut(label.text,at)
                label!=null&&at!=null&&label.ref.isNotEmpty()&&!label.section->trackSheet.showWalk(label.ref,label.text,at)
                // A section under its own name: in the walk the map gives it.
                label!=null&&at!=null->trackSheet.show(label.text.removeSuffix(" (mapped closed)"),at,label.ref.takeIf{label.section})
                // The line itself, not only its name: the track or walk nearest the tap,
                // else Te Araroa's line (first, while one of its pages is open), else the
                // hunting areas there.
                else->terrain.pick(x,y){ground->val hit=printed?.let{doubleArrayOf(it.at.longitude,it.at.latitude)}?:ground?:return@pick
                    val tapped=Coordinate(hit[0],hit[1]);val zoom=terrain.cameraPose.zoom
                    fun tracks(orElse:()->Unit)=mapLayers.trackAt(hit[0],hit[1],zoom){track->when{
                        track!=null&&track.walk->trackSheet.showWalk(track.ref,track.name,tapped)
                        track!=null->trackSheet.show(track.name.removeSuffix(" (mapped closed)"),tapped,track.ref.takeIf{track.section})
                        else->orElse()
                    }}
                    fun hunting(){if(loader.mapSettings.state.hunting)mapLayers.huntingAt(hit[0],hit[1]){areas->HuntingDetails.show(this,areas)}}
                    // The painted "Te Araroa" along the trail: the trail's page.
                    if(mapLayers.teAraroaNameAt(hit[0],hit[1])){trackSheet.showTeAraroa();return@pick}
                    if(trackSheet.inTeAraroa)mapLayers.teAraroaAt(hit[0],hit[1],zoom){slug->if(slug!=null)trackSheet.showTaSection(slug)else tracks(::hunting)}
                    else tracks{mapLayers.teAraroaAt(hit[0],hit[1],zoom){slug->if(slug!=null)trackSheet.showTaSection(slug)else hunting()}}}
            }
          }
            if(comparePanel?.showing==true&&compareTap(x,y){idleTap()})return@onIdleTap
            if(!planner.hasOtherRoutes)idleTap()
            else terrain.pick(x,y){hit->val key=hit?.let{planner.otherRouteAt(Coordinate(it[0],it[1]))}
                if(key!=null){trackSheet.hide();planner.switchTo(key)}else idleTap()}
        }
        planner.onProfilePoint={terrain.inspect(it)}
        layersUi=LayersUi(this,root,terrain,loader,offlineUi){planner.newRoute()}
        layersUi.subscriptionPlan={subscription?.plan()}
        layersUi.coverageKey(loader.cacheCoverage)
        location=LocationUi(this,terrain);mapHost.addView(location.view,1,FrameLayout.LayoutParams(-1,-1))
        // Press and hold for grid references, waypoints, the ruler and track recording (one bar).
        field=FieldUi(this,root,mapHost,terrain,loader,planner)
        field.showWaypoints=loader.mapSettings.state.waypoints
        // A waypoint for a route keeps the route drawn; one tapped over a route has Back to it.
        // A waypoint tapped over a route (or a waypoint being added to it): the route stays open
        // and drawn, its sheet put away; × or Back (top left) returns to it.
        // A waypoint tapped from a track: the track stays drawn, and × or Back returns to its page.
        field.onShown={comparePanel?.hide(false);val track=trackSheet.trackShown()
            trackSheet.hide();val offline=offlineUi.detour();layersUi.dismiss()
            val parked=planner.parkRoute()
            if(offline!=null){if(!field.backTo(offline))offlineUi.dropParked()}
            else if(track!=null){planner.highlightTrack(track.first);keptTrack=true;field.backTo{track.second()}}
            else if(parked&&!field.forRoute)field.backTo{}}
        field.onHidden={if(keptTrack){keptTrack=false;planner.highlightTrack(null)};planner.returnToRoute()}
        field.onCover={cover->planner.onMapCover(cover)}
        field.onInset={terrain.bottomInset=it}
        planner.savedWaypoints={box,close->field.fillWaypoints(box,close)}
        // Waypoints near a track or route: pins on its profile. Routes: Add waypoint (tap the line).
        planner.nearWaypoints={line->field.near(line)}
        planner.chartPinIcon={kind->field.badgeIcon(kind)}
        planner.onPlaceWaypoint={line,back->field.placeOn(line,back)}
        planner.onRouteClosed={field.cancelPlace();Tips.hide()}
        // One-off tips: the first route (below the drawing note), and press and hold (once the
        // app has been opened on a few days; "-e tip press" shows it now in a debug build).
        planner.onRouteStarted={Tips.once(this,mapHost,Tips.ROUTE,"Plan your route","Tap the map to add points. Drag a point to move it, or tap Undo.",104)}
        field.onWaypoints={planner.refreshPins()}
        // While drawing: a small note like the status message; tap it to finish.
        val drawingNote=TextView(this).apply{
            text="Drawing route  ·  Done";textSize=11f;setPadding(dp(10),dp(5),dp(10),dp(5))
            background=NativeUi.background(this@MainActivity,NativeUi.glass,14);setTextColor(NativeUi.ink);visibility=View.GONE
            contentDescription="Drawing route. Tap to finish.";isClickable=true;setOnClickListener{planner.controller.drawing(false)}}
        topNotes.addView(drawingNote,LinearLayout.LayoutParams(-2,-2).apply{topMargin=dp(4)})
        planner.trackWay={from,to,reach,done->mapLayers.followTracks(from,to,reach,done)}
        planner.trackGraph={points,around,done->mapLayers.trackGraph(points,around,done)}
        planner.onFollowing={busy->drawingNote.text=if(busy)"Finding the track…" else "Drawing route  ·  Done"}
        planner.onDrawing={drawing->drawingNote.visibility=if(drawing)View.VISIBLE else View.GONE
            // Its tip goes once it has been done, or the drawing is over.
            if(!drawing||planner.controller.state.points.isNotEmpty())Tips.hide(Tips.ROUTE)}
        // Capacitor layout: kea launcher and locate (top left),
        // compass and layers (top right). No zoom buttons: pinch and double-tap zoom.
        val launcher=MapControls.logo(this){layersUi.dismiss();planner.showRoutes()}
        mapHost.addView(launcher,FrameLayout.LayoutParams(dp(44),dp(44),Gravity.TOP or Gravity.START).apply{marginStart=dp(10);topMargin=dp(10)})
        mapHost.addView(location.button,FrameLayout.LayoutParams(dp(44),dp(44),Gravity.TOP or Gravity.START).apply{marginStart=dp(10);topMargin=dp(62)})
        planner.onCreateNew={anchor->field.showCreate(anchor)}
        field.onSprites={mapLayers.sprites("field",it)}
        // While a track records: a chip under Locate (time and distance) that opens its bar.
        mapHost.addView(field.recordChip,FrameLayout.LayoutParams(-2,dp(36),Gravity.TOP or Gravity.START).apply{marginStart=dp(10);topMargin=dp(118)})
        val compass=MapControls.Compass(this){terrain.compass(loader.mapSettings.state.threeD)}
        mapHost.addView(compass,FrameLayout.LayoutParams(dp(34),dp(34),Gravity.TOP or Gravity.END).apply{marginEnd=dp(10);topMargin=dp(10)})
        mapHost.addView(MapControls.iconButton(this,MapControls.LayersIcon(this),"Map layers"){planner.dismissDrawer();layersUi.show()},FrameLayout.LayoutParams(dp(34),dp(34),Gravity.TOP or Gravity.END).apply{marginEnd=dp(10);topMargin=dp(52)})
        // Compare: the elevation of tracks, walks and routes on one scale (Compare.kt); its map
        // button sits under Layers while anything is compared.
        val compare=ComparePanel(this,root,mapHost,loader,terrain).also{comparePanel=it}
        compare.savedRoutes={planner.controller.state.records}
        compare.loadRoute={id,done->planner.controller.loadOther(id,done)}
        compare.onMapCover={planner.onMapCover(it)};compare.onMapInset={terrain.bottomInset=it}
        compare.onLines={planner.highlightCompare(it)}
        // Its search: saved routes, DOC walks (their line read as their page reads it) and Te
        // Araroa sections. A walk with no line of its own opens its page instead.
        compare.search={query,near,routes->
            val words=PlaceSearch.words(query)
            fun matches(name:String):Boolean{val have=PlaceSearch.words(name);return words.isNotEmpty()&&words.all{w->have.any{it.startsWith(w)}}}
            val out=ArrayList<ComparePanel.Hit>()
            for(r in routes.sortedByDescending{it.updatedMillis})if(matches(r.name.ifBlank{"Untitled route"})){
                val km=if(r.lengthMeters>=1000)String.format(java.util.Locale.ROOT,"%.1f km",r.lengthMeters/1000)else"${r.lengthMeters.toInt()} m"
                out.add(ComparePanel.Hit(r.name.ifBlank{"Untitled route"},"Saved route · $km","Route",{cb->planner.controller.loadOther(r.id){cb(it?.points)}},{planner.switchTo(r.id)}))}
            PlaceSearch.get(assets)?.search(query,near,30)?.forEach{res->val p=res.place;val guid=DocTracks.guidOf(p.link)
                if(p.kind=="walk"&&guid!=null){
                    val at=Coordinate(p.longitude,p.latitude)
                    out.add(ComparePanel.Hit(p.name,listOf("Walk",p.detail).filter{it.isNotBlank()}.joinToString(" · "),"Walk",{cb->
                        val page=mapLayers.walkInfo(guid)?.page?:"https://www.doc.govt.nz/link/${guid.replace("-","")}.aspx"
                        mapLayers.walkRoute(guid,page){route,_,docPaths,overview->cb(runCatching{WalkRoutes.walkLine(route,docPaths,overview?.distance.orEmpty())}.getOrNull()?.takeIf{it.size>=2})}
                    },{trackSheet.showWalk(guid,p.name,at,true)}))}}
            trackSheet.teAraroa?.let{t->if(query.trim().length>=3){var n=0
                for(sec in t.sections){if(n>=5)break;if(!matches(sec.name)&&!matches("Te Araroa ${sec.name}"))continue;n++
                    out.add(ComparePanel.Hit("Te Araroa: ${sec.name}","Te Araroa · ${sec.region}","Section",{cb->cb(t.line(sec).takeIf{it.size>=2}?:t.lines(sec).maxByOrNull{it.size})},{trackSheet.showTaSection(sec.slug)}))}}}
            out
        }
        // Its × brings back a route it was opened over (as a track's × does).
        compare.onClosed={planner.returnToRoute();planner.relayout()}
        // Compare takes the place of the page it was opened from; its Back returns there.
        fun openCompare(){layersUi.dismiss();planner.dismissDrawer()
            if(compare.showing){compare.show(null);return}
            var back:(()->Unit)?=trackSheet.pageAgain()
            if(trackSheet.visible){compareOpening=true;try{trackSheet.hide()}finally{compareOpening=false}}
            if(planner.parkRoute()&&back==null)back={planner.returnToRoute();planner.relayout()}
            if(back==null)back=offlineUi.detour()
            if(::field.isInitialized)field.hide()
            compare.show(back)}
        fun addCompare(name:String,kind:String,line:List<Coordinate>,range:Pair<Double,Double>?){
            if(line.size<2)return
            val result=CompareStore.add(this,name,kind,line,range);compare.added(result);openCompare()}
        trackSheet.onCompare={name,kind,line,range->addCompare(name,kind,line,range)}
        // On the compare page, a track, walk or Te Araroa section tapped on the map joins the
        // comparison (its line looked up out of sight); anything else opens as usual.
        compareTap=compareTap@{x,y,orElse->
            val label=mapLayers.labelAt(x,y)
            val at=label?.let{Coordinate(it.point.x*360-180,CameraMath.latitude(it.point.y))}
            val ta=label?.key?.takeIf{it.startsWith("te-araroa")}
            if(ta!=null||(label!=null&&label.key.startsWith(TopographyStyle.HUT_LABELS+":"))||(label==null&&mapLayers.hutAt(x,y)!=null))return@compareTap false
            val printed=if(label==null)mapLayers.printedNameAt(x,y)else null
            if(printed?.hut!=null)return@compareTap false
            fun quietly(name:String,open:()->Unit){
                val take:(String,String,List<Coordinate>)->Unit={n,kind,line->if(compare.showing)compare.added(CompareStore.add(this,n,kind,line,null))}
                trackSheet.quiet=take
                Popups.toast(this,"Adding ${name.removeSuffix(" (mapped closed)")} to Compare…")
                open()
                // No line found (still loading, or none): let it go.
                root.postDelayed({if(trackSheet.quiet===take){trackSheet.quiet=null;Popups.toast(this,"Couldn't find that line. Open it and tap Compare.")}},10000)
            }
            fun section(slug:String){val t=trackSheet.teAraroa?:return;val sec=t.bySlug[slug]?:return
                val line=t.line(sec).takeIf{it.size>=2}?:t.lines(sec).maxByOrNull{it.size}?:return
                compare.added(CompareStore.add(this,"Te Araroa: ${sec.name}","Section",line,null))}
            when{
                label!=null&&at!=null&&label.ref.isNotEmpty()&&!label.section->quietly(label.text){trackSheet.showWalk(label.ref,label.text,at)}
                label!=null&&at!=null->quietly(label.text){trackSheet.show(label.text.removeSuffix(" (mapped closed)"),at,label.ref.takeIf{label.section})}
                else->terrain.pick(x,y){ground->val hit=printed?.let{doubleArrayOf(it.at.longitude,it.at.latitude)}?:ground?:return@pick
                    val tapped=Coordinate(hit[0],hit[1]);val zoom=terrain.cameraPose.zoom
                    mapLayers.trackAt(hit[0],hit[1],zoom){track->when{
                        track!=null&&track.walk->quietly(track.name){trackSheet.showWalk(track.ref,track.name,tapped)}
                        track!=null->quietly(track.name){trackSheet.show(track.name.removeSuffix(" (mapped closed)"),tapped,track.ref.takeIf{track.section})}
                        else->mapLayers.teAraroaAt(hit[0],hit[1],zoom){slug->if(slug!=null)section(slug)else orElse()}
                    }}}
            }
            true
        }
        planner.onCompare={name,line,range->addCompare(name,"Route",line,range)}
        mapHost.addView(CompareMapButton(this){openCompare()},FrameLayout.LayoutParams(dp(34+CompareMapButton.OVERHANG),dp(34+CompareMapButton.OVERHANG),Gravity.TOP or Gravity.END).apply{marginEnd=dp(10-CompareMapButton.OVERHANG);topMargin=dp(94-CompareMapButton.OVERHANG)})
        // Keep the scale bar, "i" and credits clear of the route sheet's top edge; the scale
        // bar is hidden with a sheet at its full stop (over 70% of the map).
        // They ride on the sheet's top edge as it moves (a translation: no relayout).
        trackSheet.onCover={cover->planner.onMapCover(cover)}
        var covered=0
        fun cover(cover:Int){for(view in listOf(scale,info,attribution,gradientKey))view.translationY=-cover.toFloat();val hideScale=cover>mapHost.height*.7f;if(scale.tag!=hideScale){scale.tag=hideScale;for(view in listOf(scale,gradientKey))view.animate().alpha(if(hideScale)0f else 1f).setDuration(150).start()};terrain.cover(cover)}
        planner.onMapCover={covered=it;if(!lock.active)cover(it)}
        // The phone locked while recording: the map over its lock screen (LockPage).
        lock=LockPage(this,root,mapHost,terrain,loader.mapSettings,field.waypoints,location,listOf(terrain,location.view,scale)){
            paywall?.showing!=true&&!planner.controller.state.drawing&&!Popups.asking()}
        var insetBefore=-1
        lock.onCover={if(insetBefore<0)insetBefore=terrain.bottomInset;terrain.bottomInset=it;cover(it)}
        lock.onGone={if(insetBefore>=0)terrain.bottomInset=insetBefore;insetBefore=-1;cover(covered)}
        // Framing a track or route uses the map above the sheet's stop.
        trackSheet.onInset={terrain.bottomInset=it}
        // Offline bars move the map and its controls as the route and track bars do.
        offlineUi.onCover={cover->planner.onMapCover(cover)}
        offlineUi.onInset={terrain.bottomInset=it}
        planner.onMapInset={terrain.bottomInset=it}
        // Android redraws (and recomposites) the controls layer whenever a view
        // changes. While moving, the scale bar updates at most 4 times a second,
        // plus once when the camera settles; the compass only when the bearing changes.
        var scaleAt=0L
        val settleScale=Runnable{scaleAt=android.os.SystemClock.uptimeMillis();scale.update(terrain.cameraPose)}
        fun updateChrome(){
            compass.bearing=terrain.bearing;lock.turned(terrain.bearing)
            val now=android.os.SystemClock.uptimeMillis()
            scale.removeCallbacks(settleScale)
            if(!terrain.gestureInProgress||now-scaleAt>=250){scaleAt=now;scale.update(terrain.cameraPose)}
            scale.postDelayed(settleScale,300)
        }
        updateChrome()
        terrain.onCamera={updateChrome();location.camera();loader.cameraChanged();mapLayers.refresh();planner.cameraChanged()}
        loader.mapSettings.onChange={before,after->field.showWaypoints=after.waypoints;if(before.gradient!=after.gradient){planner.gradientChanged();trackSheet.gradient(after.gradient)};terrain.maxZoom=if(after.base==MapSettings.Base.TOPO)16.0 else 19.0;if(before.threeD!=after.threeD)terrain.dimension(after.threeD);loader.changeMapStyle(before,after);mapLayers.refresh()}
        loader.externalDiagnostics={mapLayers.snapshot()}
        if(!loader.mapSettings.state.threeD)terrain.dimension(false)
        if(loader.mapSettings.state.base==MapSettings.Base.TOPO)terrain.maxZoom=16.0
        terrain.configure(loader.mapSettings.state)
        setupPaywall(root)
        if(android.os.Build.VERSION.SDK_INT>=33)onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT){if(lock.back())return@registerOnBackInvokedCallback;if(paywall?.showing==true){finish();return@registerOnBackInvokedCallback};if(!layersUi.dismiss()&&!(comparePanel?.back()==true)&&!field.back()&&!trackSheet.back()&&!offlineUi.back()&&!planner.back())leave()}
    }
    override fun dispatchTouchEvent(event:android.view.MotionEvent):Boolean{
        if(event.actionMasked==android.view.MotionEvent.ACTION_DOWN&&::layersUi.isInitialized)layersUi.touchDown(event.rawX,event.rawY)
        return super.dispatchTouchEvent(event)
    }
    override fun onResume(){super.onResume();resumed=true;val overLock=::lock.isInitialized&&lock.resumed();if(!overLock)pressTip()
        if(themeChanged&&idle()){themeChanged=false;if(dark(resources.configuration)!=NativeUi.dark){restartForTheme();return}}
        DownloadKeeper.inFront=true;if(::location.isInitialized)location.resume()
        if(paywall?.showing!=true)mapActive(true);if(::mapLayers.isInitialized)mapLayers.setActive(true);if(::planner.isInitialized)planner.resume();if(::field.isInitialized)field.resume()
        if(overLock){location.here();return}
        // A subscription that ended (or started on another phone) is found on each return to the app.
        subscription?.refresh()
        // Offline downloads' weather, brought up to date while there is signal.
        if(::offlineUi.isInitialized)offlineUi.refreshWeather()}
    @Deprecated("Legacy Android back dispatch")
    // API 33+ uses the OnBackInvokedDispatcher registered in onCreate above.
    @android.annotation.SuppressLint("GestureBackNavigation")
    override fun onBackPressed(){if(::lock.isInitialized&&lock.back())return;if(paywall?.showing==true){finish();return};if((!::layersUi.isInitialized||!layersUi.dismiss())&&comparePanel?.back()!=true&&(!::field.isInitialized||!field.back())&&(!::trackSheet.isInitialized||!trackSheet.back())&&(!::offlineUi.isInitialized||!offlineUi.back())&&(!::planner.isInitialized||!planner.back()))leave()}
    /** Back with nothing left to close: the app goes to the background as it is. */
    private fun leave(){if(DownloadKeeper.running)moveTaskToBack(true)else finish()}
    override fun onRequestPermissionsResult(request:Int,permissions:Array<out String>,grants:IntArray){super.onRequestPermissionsResult(request,permissions,grants)
        if(::location.isInitialized&&grants.any{it==android.content.pm.PackageManager.PERMISSION_GRANTED})location.permission(request)
        if(::field.isInitialized){if(grants.any{it==android.content.pm.PackageManager.PERMISSION_GRANTED})field.permission(request)else field.permissionDenied(request)}}
    override fun onActivityResult(request:Int,result:Int,data:android.content.Intent?){super.onActivityResult(request,result,data);if(::field.isInitialized)field.result(request,result,data);if(::planner.isInitialized)planner.result(request,result,data);if(::offlineUi.isInitialized)offlineUi.result(request,result,data)}
    override fun onPause(){resumed=false;capture?.stop();if(::mapLayers.isInitialized)mapLayers.setActive(false);DownloadKeeper.inFront=false;if(::location.isInitialized)location.pause();if(::planner.isInitialized)planner.pause();if(::field.isInitialized)field.pause();if(::terrain.isInitialized)terrain.setActive(false);if(::loader.isInitialized)loader.setActive(false);super.onPause();if(::lock.isInitialized)lock.paused()}
    override fun onTrimMemory(level:Int){
        super.onTrimMemory(level)
        if(level==android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW||level==android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL||level>=android.content.ComponentCallbacks2.TRIM_MEMORY_BACKGROUND){
            if(::loader.isInitialized)loader.memoryPressure();if(::terrain.isInitialized)terrain.memoryPressure()
        }
    }
    private var paywall:PaywallUi?=null
    private var subscription:Subscription?=null
    private fun mapActive(on:Boolean){if(::terrain.isInitialized)terrain.setActive(on);if(::loader.isInitialized)loader.setActive(on)}
    /** The whole app is a subscription (release builds): the paywall over the map until Google
     * Play confirms one, or one confirmed in the last 7 days (out of signal). While it shows,
     * the map stops drawing and loading. Test builds show it, with sample prices, only for
     * screenshots ("-e paywall preview"). */
    private fun setupPaywall(root:FrameLayout){
        if(!BuildConfig.PAYWALL){
            // The buttons say what they would do (the screenshot run taps each one).
            if(intent?.getStringExtra("paywall")=="preview")paywall=PaywallUi(this,root).also{p->p.plans(SubscriptionPlans.sample())
                p.onBuy={p.note("Preview: ${it.name} purchase")};p.onRestore={p.note("Preview: restore")};p.show();mapActive(false)}
            return
        }
        if(capture!=null)return
        lateinit var s:Subscription
        fun showPaywall(){
            val p=paywall?:PaywallUi(this,root).also{p->paywall=p
                p.onBuy={s.buy(it)};p.onRestore={s.refresh(true)};p.onRetry={s.loadPlans()}}
            if(!p.showing){if(::lock.isInitialized)lock.leave();p.plans(null);p.show();s.loadPlans();mapActive(false)}
        }
        s=Subscription(this,
            onAccess={open->if(open){if(paywall?.showing==true){paywall?.hide();if(resumed)mapActive(true)}}else showPaywall()},
            onPlans={paywall?.plans(it)},
            onNote={paywall?.note(it)})
        subscription=s
        // Google Play is asked in onResume (at launch and on each return).
        if(!s.trusted())showPaywall()
    }
    private lateinit var topNotes:LinearLayout
    private lateinit var lock:LockPage
    private lateinit var tipsHost:FrameLayout
    private val pressTipRun=Runnable{if(resumed&&::field.isInitialized&&!planner.drawerOpen())Tips.once(this,tipsHost,Tips.PRESS,"Tip","Press and hold anywhere on the map to see its height and grid reference.",null)}
    private fun pressTip(){
        Tips.opened(this)
        val forced=intent?.getStringExtra("tip")=="press"&&(applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE)!=0
        if(forced)getSharedPreferences("tips",MODE_PRIVATE).edit().remove(Tips.PRESS).apply()
        if((forced||Tips.pressDue(this))&&::tipsHost.isInitialized){tipsHost.removeCallbacks(pressTipRun);tipsHost.postDelayed(pressTipRun,if(forced)3000 else 8000)}
    }
    /** A connection failure note was shown: not again until the connection returns. */
    @Volatile private var failureShown=false
    private val network=object:android.net.ConnectivityManager.NetworkCallback(){
        override fun onAvailable(n:android.net.Network){failureShown=false}
    }
    private companion object{const val FAILURE_MILLIS=4000L}
    override fun onDestroy(){subscription?.close();capture?.close();if(::field.isInitialized)field.close();runCatching{getSystemService(android.net.ConnectivityManager::class.java)?.unregisterNetworkCallback(network)};if(::trackSheet.isInitialized)trackSheet.close();if(::mapLayers.isInitialized)mapLayers.close();if(::planner.isInitialized)planner.close();if(::loader.isInitialized)loader.close();if(::terrain.isInitialized)terrain.close();super.onDestroy()}
}
