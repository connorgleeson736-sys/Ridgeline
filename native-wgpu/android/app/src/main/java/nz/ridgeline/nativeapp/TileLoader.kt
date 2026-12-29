package nz.ridgeline.nativeapp

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import okhttp3.*
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.*

private typealias Dem = DemSampling.Raster

internal class TileHttpException(val code:Int):IOException("Provider HTTP $code")

/** Native-source prototype; viewport/LOD parity and performance acceptance remain open. */
class TileLoader(private val context: Context, private val view: TerrainView) {
    internal val mapSettings=MapSettings(context)
    private data class Id(val z: Int, val x: Int, val y: Int) {
        fun parent() = Id(z - 1, x / 2, y / 2)
        fun gpu() = GpuUploadQueue.Id(z,x,y)
    }
    private data class Source(val id:Id,val geometry:Boolean)
    /** Wanted tiles that could not load (offline, or finer than a saved region holds): the
     * coarser tile drawn in their place, with its rank. Without them the map fell back to the
     * coarse backdrop (zoom 10 at most): a region saved at Maximum showed zoom 10 imagery and
     * terrain once the view wanted zoom 18 or 19. */
    private val standIns=ConcurrentHashMap<Source,Int>()
    /** Whether the phone holds [id]'s files (a saved region): its photo, or its elevation. */
    private fun savedLocally(id:Id,geometry:Boolean):Boolean=runCatching{
        val urls=if(geometry)DemSampling.footprint(id.z,id.x,id.y,DemSampling.terrainSourceZoom(id.z)).map{linz("elevation",Id(it.z,it.x,it.y),"png")}
            else imagery.inputs(id.z,id.x,id.y).take(1)
        val keys=offline.keysOf(urls).distinct();keys.isNotEmpty()&&offline.existing(keys).size==keys.size
    }.getOrDefault(false)
    /** How deep the saved regions go where (SavedDetail): read from their metadata off the
     * planning thread, again whenever regions change. */
    @Volatile private var savedDetail=SavedDetail.NONE
    private fun refreshSavedDetail(){runCatching{offlineQueries.execute{
        val next=runCatching{SavedDetail.of(offline.metadata())}.getOrNull()?:return@execute
        savedDetail=next;view.post{if(!dead)cameraChanged()}}}}
    /** Wanted tiles finer than the saved regions hold there: their saved ancestor is drawn
     * at once (it reads from the phone), not the coarse backdrop while each fine request
     * waits on the network. With no service a request may take until its timeout (12 s to
     * connect, 15 s to read) to fail; only then did the failure stand-in appear. Online,
     * the fine tile still loads and is drawn over it. */
    private fun addSavedStandIns(ranked:Map<Source,Int>){
        val detail=savedDetail;if(detail.isEmpty())return
        val state=mapSettings.state
        val photo=when(state.base){MapSettings.Base.LINZ->SavedDetail.Kind.AERIAL;MapSettings.Base.TOPO->SavedDetail.Kind.TOPO;else->null}
        for((source,rank)in ranked){
            val kind=if(source.geometry){if(!state.needsElevation())continue;SavedDetail.Kind.ELEVATION}else photo?:continue
            val (z,x,y)=detail.standIn(source.id.z,source.id.x,source.id.y,kind)?:continue
            if(resident(source))continue
            standIns.merge(Source(Id(z,x,y),source.geometry),rank){a,b->minOf(a,b)}
        }
    }
    private fun addStandIn(source:Source,rank:Int){
        // Each failing tile looks up its own nearest saved ancestor: one coarse stand-in must
        // not stand for tiles under it whose finer parents are saved.
        val id=CachedFallback.standIn(source.id.gpu()){savedLocally(Id(it.z,it.x,it.y),source.geometry)}?:return
        if(standIns.putIfAbsent(Source(Id(id.z,id.x,id.y),source.geometry),rank)==null)view.post{cameraChanged()}
    }
    // Automatic HTTP cache is disposable. Saved regions/packs are never evicted here.
    private val preferences=context.getSharedPreferences("display",0)
    // Fixed at the defaults (the sliders left Advanced): 15 moving, 20 still, 2 background.
    @Volatile private var downloadLimits=DownloadLimits.DEFAULT
    fun downloadJobs(mode:DownloadLimits.Mode)=downloadLimits.value(mode)
    fun downloadJobs(mode:DownloadLimits.Mode,value:Int)=setDownloadLimits(downloadLimits.with(mode,value))
    fun resetDownloadJobs()=setDownloadLimits(DownloadLimits.DEFAULT)
    private fun setDownloadLimits(value:DownloadLimits){
        downloadLimits=value.normalized()
        preferences.edit().putInt("downloadMoving",downloadLimits.moving).putInt("downloadStationary",downloadLimits.stationary).putInt("downloadBackground",downloadLimits.background).apply()
        transport.limits(downloadLimits)
    }
    @Volatile private var detailSteps=preferences.getInt("terrainDetail",DetailPolicy.DEFAULT).coerceIn(0,DetailPolicy.MAX) to
        preferences.getInt("imageryDetail",DetailPolicy.DEFAULT).coerceIn(0,DetailPolicy.MAX)
    val terrainDetail get()=detailSteps.first
    val imageryDetail get()=detailSteps.second
    fun detail(geometry:Boolean,value:Int){
        val step=value.coerceIn(0,DetailPolicy.MAX)
        detailSteps=if(geometry)step to imageryDetail else terrainDetail to step
        preferences.edit().putInt(if(geometry)"terrainDetail" else "imageryDetail",step).apply()
        // Settings are part of the immutable plan key. Keep useful resident data.
        runCatching{scheduler.execute{viewRevision++;preparedRevision=-1;clearWarm();cameraChanged()}}
    }
    /** Layers > Advanced: the automatic disk cache, 100 MiB unless changed. */
    val automaticCacheMiB get()=preferences.getInt("automaticCacheMiB",AutomaticCacheBudget.DEFAULT_MIB).coerceIn(0,1000)
    fun automaticCacheMiB(value:Int){preferences.edit().putInt("automaticCacheMiB",value.coerceIn(0,1000)).apply()}
    val automaticCacheBytes=AutomaticCacheBudget.bytes(automaticCacheMiB,context.cacheDir.usableSpace)
    private val preparedBytes=minOf(128L*1024*1024,automaticCacheBytes/8)
    private val escapedBytes=minOf(16L*1024*1024,preparedBytes/4)
    private val compositionBytes=(preparedBytes-escapedBytes)/2
    private val escaped by lazy{HedgedBodyCache(File(context.cacheDir,"native-escaped-v1"),escapedBytes)}
    private val escapedWrites=BoundedWrites("RidgelineSourceCache",8L*1024*1024)
    private val preparedWrites=BoundedWrites("RidgelinePreparedCache",24L*1024*1024)
    // Late shortcuts are adopted by continuation, so waiting longer costs no
    // worker thread; 12 ms lost most races on slow eMMC (63 late wins).
    private val derivedReads=DerivedReadGate(waitMs=40)
    private val httpMetrics=HttpMetrics()
    private val client = OkHttpClient.Builder()
        .cache(if(automaticCacheBytes>0)Cache(File(context.cacheDir, "native-http-v1"), automaticCacheBytes-preparedBytes)else null)
        .dispatcher(Dispatcher().apply{maxRequests=DownloadLimits.HTTP_CAPACITY;maxRequestsPerHost=DownloadLimits.HTTP_CAPACITY})
        .fastFallback(true)
        .eventListenerFactory{httpMetrics.listener(it)}
        .addNetworkInterceptor{httpMetrics.intercept(it)}
        // DOC's hunting areas, track data and pages change rarely but are served
        // with short lifetimes: keep each a day (revalidated by ETag after that).
        .addNetworkInterceptor{chain->val response=chain.proceed(chain.request())
            if((response.isSuccessful||response.isRedirect)&&chain.request().url.toString().let{HuntingAreas.isUrl(it)||DocTracks.isUrl(it)||DocPages.isUrl(it)})response.newBuilder().header("Cache-Control","public, max-age=86400").removeHeader("Pragma").build()else response}
        .connectTimeout(12, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()
    init {
        if(automaticCacheBytes==0L)preparedWrites.submit(1) {
            // No HTTP cache is open and derived stores have a zero write limit.
            for(name in listOf("native-http-v1","native-terrain-v3","native-compositions-v1","native-escaped-v1","native-stored-tiles-v1.bin"))
                runCatching{File(context.cacheDir,name).deleteRecursively()}
        }
    }
    /** Where the overview imagery is served online (map-defaults.json "overviewUrl"; blank: not streamed). */
    internal val overviewBase = context.assets.open("map-defaults.json").use {
        JSONObject(it.readBytes().toString(Charsets.UTF_8)).optString("overviewUrl")
    }
    /** A file on the overview host (shading corrections), or null when not served. */
    private fun hostedFile(path:String)=if(overviewBase.isBlank())null else "${overviewBase.trimEnd('/')}/$path"
    /** The LINZ Basemaps key, compiled in from the build's LINZ_API_KEY. */
    private val key = BuildConfig.LINZ_API_KEY
    private val prepared by lazy{PreparedTerrainCache(File(context.cacheDir,"native-terrain-v3"),preparedBytes-escapedBytes-compositionBytes,"terrain-source-delta1-dem18-grid128-profile-v2:$key")}
    private val preparation=PreparationControl()
    private fun checkPreparation(){preparation.checkpoint();taskContext.get()?.latePrepared()?.let{throw PreparedAvailable(it)}}
    private val geometryDependencies=ThreadLocal<MutableMap<GpuUploadQueue.Id,PreparedTerrainCache.Dependency>>()
    private fun linz(kind: String, id: Id, ext: String): String =
        "https://basemaps.linz.govt.nz/v1/tiles/$kind/WebMercatorQuad/${id.z}/${id.x}/${id.y}.$ext?" +
            (if (kind == "elevation") "pipeline=terrain-rgb&" else "") + "api=$key"
    private val offline=OfflineStore(context)
    private val downloadJobs=Executors.newSingleThreadExecutor()
    // A region download may run for minutes. Read-only UI queries must not
    // enter that executor's FIFO; the reader thread expires while idle.
    private val offlineQueries=ThreadPoolExecutor(0,1,15,TimeUnit.SECONDS,LinkedBlockingQueue<Runnable>())
    private val regionContext=ThreadLocal<String>()
    private val profileContext=ThreadLocal<Boolean>()
    private val regionSources=ThreadLocal<TileTransport.Consumer>()
    @Volatile private var regionPrefetch:OfflinePrefetch?=null
    @Volatile private var downloadLease:TileTransport.Consumer?=null
    private val downloadCancel=java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile var offlineOnly=preferences.getBoolean("offlineOnly",false);private set
    val textureBackend get()=preferences.getInt("textureBackend",0)
    fun textureBackend(mode:Int)=view.textureBackend(mode)
    fun offlineOnly(value:Boolean){offlineOnly=value;preferences.edit().putBoolean("offlineOnly",value).apply();transport.batchDemand{for(task in jobs.values)task.cancel();clearWarm()};synchronized(ready){ready.clear();readyBytes=0};synchronized(decoded){decoded.clear()};cameraChanged()}
    val overviews=OverviewAttachments(context)
    private val attachmentJobs=Executors.newSingleThreadExecutor()
    private val imagery = NativeImagery(context, ::fetch, {z,x,y->linz("aerial",Id(z,x,y),"webp")},overviews,::checkPreparation,::localImage,{mapSettings.state},{file,offset->OverviewStream.tileUrl(overviewBase,file,offset)},::hostedFile,{file,offset->OverviewStream.correctedUrl(overviewBase,file,offset)})
    private val imageryReady=CompletableFuture.runAsync({imagery.initialize()},attachmentJobs)
    fun attachOverview(uri:android.net.Uri,done:(String?)->Unit){attachmentJobs.execute{
        val error=try{overviews.attach(uri);imageryChanged();null}catch(e:Exception){e.message?:"Could not attach imagery ZIP."}
        view.post{if(!dead)done(error)}
    }}
    fun detachOverview(payload:String,done:()->Unit){attachmentJobs.execute{
        val pack=overviews.list().firstOrNull{it.payload==payload}
        overviews.detach(payload);imageryChanged()
        // A pack this app downloaded (not one the user chose) is deleted with it.
        pack?.uri?.let{android.net.Uri.parse(it)}?.takeIf{it.scheme=="file"}?.path?.let{File(it)}?.takeIf{it.parentFile==overviewDir}?.delete()
        view.post{if(!dead)done()}}}
    private val overviewDir get()=File(context.filesDir,"overview-packs")
    /** Whether the overview imagery is served online (streamed, and downloadable whole). */
    val overviewsOnline get()=overviewBase.isNotBlank()
    /** The six original overview ZIPs from where the overview imagery is served, kept on
     * the phone and attached as ZIPs chosen by hand are (each checked against its SHA-256),
     * resuming a partial download. [progress]: bytes so far and in all (UI thread); [done]:
     * an error, or null when all six are attached. */
    fun downloadOverviews(progress:(Long,Long)->Unit,done:(String?)->Unit){attachmentJobs.execute{
        val error=try{
            val files=context.assets.open("overview-archives.json").use{JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("files")}
            val have=overviews.list().map{it.payload}.toSet()
            val todo=(0 until files.length()).map{files.getJSONObject(it)}.filter{it.getString("payload") !in have}
            val total=todo.sumOf{it.getLong("bytes")};var before=0L;var shown=-1L
            val dir=overviewDir.apply{mkdirs()}
            val http=client.newBuilder().cache(null).readTimeout(60,TimeUnit.SECONDS).build()
            for(row in todo){
                val name=row.getString("name");val size=row.getLong("bytes")
                val url=OverviewStream.packUrl(overviewBase,name)?:throw IOException("Overview imagery is not available online.")
                val file=File(dir,name)
                OverviewDownload.fetch(http,url,file,size,{dead}){got->val now=(before+got)*100/max(1L,total)
                    if(now!=shown){shown=now;val b=before+got;view.post{if(!dead)progress(b,total)}}}
                try{overviews.attach(android.net.Uri.fromFile(file))}catch(e:Exception){file.delete();throw e}
                before+=size
            }
            if(todo.isNotEmpty())imageryChanged()
            null
        }catch(e:Exception){e.message?:"Could not download the overview imagery."}
        view.post{if(!dead)done(error)}
    }}
    private val am = context.getSystemService(ActivityManager::class.java)
    private val heapMax=Runtime.getRuntime().maxMemory()
    private val deviceRam=android.app.ActivityManager.MemoryInfo().also{am.getMemoryInfo(it)}.totalMem
    /** The largest RAM cache this phone can hold (the slider's end). */
    val maxRamCacheMiB=RamCacheBudget.maximumMiB(heapMax,deviceRam)
    val recommendedRamCacheMiB=RamCacheBudget.recommended(am.memoryClass,am.isLowRamDevice).coerceAtMost(maxRamCacheMiB)
    /** The RAM tile cache: the most this phone can hold (the slider left Advanced). */
    val ramCacheMiB get()=maxRamCacheMiB
    @Volatile private var ramBudget=RamCacheBudget.split(ramCacheMiB,heapMax,deviceRam)
    fun ramCacheMiB(value:Int){
        val mib=value.coerceIn(0,maxRamCacheMiB)
        preferences.edit().putInt("ramCacheMiB",mib).apply()
        ramBudget=RamCacheBudget.split(mib,heapMax,deviceRam)
        transport.setRamLimit(ramBudget.encoded)
        synchronized(ready){trimReady()}
        synchronized(decoded){trimDecoded()}
    }
    private val imageLimit = if (am.isLowRamDevice) 32 else (am.memoryClass / 2).coerceIn(64, 128)
    private val geometryLimit = (imageLimit/2).coerceIn(16,96)
    private var readyBytes = 0
    private val demLimit get()=(ramBudget.decoded/(256*256*4)).toInt()
    private val ready = LinkedHashMap<Source, ByteBuffer>(16, .75f, true)
    private data class Decoded(val raster:Dem,val dependencies:List<PreparedTerrainCache.Dependency>)
    private val decoded = LinkedHashMap<Id, Decoded>(16, .75f, true)
    private val decoding=SharedDecode<Pair<Id,String>,FloatArray>()
    // Call only while holding the corresponding map monitor. New limits are
    // read under that lock so concurrent insertions cannot restore an old budget.
    private fun trimReady(){while(readyBytes.toLong()>ramBudget.prepared&&ready.isNotEmpty()){
        val first=ready.keys.firstOrNull{it !in wanted}?:ready.keys.first()
        readyBytes-=ready.remove(first)!!.capacity()
    }}
    private fun trimDecoded(){while(decoded.size>demLimit)decoded.remove(decoded.keys.first())}
    @Volatile private var pipelinePauseUntil=0L
    private val taskContext=ThreadLocal<Task>()
    private val sourceRecords=ThreadLocal<MutableMap<String,SourceStamp>>()
    private val jobs = ConcurrentHashMap<Source, Task>()
    private val sequence = AtomicLong()
    private val latePreparedWins=AtomicLong()
    private data class Plan(val ranked:Map<Source,Int>)
    private val plans=DemandPlanCache<DemandPlanKey,Plan>()
    private val planBuffer=ByteBuffer.allocateDirect(512*12).order(ByteOrder.LITTLE_ENDIAN)
    @Volatile private var dead = false
    @Volatile private var active = true
    @Volatile private var wanted = emptySet<Source>()
    @Volatile private var timer: ScheduledFuture<*>? = null
    private val planCadence=PlanCadence()
    private val scheduler = Executors.newSingleThreadScheduledExecutor()
    @Volatile private var warmWanted=emptySet<Source>()
    @Volatile var prepareAhead=false;private set
    fun prepareAhead(value:Boolean){prepareAhead=value;preferences.edit().putBoolean("prepareAhead",value).apply();clearWarm();cameraChanged()}
    /** After the view has loaded and the camera is still, keep coarser parent
     * terrain and imagery (2 and 3 levels up, a few screens wide) resident, so
     * panning lands on covered ground: frames stay in the camera-first path and
     * sharp tiles refine in pauses, as after zooming out and back in. */
    @Volatile var parentPreload=true;private set
    fun parentPreload(value:Boolean){parentPreload=value;preferences.edit().putBoolean("parentPreload",value).apply();clearWarm();cameraChanged()}
    /** Advanced view: tint the terrain by how detailed the stored imagery is
     * (disk cache and saved regions). Off: no work at all. */
    @Volatile var cacheCoverage=preferences.getBoolean("cacheCoverage",false);private set
    fun cacheCoverage(value:Boolean){cacheCoverage=value;preferences.edit().putBoolean("cacheCoverage",value).apply();coverageSnapshot=null;coverageArea=null;if(coverageOverride)return;if(value)updateCoverage()else view.coverage(null,null)}
    /** While the offline painter owns the terrain tint, the stored-detail view waits. */
    @Volatile var coverageOverride=false
        set(value){field=value;coverageArea=null;if(!value){if(cacheCoverage)updateCoverage()else view.coverage(null,null)}}
    /** What is stored on this device (cache and saved regions), built off the UI thread. */
    internal fun storedCoverage(callback:(CacheCoverage)->Unit){
        try{offlineQueries.execute{val c=buildCoverage();coverageSnapshot=android.os.SystemClock.elapsedRealtime() to c;view.post{if(!dead)callback(c)}}}catch(_:java.util.concurrent.RejectedExecutionException){}
    }
    /** Fast: the stored-tile index and saved regions' metadata, no cache scan. */
    private fun buildCoverage()=CacheCoverage().also{c->
        storedReady.await(5,TimeUnit.SECONDS)
        if(client.cache!=null)storedTiles.copyInto(c)
        for(meta in offline.metadata()){
            val cells=meta.cells?.let{PaintedArea.decode(it)}
            if(cells!=null)c.addCells(cells)else c.addRegion(meta.bounds,meta.zoom)
        }
        checkStoredIndex()
    }
    @Volatile private var coverageSnapshot:Pair<Long,CacheCoverage>?=null
    @Volatile private var coverageArea:DoubleArray?=null
    private val coverageBusy=java.util.concurrent.atomic.AtomicBoolean()
    /** Recompute the coverage grid when the camera has moved a quarter of it or
     * changed zoom by more than one level; re-read the cache every 30 s. */
    private fun updateCoverage(){
        if(!cacheCoverage||dead||coverageOverride)return
        val pose=view.planningPose;val cx=(pose.longitude+180)/360;val cy=CameraMath.mercatorY(pose.latitude);val half=8.0/2.0.pow(pose.zoom)
        val area=coverageArea;val stale=coverageSnapshot?.let{android.os.SystemClock.elapsedRealtime()-it.first>30_000}?:true
        if(!stale&&area!=null&&abs(area[0]-cx)<area[2]/4&&abs(area[1]-cy)<area[2]/4&&abs(ln(area[2]/half)/ln(2.0))<1)return
        if(!coverageBusy.compareAndSet(false,true))return
        try{offlineQueries.execute{
            try{
                val snapshot=coverageSnapshot?.takeIf{android.os.SystemClock.elapsedRealtime()-it.first<=30_000}?.second?:buildCoverage().also{c->
                    coverageSnapshot=android.os.SystemClock.elapsedRealtime() to c}
                if(cacheCoverage&&!dead&&!coverageOverride){val grid=snapshot.grid(cx,cy,half);coverageArea=doubleArrayOf(cx,cy,half);view.coverage(grid,doubleArrayOf(cx-half,cy-half,cx+half,cy+half))}
            }finally{coverageBusy.set(false)}
        }}catch(_:java.util.concurrent.RejectedExecutionException){coverageBusy.set(false)}
    }
    /** Power saving (Map layers): no idle preparation or coarser preloading. */
    @Volatile var powerSaving=false
        set(value){field=value;clearWarm();cameraChanged()}
    private val idleWork get()=!powerSaving&&!dataSaving&&(prepareAhead||parentPreload)
    /** On mobile data or a phone's hotspot. */
    @Volatile var metered=false;private set
    /** Map layers' "Save mobile data" (on by itself with the phone's own Data Saver). */
    @Volatile var saveData=preferences.getBoolean("saveData",false);private set
    fun saveData(value:Boolean){saveData=value;preferences.edit().putBoolean("saveData",value).apply();readNetwork()}
    /** Saving now: nothing loaded ahead, new detail waits for the map to stop where something
     * already covers the ground, and tiles kept on the phone are not checked for newer ones. */
    @Volatile var dataSaving=false;private set
    private fun readNetwork(caps:android.net.NetworkCapabilities?=null){
        metered=runCatching{if(caps!=null)!caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)else connectivity?.isActiveNetworkMetered==true}.getOrDefault(false)
        val system=runCatching{connectivity?.restrictBackgroundStatus==android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED}.getOrDefault(false)
        val now=DataSaver.saving(saveData,system,metered)
        if(now!=dataSaving){dataSaving=now;if(!dead){clearWarm();cameraChanged()}}
    }
    /** Asks whether a download of about this many MB may use mobile data (main thread). */
    internal var onMeteredDownload:((Int,(DataSaver.Choice)->Unit)->Unit)?=null
    /** The last download's answer and when it ended: its next part does not ask again. */
    private var lastChoice:Pair<Long,DataSaver.Choice>?=null
    private var previousPose:CameraPose?=null
    private var previousFocus:SurfaceFocus?=null
    private var viewRevision=0L
    private var preparedRevision=-1L
    private var idleWake:ScheduledFuture<*>?=null
    private val predictions=LinkedHashMap<ResourceKey,TileTransport.Consumer>()
    private var predictionAt=0L
    private val predictionRecent=java.util.ArrayDeque<Long>()
    private var predictionCount=0
    private var lastGesture=false
    private var compositionStore:PreparedTerrainCache?=null
    private val compositionLock=Any()
    private fun imageStore():PreparedTerrainCache=synchronized(compositionLock){compositionStore?:PreparedTerrainCache(File(context.cacheDir,"native-compositions-v1"),compositionBytes,"rgba-premultiplied-gap-v2-complete-seam-deshaded-q95:$key:"+preferences.getLong("imageryGeneration",0),256*256*4).also{compositionStore=it}}
    // DEM halo work cannot occupy every imagery worker. Four bounded requests,
    // shared DEM futures, and no per-halo executor multiplication.
    private val geometryWorkers = ThreadPoolExecutor(2,2,0,TimeUnit.MILLISECONDS,PriorityBlockingQueue<Runnable>())
    // A third image decoder where there are cores to spare for it (the drawing keeps its own).
    private val imageThreads=if(Runtime.getRuntime().availableProcessors()>=8&&!am.isLowRamDevice)3 else 2
    private val imageWorkers = ThreadPoolExecutor(imageThreads,imageThreads,0,TimeUnit.MILLISECONDS,PriorityBlockingQueue<Runnable>())
    private val localImages=SharedLocalReads()
    private fun workers(source:Source)=if(source.geometry)geometryWorkers else imageWorkers
    private data class Failure(val attempts:Int,val retryAt:Long)
    private val failures=ConcurrentHashMap<Source,Failure>()
    private fun upload(source:Source,data:ByteBuffer) {
        val id=source.id
        if(source.geometry)view.uploadGeometry(id.z,id.x,id.y,data,plane=data===cartographicPlane)
        else{val coarse=topoCoarse(source);view.uploadImage(id.z,id.x,id.y,data,replace=coarse&&topoDrawn[id]!=null&&topoDrawn[id]!=imagery.topoLow50);if(coarse)topoDrawn[id]=imagery.topoLow50}
    }
    private fun resident(source:Source)=!topoStale(source)&&view.isResident(source.id.gpu(),source.geometry)
    // ---- NZ Topo's coarse tiles (TopoLayers.layer's low50) ----
    /** For each coarse NZ Topo tile drawn: whether it came from Topo50 (the view then at
     * Topo50's zooms) or Topo250. A tile drawn from the other map than the view's now is
     * fetched again; it stays on screen until its replacement is uploaded over it. */
    private val topoDrawn=ConcurrentHashMap<Id,Boolean>()
    private val density get()=context.resources.displayMetrics.density.toDouble()
    private fun topoCoarse(source:Source)=!source.geometry&&mapSettings.state.base==MapSettings.Base.TOPO&&source.id.z<TopoLayers.firstTopo50(mapSettings.state.topoSwitch,density)
    private fun topoStale(source:Source)=topoCoarse(source)&&topoDrawn[source.id]!=imagery.topoLow50
    /** Follows the view across Topo50's first zoom: coarse tiles of the other map leave
     * the memory cache, their downloads stop, and the plan fetches them from the view's map. */
    private fun followTopo(ranked:Map<Source,Int>){
        val state=mapSettings.state
        val low=state.base==MapSettings.Base.TOPO&&(ranked.keys.filter{!it.geometry}.maxOfOrNull{it.id.z}?:0)>=TopoLayers.firstTopo50(state.topoSwitch,density)
        if(low==imagery.topoLow50)return
        imagery.topoLow50=low
        synchronized(ready){val it=ready.entries.iterator();while(it.hasNext()){val row=it.next();if(topoCoarse(row.key)){readyBytes-=row.value.capacity();it.remove()}}}
        for(task in jobs.values)if(topoCoarse(task.source))task.cancel()
    }
    // Provisional terrain interiors currently staged, one owner task per tile.
    private val interiorOwners=ConcurrentHashMap<Source,Task>()
    companion object{
        /** Added to an edit's copy whose download stopped (the original is left as it was). */
        const val UNSAVED=" · unsaved changes"
        /** Share of the Java heap limit in use at which the RAM caches are dropped. */
        const val HEAP_HIGH=.8
        /** Image tiles in one painted download (about 1 GB of aerial imagery). */
        const val MAX_PAINTED_TILES=60_000
        /** The finest tiles a painted area of [bases] takes: NZ Topo alone has no zoom 18. */
        internal fun finestOf(bases:List<MapSettings.Base>)=if(bases.all{it==MapSettings.Base.TOPO})TOPO_MAX_ZOOM else PaintedArea.MAX_DETAIL_ZOOM
        /** Typical file sizes in KB, from LINZ tiles over five tramping areas (zooms 15 to 18). */
        private const val AERIAL_KB=18.0;private const val ELEVATION_KB=66.0
        /** DOC walks saved with one download (their details, lines, pages and alerts). */
        const val MAX_REGION_WALKS=200
        /** DOC walks whose files are asked for together. */
        private const val WALK_BATCH=8
        /** Whether a DOC walk's line runs through the area: a painted cell (or one beside it)
         * or, with no painting, the region's bounds; sampled every ~150 m along the line. */
        internal fun walkInArea(w:DocTracks.WalkLine,b:Bounds,cells:Map<Int,Int>?):Boolean{
            val grid=PaintedArea.GRID.toDouble()
            fun inside(lon:Double,lat:Double):Boolean{
                if(cells==null)return lon in b.west..b.east&&lat in b.south..b.north
                val x=floor((lon+180)/360*grid).toInt();val y=floor(CameraMath.mercatorY(lat)*grid).toInt()
                for(dy in -1..1)for(dx in -1..1)if(PaintedArea.key(x+dx,y+dy) in cells)return true
                return false
            }
            for(path in w.paths)for(i in path.indices){
                val a=path[i];val c=path.getOrNull(i+1)?:a
                val metres=hypot((c.longitude-a.longitude)*cos(Math.toRadians(a.latitude)),c.latitude-a.latitude)*111_320
                val n=maxOf(1,ceil(metres/150).toInt())
                for(k in 0 until n){val t=k.toDouble()/n
                    if(inside(a.longitude+(c.longitude-a.longitude)*t,a.latitude+(c.latitude-a.latitude)*t))return true}
            }
            return false
        }
        /** A walker's extras ask for "$STEP3/12" to report their progress (nothing is fetched). */
        const val STEP="razorback-step:"
        /** Image tiles in one region (was 2,000). */
        const val MAX_REGION_TILES=60_000
        /** Network requests a minute while a region downloads: under LINZ's
         * standard-key limit (1,000 a minute), shared with the visible map. */
        private const val KEEP_BATCH=48
        private const val PARK_MILLIS=1500L
        private val WARM_ORIGINS=listOf("https://basemaps.linz.govt.nz/",if(EsriImagery.key.isEmpty())"https://services.arcgisonline.com/" else EsriImagery.KEYED_ORIGIN)
    }
    // Connection health: when Android's default network changes, pooled
    // connections belong to the old network. Drop them, repeat stalled
    // requests on the new network at once and warm its connections.
    private val connectivity=context.getSystemService(android.net.ConnectivityManager::class.java)
    private val networkLock=Any()
    private var defaultNetwork:android.net.Network?=null
    private val networkCallback=object:android.net.ConnectivityManager.NetworkCallback(){
        override fun onAvailable(network:android.net.Network){
            val changed=synchronized(networkLock){val old=defaultNetwork;defaultNetwork=network;old!=null&&old!=network}
            if(changed&&!dead){backend.networkChanged();if(!offlineOnly)backend.warm(WARM_ORIGINS)}
        }
        override fun onCapabilitiesChanged(network:android.net.Network,caps:android.net.NetworkCapabilities){if(!dead)readNetwork(caps)}
    }
    fun progressiveTerrain(enabled:Boolean){mapSettings.progressiveTerrain(enabled);if(!enabled)for(task in interiorOwners.values.toList())if(interiorOwners.remove(task.source,task))view.clearInterior(task.source.id.gpu(),task.stageToken)}
    private inner class Task(val source:Source,@Volatile var priority:Int,@Volatile var speculative:Boolean=false):Runnable,Comparable<Task>{
        private val order=sequence.getAndIncrement()
        val stageToken=order
        var interiorOffered=false
        var centreReadyAt=0L
        var haloRecorded=false
        private val queued=java.util.concurrent.atomic.AtomicBoolean(false)
        private val finished=java.util.concurrent.atomic.AtomicBoolean(false)
        val consumer=transport.consumer(priority,speculative,imagery=!source.geometry)
        private val imageryGeneration=preferences.getLong("imageryGeneration",0)
        /** The map coarse NZ Topo tiles came from when this started (TileLoader.followTopo). */
        private val topoLow=imagery.topoLow50
        private val terrainMode=mapSettings.state.let{it.threeD to it.needsElevation()}
        val local=localImages.consumer(priority+if(speculative)10000 else 0)
        fun localInput(key:String,read:()->ByteArray?)=local.acquire("$imageryGeneration:$key",read)
        val records=LinkedHashMap<String,SourceStamp>()
        val decodeWait=SharedDecode.Waiter<Pair<Id,String>,FloatArray>()
        @Volatile private var derivedRead:PreparedShortcut?=null
        fun latePrepared()=derivedRead?.takeLate()
        fun derived(read:()->PreparedTerrainCache.Entry?):ByteBuffer? {
            checkPreparation()
            val shortcut=derivedRead?:PreparedShortcut(derivedReads.race(priority){if(eligible())read()else null},
                valid={entry->eligible()&&(source.geometry||imageryGeneration==preferences.getLong("imageryGeneration",0))&&entry.dependencies.all(::dependencyFresh)},
                onLate={latePreparedWins.incrementAndGet()}).also{derivedRead=it}
            if(finished.get()){shortcut.close();throw PreparationAborted()}
            return shortcut.ready().also{checkPreparation()}
        }
        val inputs=GeometryInputPipeline<Id,Decoded>(retain={pipelineEligible()})
        fun pipelineEligible()=source.geometry&&!speculative&&ProgressiveTerrain.eligibleRank(priority)&&parkedUntil==0L&&!finished.get()&&
            (pipelinePauseUntil==0L||System.nanoTime()-pipelinePauseUntil>=0)
        @Volatile var started=false;private set
        @Volatile private var parkedUntil=0L
        fun eligible():Boolean{val state=mapSettings.state;return !dead&&active&&!finished.get()&&(!source.geometry||terrainMode.first==state.threeD&&terrainMode.second==state.needsElevation())&&(source in wanted||source in warmWanted&&idleWork||parkedUntil>System.currentTimeMillis())}
        override fun compareTo(other:Task)=compareValuesBy(this,other,{it.priority+(if(it.speculative||it.parkedUntil!=0L)10000 else 0)},{it.order})
        fun enqueue(){if(!finished.get()&&!dead&&queued.compareAndSet(false,true))try{workers(source).execute(this)}catch(_:RejectedExecutionException){queued.set(false);cancel()}}
        fun promote(rank:Int){if(priority==rank&&!speculative&&parkedUntil==0L)return;priority=rank;speculative=false;parkedUntil=0;consumer.promote(rank);local.promote(rank);if(!pipelineEligible())inputs.clear();if(workers(source).remove(this)){queued.set(false);enqueue()}}
        // Started work that leaves the plan may finish for PARK_MILLIS in a
        // background transfer slot (never a foreground one; the transport refuses
        // parking beyond its background cap), so tiles just passed over complete
        // instead of being discarded and downloaded again.
        fun park(){if(parkedUntil!=0L)return;inputs.clear();if(!consumer.park()){cancel();return};local.promote(priority+10000);parkedUntil=System.currentTimeMillis()+PARK_MILLIS;
            if(workers(source).remove(this)){queued.set(false);enqueue()};scheduler.schedule({if(source !in wanted)cancel()},PARK_MILLIS,TimeUnit.MILLISECONDS)}
        fun cancel(preserveInterior:Boolean=false){if(finished.compareAndSet(false,true)){if(interiorOwners.remove(source,this)&&!preserveInterior)view.clearInterior(source.id.gpu(),stageToken);workers(source).remove(this);jobs.remove(source,this);consumer.release(true);local.close();inputs.clear();decodeWait.clear();derivedRead?.close()}}
        override fun run(){
            queued.set(false);if(!eligible()){cancel();return}
            var waiting:CompletableFuture<*>?=null
            var complete=false
            try{
                started=true;preparation.enter{eligible()};taskContext.set(this);sourceRecords.set(records)
                val data=try{val loaded=if(source.geometry)loadGeometry(source.id)else loadImage(source.id);checkPreparation();loaded}catch(ready:PreparedAvailable){ready.data}
                preparation.checkpoint();failures.remove(source)
                synchronized(ready){
                    if(!eligible()||!source.geometry&&imageryGeneration!=preferences.getLong("imageryGeneration",0)||topoCoarse(source)&&topoLow!=imagery.topoLow50)throw PreparationAborted()
                    ready.put(source,data)?.let{readyBytes-=it.capacity()};readyBytes+=data.capacity();trimReady()
                    if((source in wanted||source in warmWanted)&&!resident(source))upload(source,data)
                }
                complete=true
                if(source.geometry)refineProfileSoon()
            }catch(pending:ResourcePending){waiting=pending.ready
            }catch(_:PreparationAborted){
            }catch(e:Exception){
                if(eligible()&&source in wanted){
                    val attempt=((failures[source]?.attempts?:0)+1).coerceAtMost(1000);val delay=TileRetryPolicy.delayMillis(attempt)
                    val failure=Failure(attempt,android.os.SystemClock.elapsedRealtime()+delay)
                    failures[source]=failure
                    // Drawn meanwhile: the nearest coarser tile that can be had (a saved region's, offline).
                    addStandIn(source,priority)
                    // A still map plans again only when something changes, so a failed tile waits for
                    // this wake (or for the map to move). With downloaded maps only: the first
                    // retries, and every retry for a tile that is saved (a hiccup in reading it
                    // must not leave the coarse map up until the map is panned).
                    val wake=if(offlineOnly)attempt<=3||savedLocally(source.id,source.geometry)else TileRetryPolicy.shouldWake(attempt,e)
                    android.util.Log.w("Razorback","${if(source.geometry)"terrain" else "image"} ${source.id} failed (attempt $attempt): $e")
                    if(wake)runCatching{scheduler.schedule({
                        // Only the current wanted failure may wake a stationary
                        // view; canceled/replaced work must not revive old demand.
                        if(!dead&&active&&source in wanted&&failures[source]===failure)cameraChanged()
                    },delay,TimeUnit.MILLISECONDS)}
                    view.post{view.onStatus("Terrain load failed: "+if(e is TileHttpException)"provider HTTP ${e.code}" else "source unavailable")}
                }
            }finally{
                preparation.leave();geometryDependencies.remove();sourceRecords.remove();taskContext.remove()
                if(finished.get()){inputs.clear();decodeWait.clear()}
                if(waiting!=null&&!finished.get())(derivedRead?.resumeOn(waiting)?:waiting).whenComplete{_,_->enqueue()} else{
                    cancel(preserveInterior=complete);if(!dead&&active&&source in wanted&&!resident(source))cameraChanged()
                }
            }
        }
    }
    private val planPending=java.util.concurrent.atomic.AtomicBoolean(false)
    /** Called on the UI thread for every camera change. Lock-free: it never waits
     * behind demand cancellation (clearWarm/cancelPredictions hold the loader
     * monitor), so taps on map controls are never delayed by tile bookkeeping. */
    fun cameraChanged() {
        if(cacheCoverage)updateCoverage()
        // Throttle using the latest immutable camera; a continuous drag must not
        // indefinitely postpone source selection, as a cancel/reschedule debounce did.
        if(dead||!active||!planPending.compareAndSet(false,true))return
        try{
            timer=scheduler.schedule({
                planPending.set(false);planCadence.started(android.os.SystemClock.elapsedRealtime())
                loadView()
            },planCadence.delay(android.os.SystemClock.elapsedRealtime()),TimeUnit.MILLISECONDS)
        }catch(_:java.util.concurrent.RejectedExecutionException){planPending.set(false)}
    }
    private fun sourcePlan(geometry:Boolean,key:DemandPlanKey):List<Id> {
        val pose=key.pose
        val output=planBuffer;output.rewind()
        val budget=maxOf(16,(if(geometry)geometryLimit else imageLimit)*3/4)
        val focus=key.surfaceFocus
        val state=mapSettings.state
        // 2D rasters follow MapLibre: rounded tile zoom (crisper), and NZ Topo's
        // small 128 px tiles get the full image budget so a screenful never
        // overflows it (which dropped the view a level and refined only a
        // shifting patch near the centre: blurry and jumpy).
        // NZ Topo at the phone's own pixels: a 256 px LINZ tile spans 256 screen
        // pixels, not 256 points (on a 2x screen every map pixel was drawn over four
        // screen pixels: blurry, most of all zoomed out). LINZ letters each zoom at
        // the same pixel size, so the map stays as readable, only sharp. Zoom 16
        // still reaches 17.
        if(!state.threeD)FlatSelection.plan(key.width,key.height,pose,if(!geometry&&state.base==MapSettings.Base.TOPO)TOPO_TARGET_PX/view.pixelScale.coerceAtLeast(1.0) else DetailPolicy.target(geometry,if(geometry)key.terrainDetail else key.imageryDetail),if(!geometry&&state.base==MapSettings.Base.TOPO)maxOf(budget,imageLimit)else budget,if(geometry)22 else when(state.base){MapSettings.Base.LINZ->19;MapSettings.Base.TOPO->TOPO_MAX_ZOOM;else->18},roundZoom=!geometry)?.let{return it.map{tile->Id(tile.z,tile.x,tile.y)}}
        val count=NativeBridge.planFocused(key.width,key.height,pose.longitude,pose.latitude,
            pose.zoom,pose.bearing,pose.pitch,pose.elevation,budget,
            DetailPolicy.target(geometry,if(geometry)key.terrainDetail else key.imageryDetail)*(if(!geometry&&mapSettings.state.base==MapSettings.Base.TOPO).5 else 1.0),if(geometry)22 else when(mapSettings.state.base){MapSettings.Base.LINZ->19;MapSettings.Base.TOPO->TOPO_MAX_ZOOM;else->18},1.0,
            focus?.longitude?:Double.NaN,focus?.latitude?:Double.NaN,focus?.range?:Double.NaN,output)
        return List(count){Id(output.int,output.int,output.int)}
    }
    private fun loadView() {
        if (dead||!active||view.width==0||view.height==0) return
        // Terrain does not wait for the imagery catalogues (overview-index and
        // gap-atlas, about 3 MB of JSON parsed at start-up): its requests go out
        // at once. Imagery is planned once they are read (imageryReady reruns
        // this); until then no imagery source is planned, and nothing here
        // touches the catalogues (their lazy reads would block on the parse).
        val imageryOk=imageryReady.isDone&&!imageryReady.isCompletedExceptionally
        val planningPose=view.planningPose
        val key=DemandPlanKey((view.width/view.pixelScale).roundToInt().coerceAtLeast(1),
            (view.height/view.pixelScale).roundToInt().coerceAtLeast(1),planningPose,terrainDetail,imageryDetail,view.surfaceFocusFor(planningPose))
        fun build(withImagery:Boolean):Plan {
          val next=LinkedHashMap<Source,Int>()
          val imageIds=sourcePlan(false,key)
          val focus=imageIds.firstOrNull()
          val bootstrap=if(withImagery)focus?.takeIf{mapSettings.state.base==MapSettings.Base.LINZ&&!view.hasResidentCoverage(it.gpu(),false)}?.let{imagery.bootstrap(it.z,it.x,it.y)}else null
          for(geometry in if(withImagery)listOf(true,false)else listOf(true)) {
            val ids=if(geometry)sourcePlan(true,key)else imageIds
            val limit=if(geometry)geometryLimit else imageLimit
            val original=SourceDemand.bounded(ids.map{it.gpu()},limit)
            val demand=if(bootstrap!=null&&(!geometry||!view.hasResidentCoverage(focus!!.gpu(),true)))SourceDemand.bootstrap(original,bootstrap,limit)else original
            for((id,priority)in demand)next[Source(Id(id.z,id.x,id.y),geometry)]=priority
            // Coarse backdrop first: new ground never waits on fine terrain to show.
            for(id in SourceDemand.backdrop(original))next.putIfAbsent(Source(Id(id.z,id.x,id.y),geometry),0)
          }
          return Plan(next.toMap())
        }
        // A terrain-only plan is not cached: once imagery is ready the same camera plans both.
        val plan=if(imageryOk)plans.get(key){build(true)}else build(false)
        // Stand-ins for tiles that could not load, or that are finer than the saved regions
        // hold, while those are still wanted.
        addSavedStandIns(plan.ranked)
        val needed=if(standIns.isEmpty())emptyMap() else CachedFallback.neededStandIns(standIns,plan.ranked.keys,{it.id.gpu()},{a,b->a.geometry==b.geometry})
        standIns.keys.retainAll(needed.keys)
        val ranked=if(needed.isEmpty())plan.ranked else LinkedHashMap(plan.ranked).also{m->for((s,r)in needed)m.merge(s,r){a,b->minOf(a,b)}}
        followTopo(ranked)
        val prior=previousPose
        // Publish the whole camera generation before any freed network slot
        // is reused. Only memory lookups, queue operations and async scheduling
        // belong here; predictive catalog/source work stays outside this scope.
        transport.batchDemand {
            if(prior!=key.pose||previousFocus!=key.surfaceFocus){viewRevision++;clearWarm();previousPose=key.pose;previousFocus=key.surfaceFocus}
            wanted = ranked.keys.toSet()
            transport.imageryDemand(wanted.any{!it.geometry&&!view.hasResidentCoverage(it.id.gpu(),false,true)})
            // Restore already prepared parents before requesting more detailed work.
            // A zoom jump can skip several levels; the exact new plan need not name
            // the parent that was visible moments ago. Geometry/photos are independent.
            val fallbackSources=HashSet<Source>()
            for(source in wanted){var id=source.id;while(id.z>0){id=id.parent();val ancestor=Source(id,source.geometry);if(ancestor in wanted)fallbackSources.add(ancestor)}}
            val cachedParents=LinkedHashMap<Source,ByteBuffer>()
            for(source in wanted){
                // A ready fine tile does not cover its parent's siblings. Restore
                // backgrounds for ideal leaves, not recursively for fallback requests.
                if(source in fallbackSources)continue
                val parent=synchronized(ready){CachedFallback.nearest(source.id.gpu()){id->ready[Source(Id(id.z,id.x,id.y),source.geometry)]}}
                if(parent!=null){val id=parent.first;val owner=Source(Id(id.z,id.x,id.y),source.geometry)
                    if(!resident(owner))cachedParents[owner]=parent.second}
            }
            view.updateRankedUploadDemand(ranked.filterKeys{it.geometry}.mapKeys{it.key.id.gpu()},
                ranked.filterKeys{!it.geometry}.mapKeys{it.key.id.gpu()})
            for((parent,data)in cachedParents)upload(parent,data)
            failures.keys.removeAll{it !in wanted}
            if(view.gestureInProgress&&!lastGesture){predictionCount=0;cancelPredictions()}
            lastGesture=view.gestureInProgress
            transport.movement(view.gestureInProgress)
            val returning=jobs.values.filter{it.source !in wanted&&!it.speculative&&it.started}.sortedBy{it.priority}.take(downloadLimits.background.coerceAtLeast(2)).toSet()
            for(task in jobs.values){if(task.source in wanted)task.promote(ranked[task.source]?:0)else if(task.source in warmWanted&&idleWork&&!view.gestureInProgress){}else if(task !in returning)task.cancel()else task.park()}
            for((source,priority)in ranked.entries.sortedBy{it.value}){
                if(resident(source))continue
                // A stand-in is drawn sharp: the coarse backdrop under it does not count.
                val fallback=source in fallbackSources&&!standIns.containsKey(source)
                // NZ Topo prints different maps per zoom (Topo250 out, Topo50 in):
                // finer resident tiles never stand in for a wanted coarser one.
                if(!topoStale(source)&&if(!source.geometry&&mapSettings.state.base==MapSettings.Base.TOPO)view.hasResidentTile(source.id.gpu(),false)else view.hasResidentCoverage(source.id.gpu(),source.geometry,!fallback))continue
                val old=synchronized(ready){ready[source]};if(old!=null){upload(source,old);continue}
                if(source.geometry&&!mapSettings.state.needsElevation()){
                    val data=cartographicPlane
                    synchronized(ready){ready.put(source,data)?.let{readyBytes-=it.capacity()};readyBytes+=data.capacity();trimReady()}
                    upload(source,data);continue // Explicit planes never queue behind DEM decoders.
                }
                // Saving mobile data: passing over ground already covered fetches nothing finer.
                if(dataSaving&&view.gestureInProgress&&view.hasResidentCoverage(source.id.gpu(),source.geometry))continue
                val failure=failures[source];if(failure!=null&&android.os.SystemClock.elapsedRealtime()<failure.retryAt)continue
                schedule(source,priority,false)
            }
        }
        if(prior!=key.pose&&imageryOk)predict(prior,key)
        if(imageryOk)scheduleIdle(key,viewRevision)
    }
    private fun schedule(source:Source,priority:Int,speculative:Boolean){
        val task=Task(source,priority,speculative)
        if(jobs.putIfAbsent(source,task)==null)task.enqueue()else task.cancel()
    }
    @Synchronized private fun cancelPredictions(){
        // Completing a canceled future runs its callback synchronously; remove
        // ownership before callbacks can mutate the same prediction map.
        val obsolete=predictions.values.toList();predictions.clear()
        transport.batchDemand{for(consumer in obsolete)consumer.release(true)}
    }
    @Synchronized private fun clearWarm(cancelPredictions:Boolean=true){
        idleWake?.cancel(false);idleWake=null;warmWanted=emptySet();view.updateWarmDemand(emptySet(),emptySet())
        transport.batchDemand {
            for(task in jobs.values)if(task.speculative)task.cancel()
            if(cancelPredictions)cancelPredictions()
        }
    }
    private fun predict(prior:CameraPose?,key:DemandPlanKey){
        val now=System.currentTimeMillis();if(prior==null||offlineOnly||dataSaving||now-predictionAt<250)return
        if(jobs.values.count{!it.speculative}>3||!view.canPrepareAhead&& !view.gestureInProgress){cancelPredictions();return}
        while(predictionRecent.isNotEmpty()&&now-predictionRecent.first>60000)predictionRecent.removeFirst()
        if(predictionRecent.size>=60||predictionCount>=24)return
        predictionAt=now
        val pose=key.pose;val dx=(pose.longitude-prior.longitude).coerceIn(-.01,.01);val dy=(pose.latitude-prior.latitude).coerceIn(-.01,.01)
        val turn=((pose.bearing-prior.bearing+540)%360-180).coerceIn(-15f,15f)
        if(kotlin.math.abs(dx)+kotlin.math.abs(dy)<1e-8&&kotlin.math.abs(turn)<1&&kotlin.math.abs(pose.zoom-prior.zoom)<.015)return
        val future=pose.copy(longitude=(pose.longitude+dx).coerceIn(165.0,180.0),latitude=(pose.latitude+dy).coerceIn(-49.0,-33.0),bearing=pose.bearing+turn,zoom=(pose.zoom+(pose.zoom-prior.zoom).coerceIn(-.5,.5)).coerceIn(4.0,19.0))
        val candidates=if(pose.zoom<prior.zoom-.015){
            val leaf=sourcePlan(false,key).firstOrNull();if(leaf==null)emptyList()else generateSequence(leaf.parent()){if(it.z>5)it.parent()else null}.take(2).toList()
        }else sourcePlan(false,key.copy(pose=future,surfaceFocus=null)).filter{Source(it,false) !in wanted}.take(3)
        val urls=candidates.filter{it.z in 0..19}.flatMap{imagery.inputs(it.z,it.x,it.y)}.distinct().take(3)
        for(url in urls){if(predictionRecent.size>=60||predictionCount>=24)break
            val resource=resourceKey(url);if(transport.contains(resource)||synchronized(this){resource in predictions})continue
            val consumer=transport.consumer(1000,true,imagery=true);synchronized(this){predictions[resource]=consumer};predictionCount++;predictionRecent.addLast(now)
            // The transport's request guard refuses with an exception: drop the
            // prediction instead of aborting the rest of this plan.
            val future=try{consumer.acquire(resource)}catch(_:Exception){consumer.release(true);synchronized(this){predictions.remove(resource,consumer)};break}
            future.whenComplete{_,_->consumer.close();synchronized(this){predictions.remove(resource,consumer)}}
        }
    }
    private fun scheduleIdle(key:DemandPlanKey,revision:Long){
        if(!idleWork||offlineOnly||preparedRevision==revision||idleWake!=null||view.gestureInProgress||jobs.values.any{!it.speculative}||wanted.any{!resident(it)&&!view.hasResidentCoverage(it.id.gpu(),it.geometry)})return
        idleWake=scheduler.schedule({
            idleWake=null
            // Poll completion on the GPU owner without drawing an otherwise idle frame.
            view.checkPreparationRoom{room->if(room&&!dead)runCatching{scheduler.execute{prepareIdle(key,revision)}}}
        },650,TimeUnit.MILLISECONDS)
    }
    private fun prepareIdle(key:DemandPlanKey,revision:Long){
            if(!idleWork||revision!=viewRevision||preparedRevision==revision||dead||!active||!view.canPrepareAhead||jobs.values.any{!it.speculative}||wanted.any{!resident(it)&&!view.hasResidentCoverage(it.id.gpu(),it.geometry)})return
            preparedRevision=revision
            val extras=LinkedHashSet<Source>()
            if(parentPreload&&!powerSaving)extras.addAll(ParentPreload.plan(wanted.map{ParentPreload.Tile(it.id.z,it.id.x,it.id.y,it.geometry)},key.pose).map{Source(Id(it.z,it.x,it.y),it.geometry)}.filter{it !in wanted&&!resident(it)})
            if(prepareAhead&&!powerSaving)for(geometry in listOf(true,false)){
                planBuffer.rewind();val pose=key.pose
                val count=NativeBridge.plan(key.width,key.height,pose.longitude,pose.latitude,pose.zoom,pose.bearing,pose.pitch,pose.elevation,
                    if(geometry)geometryLimit else imageLimit,DetailPolicy.target(geometry,if(geometry)key.terrainDetail else key.imageryDetail),if(geometry)22 else 19,1.3,planBuffer)
                val rows=List(count){Id(planBuffer.int,planBuffer.int,planBuffer.int)}
                extras.addAll(rows.map{Source(it,geometry)}.filter{it !in wanted&&!resident(it)}.take(2))
            }
            // One small idle batch; speculative upload ownership never enters draw demand.
            warmWanted=extras;view.updateWarmDemand(extras.filter{it.geometry}.map{it.id.gpu()}.toSet(),extras.filter{!it.geometry}.map{it.id.gpu()}.toSet())
            for(source in extras){val readyData=synchronized(ready){ready[source]};if(readyData!=null)upload(source,readyData)else schedule(source,1000,true)}
    }
    private val backend by lazy{HttpTileBackend(client,
        escapeRead={escaped.get(it)},
        escapeWrite={resource,body->if(escapedBytes>0&&!escapedWrites.isShutdown)escapedWrites.submit(body.bytes.size.toLong()){escaped.put(resource,body)}},
        cacheThreadFactory=ThreadFactory{work->Thread({android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);work.run()},"RidgelineHttpCache")},
        metrics=httpMetrics,staleTiles={dataSaving},offlineRead=offline::read)}
    private val transport by lazy{TileTransport(backend,ramBudget.encoded,initialLimits=downloadLimits){key->if(client.cache!=null&&!key.offline)storedTiles.add(key.url)}}
    /** Imagery tiles in the disk cache (see StoredTileIndex); loaded off the UI thread. */
    private val storedTiles=StoredTileIndex(File(context.cacheDir,"native-stored-tiles-v1.bin"))
    private val storedReady=java.util.concurrent.CountDownLatch(1)
    private val storedWork=Executors.newSingleThreadScheduledExecutor{r->Thread({android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);r.run()},"RidgelineStoredIndex").apply{isDaemon=true}}.also{w->
        w.execute{storedTiles.load();storedReady.countDown()}
        w.scheduleWithFixedDelay({storedTiles.save()},60,60,TimeUnit.SECONDS)
        // The Java heap nearly full (Android sends no warning for that): drop the
        // RAM caches before garbage collection stalls loading or memory runs out.
        w.scheduleWithFixedDelay({runCatching{
            val r=Runtime.getRuntime();if(r.totalMemory()-r.freeMemory()>r.maxMemory()*HEAP_HIGH)heapPressure()
        }},2,2,TimeUnit.SECONDS)
    }
    /** Lighter than [memoryPressure]: caches only, the pipeline keeps running. */
    private fun heapPressure(){
        heapTrims++
        transport.memoryPressure()
        synchronized(decoded){while(decoded.size>minOf(16,demLimit/2))decoded.remove(decoded.keys.first())}
        synchronized(ready){val it=ready.entries.iterator();while(it.hasNext()){val row=it.next();if(row.key !in wanted){readyBytes-=row.value.capacity();it.remove()}}}
    }
    @Volatile private var heapTrims=0
    private val storedChecked=java.util.concurrent.atomic.AtomicBoolean()
    /** Once per session, check the index against the cache itself, in the
     * background (evictions, writes that were dropped), then refresh the tint. */
    private fun checkStoredIndex(){
        if(client.cache==null||!storedChecked.compareAndSet(false,true))return
        runCatching{storedWork.execute{
            runCatching{client.cache?.urls()?.let{storedTiles.replace(it)};storedTiles.save()}
            coverageSnapshot=null;coverageArea=null
            view.post{if(!dead&&cacheCoverage&&!coverageOverride)updateCoverage()}
        }}
    }
    // Visible map-layer tiles are ordinary visible work (as in the Capacitor app),
    // not background speculation: foreground transfer slots, ranked after imagery.
    /** Topographic vector tiles rank with visible imagery and terrain (focus
     * 1-4, the rest 64+), not after them (was 800: behind every visible image,
     * terrain tile and profile, so tracks waited while panning). [rank] is the
     * tile's place in the view's nearest-first selection. */
    /** Opens connections ahead of use (DNS, TCP and TLS), e.g. to DOC while
     * track names are on screen, so a tapped summary's first request is quick. */
    internal fun warm(origins:List<String>){if(!offlineOnly&&!dead)runCatching{scheduler.execute{if(!dead)backend.warm(origins)}}}
    internal fun layerConsumer(rank:Int)=transport.consumer(if(rank<2)5+rank else 64+rank,false,cacheDeadline=true)
    internal fun layerBody(consumer:TileTransport.Consumer,url:String)=consumer.acquire(ResourceKey(url,offlineOnly))
    internal fun vectorUrl(z:Int,x:Int,y:Int)="https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/3857/$z/$x/$y.pbf?api=$key"
    internal fun changeMapStyle(before:MapSettings.State,after:MapSettings.State){
        runCatching{scheduler.execute{
            val resetGeometry=before.threeD!=after.threeD||before.needsElevation()!=after.needsElevation()
            if(resetGeometry){for(task in jobs.values)if(task.source.geometry)task.cancel();clearWarm();synchronized(ready){val it=ready.entries.iterator();while(it.hasNext()){val row=it.next();if(row.key.geometry){readyBytes-=row.value.capacity();it.remove()}}};plans.clear();cameraChanged()}
            if(before.base!=after.base||before.natural!=after.natural||(after.base==MapSettings.Base.TOPO&&before.topoSwitch.toBits()!=after.topoSwitch.toBits())){plans.clear();imageryChanged()}
            view.configure(after,resetGeometry)
        }}
    }
    internal var externalDiagnostics:()->String={""}
    fun loadingDiagnostics():String {
        val counts=transport.stats();val times=transport.latencyStats()
        val http=backend.stats()
        val limits=transport.limitStats()
        val local=localImages.stats()
        return "Native loading snapshot\n"+
            "Download limits moving/stationary/background: ${limits["movingLimit"]}/${limits["stationaryLimit"]}/${limits["backgroundLimit"]} · current foreground: ${limits["foregroundLimit"]}\n"+
            "HTTP active/queued: ${counts["networkActive"]}/${counts["networkQueued"]} · local reads queued: ${counts["localQueued"]}\n"+
            "Underlying HTTP running/queued: ${http["httpRunning"]}/${http["httpQueued"]} · canceled but still occupying slots: ${http["retiredHttpRunning"]}/${http["retiredHttpQueued"]}\n"+
            "Cache-free HTTP running/queued: ${http["escapeRunning"]}/${http["escapeQueued"]}\n"+
            "Async HTTP cache writes queued: ${http["cacheWritesQueued"]} · pending bytes ${http["pendingCacheBytes"]} · completed/dropped/errors ${http["cacheWrites"]}/${http["cacheWriteDrops"]}/${http["cacheWriteErrors"]}\n"+
            "Derived cache writes written/dropped: source ${escapedWrites.stats()["written"]}/${escapedWrites.stats()["dropped"]} · prepared ${preparedWrites.stats()["written"]}/${preparedWrites.stats()["dropped"]}\n"+
            "Oldest active HTTP: ${times["oldestActiveHttpMs"]} ms · waiting source: ${times["oldestWaitingMs"]} ms\n"+
            "Last HTTP stage: ${times["lastHttpMs"]} ms · max this session: ${times["maxHttpMs"]} ms\n"+
            "Last local/queue wait before HTTP: ${times["lastAdmissionMs"]} ms\n"+
            "Geometry CPU active/queued: ${geometryWorkers.activeCount}/${geometryWorkers.queue.size}\n"+
            "Imagery CPU active/queued: ${imageWorkers.activeCount}/${imageWorkers.queue.size}\n"+
            "Original imagery I/O active/queued: ${local["active"]}/${local["queued"]} · oldest ${local["oldestMs"]} ms · last/max read ${local["lastMs"]}/${local["maxMs"]} ms\n"+
            "Tiles in progress: ${jobs.size} · retry backoffs: ${failures.size}\n"+
            "Focus centre-to-halo samples: ${centreHaloSamples.get()} · mean/max ${if(centreHaloSamples.get()>0)centreHaloNanos.get()/centreHaloSamples.get()/1_000_000 else 0}/${centreHaloMax.get()/1_000_000} ms\n"+
            "Late prepared-cache wins: ${latePreparedWins.get()}\n"+
            "RAM/disk hits: ${counts["ramHits"]}/${counts["localHits"]} · cache escape starts: ${counts["uncachedStarts"]} (disk still won ${counts["lateLocalWins"]}) · late disk reads: ${counts["localTimeouts"]}\n"+
            httpMetrics.snapshot()+"\n"+externalDiagnostics()+"\n"+view.loadingSnapshot()+"\nHTTP spans may overlap during route retries. Wire reads are before cache/decompression; processing includes cache and body handling. Body rate excludes headers/TLS/other apps."
    }
    private fun resourceKey(url:String)=ResourceKey(url,offlineOnly&&regionContext.get()==null)
    private fun awaitInputs(urls:List<String>,local:List<NativeImagery.LocalInput> = emptyList()){
        val task=taskContext.get()?:return
        // Admit independent HTTP and original local reads together, before decode.
        val futures=urls.distinct().map{task.consumer.acquire(resourceKey(it))}+local.map{task.localInput(it.key,it.read)}
        if(futures.any{!it.isDone})throw ResourcePending(CompletableFuture.allOf(*futures.toTypedArray()))
    }
    private fun localImage(key:String,read:()->ByteArray?):ByteArray? {
        val task=taskContext.get()?:return read() // Offline preparation owns its separate worker.
        checkPreparation();val future=task.localInput(key,read)
        if(!future.isDone)throw ResourcePending(future)
        return try{future.getNow(null).also{checkPreparation()}}
        catch(e:CompletionException){throw(e.cause as? Exception?:IOException("Original imagery unavailable"))}
    }
    private fun fetchRecord(url:String):TileBody{
        check(!dead);val current=taskContext.get();val regionLease=regionSources.get()
        val owned=current?.consumer?:regionLease?:transport.consumer(if(regionContext.get()!=null)1000 else if(profileContext.get()==true)700 else 16,regionContext.get()!=null||profileContext.get()==true,cacheDeadline=profileContext.get()==true)
        val downloading=current==null&&regionContext.get()!=null
        if(downloading){downloadLease=owned;if(downloadCancel.get()){owned.release(true);throw PreparationAborted()}}
        try{
            val future=owned.acquire(resourceKey(url))
            if(current!=null&&!future.isDone)throw ResourcePending(future)
            val body=try{future.get()}catch(e:InterruptedException){owned.release(true);Thread.currentThread().interrupt();throw e}catch(e:ExecutionException){throw(e.cause as? Exception?:IOException("Shared tile request failed"))}
            body.stamp?.let{sourceRecords.get()?.set(it.key,it)}
            return body
        }finally{if(current==null&&regionLease==null)owned.close();if(downloading&&downloadLease===owned)downloadLease=null}
    }
    /** Finest tiles worth printing for [base]. */
    internal fun printMaxZoom(base:MapSettings.Base)=when(base){MapSettings.Base.TOPO->TOPO_MAX_ZOOM;MapSettings.Base.SATELLITE->18;else->19}
    /** One map tile's bytes for a printed map (memory, disk, saved regions or
     * network), or null if unavailable. Blocking: call off the UI thread. */
    internal fun printTile(base:MapSettings.Base,z:Int,x:Int,y:Int,lossless:Boolean=false):ByteArray?=runCatching{
        // A PDF's NZ Topo: LINZ's lossless PNG when it can be had (else the map's own WebP, as saved offline).
        if(lossless&&base==MapSettings.Base.TOPO)runCatching{return@runCatching fetch(linz("topo-raster",Id(z,x,y),"png"))}
        // NZ Topo as a download saves it (Topo250 or Topo50 by the map's switch), so saved regions'
        // previews and PDFs work offline; else LINZ's combined map.
        if(base==MapSettings.Base.TOPO)runCatching{return@runCatching fetch(linz(TopoLayers.layer(z,mapSettings.state.topoSwitch,context.resources.displayMetrics.density.toDouble()),Id(z,x,y),"webp"))}
        fetch(when(base){
            MapSettings.Base.TOPO->linz("topo-raster",Id(z,x,y),"webp")
            MapSettings.Base.SATELLITE->"https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/$z/$y/$x"
            else->linz("aerial",Id(z,x,y),"webp")
        })
    }.getOrNull()
    /** One NZ Topo tile for the recording's lock-screen map (CardMapImage), as the map would show
     * it or else from the other printed map; [local]: only what is on the phone. Blocking. */
    private fun cardTile(z:Int,x:Int,y:Int,local:Boolean):ByteArray?{
        if(dead)return null
        val own=TopoLayers.layer(z,mapSettings.state.topoSwitch,context.resources.displayMetrics.density.toDouble())
        for(layer in if(local)listOf(own,if(own==TopoLayers.TOPO50)TopoLayers.TOPO250 else TopoLayers.TOPO50)else listOf(own)){
            val got=runCatching{transport.consumer(16).use{it.acquire(ResourceKey(linz(layer,Id(z,x,y),"webp"),local||offlineOnly)).get(12,TimeUnit.SECONDS)}}.getOrNull()
            if(got!=null&&got.status in 200..299)return got.bytes
        }
        return null
    }
    private val cardTiles:(Int,Int,Int,Boolean)->ByteArray?=::cardTile
    init{CardMapImage.source=cardTiles}
    /** Downloaded files waiting for one shared transaction (download thread only). */
    private val regionBatch=ThreadLocal<ArrayList<Pair<String,ByteArray>>?>()
    private fun flushBatch(region:String){
        regionJoin.get()?.let{if(it.isNotEmpty()){offline.join(region,it);it.clear()}}
        val batch=regionBatch.get()?:return;if(batch.isEmpty())return;offline.keepAll(region,batch);batch.clear()}
    /** Stored files joining the region being downloaded (download thread only). */
    private val regionJoin=ThreadLocal<ArrayList<String>?>()
    /** [url]'s stored copy when the phone already has it (it joins the region being downloaded,
     * nothing fetched); else null. */
    private fun stored(url:String):ByteArray?{
        val region=regionContext.get()?:return null
        val key=offline.keysOf(listOf(url)).first()
        if(key !in offline.existing(listOf(key)))return null
        val bytes=offline.read(url)?:return null
        regionJoin.get()?.add(key)?:offline.join(region,listOf(key))
        return bytes
    }
    private fun fetch(url:String):ByteArray{
        val body=fetchRecord(url);if(body.status !in 200..299)throw TileHttpException(body.status)
        regionContext.get()?.let{region->
            val batch=regionBatch.get()
            if(batch==null)offline.keep(region,url,body.bytes)
            else{batch.add(url to body.bytes);if(batch.size>=KEEP_BATCH)flushBatch(region)}
        };return body.bytes
    }
    private fun dependencyFresh(dep:PreparedTerrainCache.Dependency)=transport.fresh(SourceStamp(dep.resourceKey,dep.fingerprint,dep.until))
    private fun imageryChanged(){
        for(task in jobs.values)if(!task.source.geometry)task.cancel()
        clearWarm()
        synchronized(compositionLock){preferences.edit().putLong("imageryGeneration",preferences.getLong("imageryGeneration",0)+1).apply();compositionStore=null}
        synchronized(ready){val iter=ready.entries.iterator();while(iter.hasNext()){val row=iter.next();if(!row.key.geometry){readyBytes-=row.value.capacity();iter.remove()}}}
        transport.invalidate();failures.clear();topoDrawn.clear();view.clearImages();cameraChanged()
    }
    private fun demPixels(data: ByteArray): FloatArray {
        val options = BitmapFactory.Options().apply {
            inScaled = false; inPreferredConfig = Bitmap.Config.ARGB_8888; inPremultiplied = false
        }
        val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size, options) ?: throw IOException("DEM decode failed")
        try {
            require(bitmap.width == 256 && bitmap.height == 256)
            val colors = IntArray(65536); bitmap.getPixels(colors, 0, 256, 0, 0, 256, 256)
            return FloatArray(colors.size) { i ->
                if (Color.alpha(colors[i]) == 0) Float.NaN else (-10000 + (colors[i] and 0xffffff) * .1).toFloat()
            }
        } finally { bitmap.recycle() }
    }
    private fun sample(record:Dem,gx:Double,gy:Double,z:Int)=DemSampling.sample(record,gx,gy,z)
    private fun raw(id:Id):Dem {
        val record=rawRecord(id)
        geometryDependencies.get()?.let{dependencies->for(dep in record.dependencies)dependencies[dep.id]=dep}
        return record.raster
    }
    private fun rawRecord(id:Id):Decoded{
        val task=taskContext.get()
        if(task?.pipelineEligible()==true)task.inputs.get(id)?.let{return it}
        val record=loadRawRecord(id)
        return if(task?.pipelineEligible()==true)task.inputs.remember(id,record)else record
    }
    private fun loadRawRecord(id:Id):Decoded{
        val old=synchronized(decoded){decoded[id]}
        if(old!=null&&old.dependencies.all(::dependencyFresh))return old
        val body=fetchRecord(linz("elevation",id,"png"))
        if(body.status!=200&&body.status!=404)throw TileHttpException(body.status)
        if(body.status==404&&id.z==0)throw TileHttpException(404)
        val stamp=body.stamp!!
        val dependency=PreparedTerrainCache.Dependency(id.gpu(),stamp.fingerprint,stamp.until,stamp.key)
        if(old!=null&&old.dependencies.firstOrNull()?.fingerprint==stamp.fingerprint&&old.dependencies.drop(1).all(::dependencyFresh)){
            return old.copy(dependencies=listOf(dependency)+old.dependencies.drop(1)).also{synchronized(decoded){decoded[id]=it;trimDecoded()}}
        }
        // Fetch/freshness are consumer-owned. Only the immutable CPU PNG
        // decode is shared; missing-pixel parent repair remains private.
        val sharedPixels=if(body.status==404)null else decoding.get(id to stamp.fingerprint,taskContext.get()?.decodeWait){demPixels(body.bytes)}
        checkPreparation()
        val missing=sharedPixels?.any{!it.isFinite()}==true
        val pixels=if(missing)sharedPixels!!.copyOf()else sharedPixels
        val dependencies=LinkedHashMap<GpuUploadQueue.Id,PreparedTerrainCache.Dependency>();dependencies[dependency.id]=dependency
        fun parent():Dem{val row=rawRecord(id.parent());for(dep in row.dependencies)dependencies[dep.id]=dep;return row.raster}
        val raster=if(pixels==null)parent()else{
            if(missing){check(id.z>0);val coarse=parent()
                for(y in 0..255)for(x in 0..255)if(!pixels[y*256+x].isFinite())pixels[y*256+x]=sample(coarse,id.x*256.0+x,id.y*256.0+y,id.z)}
            Dem(id.gpu(),pixels)
        }
        return Decoded(raster,dependencies.values.toList()).also{if(profileContext.get()!=true)synchronized(decoded){decoded[id]=it;trimDecoded()}}
    }
    private val centreHaloSamples=java.util.concurrent.atomic.AtomicLong()
    private val centreHaloNanos=java.util.concurrent.atomic.AtomicLong()
    private val centreHaloMax=java.util.concurrent.atomic.AtomicLong()
    private fun interiorProgress(task:Task,id:Id,pending:Int){
        val source=Id(DemSampling.terrainSourceZoom(id.z),id.x/2,id.y/2)
        val main=task.inputs.get(source)?:return
        if(main.raster.id!=source.gpu())return
        val now=System.nanoTime();if(task.centreReadyAt==0L)task.centreReadyAt=now
        if(pending==0){if(task.haloRecorded)return;task.haloRecorded=true;val elapsed=now-task.centreReadyAt;centreHaloSamples.incrementAndGet();centreHaloNanos.addAndGet(elapsed);centreHaloMax.accumulateAndGet(elapsed,::maxOf);return}
        // Any nearby wanted terrain tile whose own elevation has arrived may show
        // its measured interior while the neighbouring rim elevation is pending.
        // The renderer keeps the rim with complete parent terrain and declines
        // joins its skirt cannot cover; otherwise the complete mesh path applies.
        if(!mapSettings.progressiveTerrain||task.interiorOffered||!task.eligible()||!mapSettings.state.threeD||id.z !in 1..19||!ProgressiveTerrain.eligibleRank(task.priority)||id.z-source.z!=1)return
        if(!view.hasResidentCoverage(id.gpu(),true)||!view.hasResidentCoverage(id.gpu(),false))return
        if(!main.dependencies.all(::dependencyFresh)||interiorOwners.size>=ProgressiveTerrain.MAX_STAGED||interiorOwners.putIfAbsent(task.source,task)!=null)return
        val patch=MeasuredInterior.sample(id.z,id.x,id.y,main.raster)
        if(patch==null){interiorOwners.remove(task.source,task);return}
        task.interiorOffered=true
        view.offerInterior(id.gpu(),task.stageToken,patch.packet){mapSettings.progressiveTerrain&&task.eligible()}
    }
    private val cartographicPlane=ByteBuffer.allocateDirect(129*129*4).asReadOnlyBuffer().order(ByteOrder.LITTLE_ENDIAN)
    private fun loadGeometry(id: Id): ByteBuffer {
        if(!mapSettings.state.needsElevation())return cartographicPlane // Shared explicit cartographic plane, not an elevation raster.

        checkPreparation()
        // Derived files are optional. Do not let their index, read or gzip
        // delay source admission or occupy the two geometry workers. Expired
        // provenance takes the normal source path instead of awaiting sources
        // from inside an open derived file.
        val cached=taskContext.get()?.derived{prepared.getEntry(id.gpu(),::dependencyFresh)}
        checkPreparation();if(cached!=null)return cached
        val footprint=DemSampling.footprint(id.z,id.x,id.y,DemSampling.terrainSourceZoom(id.z))
        val task=taskContext.get()
        if(task?.pipelineEligible()==true){
            // Bound early decoding to the focus backdrop and first two sharp
            // leaves. At most eight raster references per operation; cancellation
            // releases them. Remaining jobs keep ordinary all-input admission.
            task.inputs.prepare(footprint.map{Id(it.z,it.x,it.y)},request={input->
                checkPreparation()
                val old=synchronized(decoded){decoded[input]}
                if(old!=null&&old.dependencies.all(::dependencyFresh)){
                    task.inputs.remember(input,old);CompletableFuture.completedFuture(Unit)
                }else task.consumer.acquire(resourceKey(linz("elevation",input,"png")))
            },decode={input->checkPreparation();rawRecord(input)},onProgress={pending->interiorProgress(task,id,pending)})
        }else{
            // Fresh decoded inputs need no encoded disk/network lookup.
            val missing=footprint.filter{input->
                val old=synchronized(decoded){decoded[Id(input.z,input.x,input.y)]}
                old==null||!old.dependencies.all(::dependencyFresh)
            }
            awaitInputs(missing.map{linz("elevation",Id(it.z,it.x,it.y),"png")})
        }
        val dependencies=LinkedHashMap<GpuUploadQueue.Id,PreparedTerrainCache.Dependency>();geometryDependencies.set(dependencies)
        val heights=ByteBuffer.allocateDirect(129*129*4+16).order(ByteOrder.LITTLE_ENDIAN)
        DemSampling.terrainMesh(id.z,id.x,id.y,heights,::checkPreparation){checkPreparation();raw(Id(it.z,it.x,it.y)).also{checkPreparation()}}
        checkPreparation()
        heights.putDouble(129*129*4,Double.NaN);heights.putDouble(129*129*4+8,Double.NaN)
        NativeBridge.terrainProfile(heights)
        checkPreparation()
        val provenance=dependencies.values.toList()
        if(provenance.all{it.until>System.currentTimeMillis()}&&!preparedWrites.isShutdown)preparedWrites.submit(heights.capacity().toLong()){prepared.put(id.gpu(),heights,provenance)}
        return heights
    }
    private fun loadImage(id:Id):ByteBuffer {
        val imageryGeneration=preferences.getLong("imageryGeneration",0)
        val composed=imagery.composed(id.z,id.x,id.y)
        if(composed)taskContext.get()?.derived{imageStore().getEntry(id.gpu(),::dependencyFresh)}?.let{return it}
        awaitInputs(imagery.inputs(id.z,id.x,id.y),imagery.localInputs(id.z,id.x,id.y))
        val rgba=imagery.loadRgba(id.z, id.x, id.y)
        checkPreparation()
        if(composed){val provenance=sourceRecords.get()?.values?.map{PreparedTerrainCache.Dependency(id.gpu(),it.fingerprint,it.until,it.key)}?:emptyList()
            if(provenance.all{it.until>System.currentTimeMillis()}&&!preparedWrites.isShutdown)preparedWrites.submit(rgba.capacity().toLong()){
                // Store initialization may still be running on a slow reader.
                // Keep that wait on the cache executor, never a decode worker.
                val store=synchronized(compositionLock){if(preferences.getLong("imageryGeneration",0)==imageryGeneration)imageStore()else null}
                store?.put(id.gpu(),rgba,provenance)
            }}
        return rgba
    }
    data class Bounds(val west:Double,val south:Double,val east:Double,val north:Double)
    private fun regionTiles(bounds:Bounds,maxZoom:Int):List<Id>{
        require(maxZoom in 8..19&&bounds.west>=165&&bounds.east<=180&&bounds.south>=-49&&bounds.north<=-33&&bounds.west<bounds.east&&bounds.south<bounds.north){"Choose a valid New Zealand region."}
        val result=ArrayList<Id>()
        for(z in 0..maxZoom){
            val n=1 shl z
            fun x(v:Double)=floor((v+180)/360*n).toInt().coerceIn(0,n-1)
            fun y(v:Double)=floor((1-asinh(tan(Math.toRadians(v)))/PI)/2*n).toInt().coerceIn(0,n-1)
            val x0=x(bounds.west);val x1=x(bounds.east);val y0=y(bounds.north);val y1=y(bounds.south)
            require(result.size.toLong()+(x1-x0+1).toLong()*(y1-y0+1)<=MAX_REGION_TILES){"Too large: choose a smaller area or lower detail (60,000 image tiles per region)."}
            for(yy in y0..y1)for(xx in x0..x1)result.add(Id(z,xx,yy))
        };return result
    }
    fun regionEstimate(bounds:Bounds,maxZoom:Int)=regionTiles(bounds,if(mapSettings.state.base==MapSettings.Base.TOPO)minOf(maxZoom,TOPO_MAX_ZOOM)else maxZoom).size
    /** Files and size of a region download (typical tile sizes: an estimate). */
    data class RegionEstimate(val images:Int,val files:Int,val mib:Double)
    internal fun regionEstimate(bounds:Bounds,maxZoom:Int,base:MapSettings.Base,includeTopo:Boolean):RegionEstimate=
        estimateIds(regionTiles(bounds,if(base==MapSettings.Base.TOPO)minOf(maxZoom,TOPO_MAX_ZOOM)else maxZoom),base,includeTopo)
    /** A region of several maps: [bases] (imagery and/or NZ Topo), [labels]: names, tracks and huts over the imagery. */
    internal fun regionEstimate(bounds:Bounds,maxZoom:Int,bases:List<MapSettings.Base>,labels:Boolean):RegionEstimate{
        if(bases.all{it==MapSettings.Base.TOPO})return regionEstimate(bounds,maxZoom,MapSettings.Base.TOPO,false)
        return estimateBases(regionTiles(bounds,maxZoom),bases,labels)
    }
    private fun estimateBases(tiles:List<Id>,bases:List<MapSettings.Base>,labels:Boolean):RegionEstimate{
        val imagery=bases.filter{it!=MapSettings.Base.TOPO};val topo=MapSettings.Base.TOPO in bases
        val vectors=if(labels)tiles.count{it.z in 7..15}else 0
        val topoTiles=if(topo)tiles.count{it.z<=TOPO_MAX_ZOOM}else 0
        val dem=demCount(tiles)
        val kb=imagery.sumOf{if(it==MapSettings.Base.SATELLITE)28.0 else AERIAL_KB}
        return RegionEstimate(tiles.size*imagery.size,tiles.size*imagery.size+vectors+topoTiles+dem,(tiles.size*kb+vectors*18.0+topoTiles*22.0+dem*ELEVATION_KB)/1024*sizeFactor)
    }
    /** Estimate for an explicit tile list, of one map (Te Araroa legs). */
    internal fun estimateTiles(tiles:List<GpuUploadQueue.Id>,base:MapSettings.Base,includeTopo:Boolean)=estimateIds(tiles.map{Id(it.z,it.x,it.y)},base,includeTopo)
    /** The same for a painted area's [bases]. */
    internal fun estimateTiles(tiles:List<GpuUploadQueue.Id>,bases:List<MapSettings.Base>,labels:Boolean)=tiles.map{Id(it.z,it.x,it.y)}.let{
        if(bases.all{b->b==MapSettings.Base.TOPO})estimateIds(it,MapSettings.Base.TOPO,false) else estimateBases(it,bases,labels)}
    private fun estimateIds(tiles:List<Id>,base:MapSettings.Base,includeTopo:Boolean)=rawEstimate(tiles,base,includeTopo).let{RegionEstimate(it.images,it.files,it.mib*sizeFactor)}
    /** The size from typical file sizes, before [sizeFactor]. Elevation as the download takes
     * it: the 3 × 3 tiles around each map tile, each once. */
    private fun rawEstimate(tiles:List<Id>,base:MapSettings.Base,includeTopo:Boolean):RegionEstimate{
        val vectors=if(base!=MapSettings.Base.TOPO&&includeTopo)tiles.count{it.z in 7..15}else 0
        val topo=if(base!=MapSettings.Base.TOPO&&includeTopo)tiles.filter{it.z<=TOPO_MAX_ZOOM}.size else 0
        val dem=if(base!=MapSettings.Base.TOPO)demCount(tiles)else 0
        val imageKb=when(base){MapSettings.Base.LINZ->AERIAL_KB;MapSettings.Base.SATELLITE->28.0;MapSettings.Base.TOPO->22.0}
        return RegionEstimate(tiles.size,tiles.size+vectors+topo+dem,(tiles.size*imageKb+vectors*18.0+topo*22.0+dem*ELEVATION_KB)/1024)
    }
    private fun demCount(tiles:List<Id>):Int{val seen=HashSet<Long>()
        for(t in tiles){val dz=min(t.z,PaintedArea.ELEVATION_ZOOM);val f=1 shl(t.z-dz);val n=1 shl dz
            for(dy in -1..1)for(dx in -1..1){val x=Math.floorMod(t.x/f+dx,n);val y=(t.y/f+dy).coerceIn(0,n-1);seen+=(dz.toLong() shl 58) or (x.toLong() shl 29) or y.toLong()}}
        return seen.size}
    /** Real downloads against the typical sizes: the user's finished regions (one map each)
     * over what [rawEstimate] says for them, so estimates match what downloads come to. */
    @Volatile private var sizeFactor=1.0
    private fun calibrate(rows:List<OfflineStore.Region>){
        var estimated=0.0;var actual=0.0
        for(r in rows.filter{it.status=="Ready"&&it.bytes>0}.take(12)){
            val m=r.metadata?:continue;if(m.also.isNotEmpty()||(m.cells?.length?:0)>400_000)continue
            val base=runCatching{MapSettings.Base.valueOf(m.basemap)}.getOrDefault(MapSettings.Base.LINZ)
            val tiles=m.cells?.let{PaintedArea.decode(it)}?.let{c->PaintedArea.tilesOf(c,finestOf(listOf(base))).map{Id(it.z,it.x,it.y)}}
                ?:regionTiles(m.bounds,if(base==MapSettings.Base.TOPO)minOf(m.zoom,TOPO_MAX_ZOOM)else m.zoom)
            if(tiles.isEmpty()||tiles.size>MAX_PAINTED_TILES)continue
            estimated+=rawEstimate(tiles,base,m.topo?:m.overlays).mib;actual+=r.bytes/1048576.0
        }
        if(estimated>=5)sizeFactor=(actual/estimated).coerceIn(.5,8.0)
    }
    fun regions(callback:(List<OfflineStore.Region>)->Unit){offlineQueries.execute{val rows=offline.regions();runCatching{calibrate(rows)};runCatching{savedDetail=SavedDetail.of(rows.mapNotNull{it.metadata})};view.post{if(!dead){val left=rows.filter{it.id !in goneRegions};knownRegions=left;callback(left)}}}}
    fun renameRegion(id:String,name:String,callback:()->Unit){offlineQueries.execute{offline.rename(id,name);view.post{if(!dead)callback()}}}
    /** Regions deleted since the app started: never listed again, even by a list read just before. */
    private val goneRegions=HashSet<String>()
    /** The saved regions as last listed, without deleted ones (null before the first list). Main thread. */
    var knownRegions:List<OfflineStore.Region>?=null;private set
    /** Deletes a region: gone from [regions] and [knownRegions] at once, whatever is downloading;
     * its files are erased after, behind any download. Main thread. */
    fun removeRegion(id:String,callback:()->Unit){
        goneRegions+=id;knownRegions=knownRegions?.filter{it.id!=id}
        // Its own thread: not behind the list's size sums, and not dropped if the app closes now.
        Thread({runCatching{offline.delete(id)};refreshSavedDetail();view.post{if(!dead)callback()};sweepRegions()},"RidgelineRegionDelete").start()
    }
    private fun sweepRegions(){runCatching{downloadJobs.execute{runCatching{offline.sweep()}}}}
    fun cancelDownload(){downloadCancel.set(true);regionPrefetch?.close();downloadLease?.release(true)}
    /** How the last region download ended: "Ready", "cancelled" (Stop) or "failed". Read in
     * its done callback (a download in parts goes on only after "Ready"). */
    private class MissingTiles(val count:Int):IOException("$count tiles missing")
    @Volatile var lastDownloadOutcome="Ready";private set
    /** The saved region the latest download writes to (set once it has begun). */
    @Volatile var downloadRegionId:String?=null;private set
    /** [base]: imagery to download; [includeTopo]: also NZ Topo and the mapped
     * overlays (Capacitor's option); [resume]: continue that region in place. */
    internal fun downloadRegion(name:String,bounds:Bounds,maxZoom:Int,base:MapSettings.Base=mapSettings.state.base,includeTopo:Boolean=true,resume:String?=null,
                                painted:Map<Int,Int>?=null,
                                /** Run first on the download thread with a fetch that keeps what it gets in
                                 * the region (null when not to be had): a Te Araroa download's huts and pages. */
                                extra:(((String)->ByteArray?)->Unit)?=null,
                                /** Lines whose elevation profiles must work offline (their preview's
                                 * elevation tiles, and the detailed one's to the region's detail). */
                                profiles:List<List<Coordinate>> = emptyList(),
                                /** A saved region this download replaces once it is complete (an edited
                                 * region): files both use are kept; the old one's other files go with it. */
                                replaces:String?=null,
                                /** More imagery to save in the same region (a region of several maps). */
                                also:List<MapSettings.Base> = emptyList(),
                                /** Names, tracks and huts (vector overlays) on their own; null: with NZ Topo, as [includeTopo]. */
                                labels:Boolean?=null,
                                /** Cells painted along a track or route (kept with the region for editing). */
                                line:Set<Int>?=null,
                                progress:(String)->Unit,done:()->Unit){
        val display=mapSettings.state.copy(base=base);val detail=if(display.base==MapSettings.Base.TOPO)minOf(maxZoom,TOPO_MAX_ZOOM)else maxZoom
        // A painted area downloads exactly its painted cells, each to its own detail.
        val tiles=if(painted!=null)PaintedArea.tilesOf(painted,finestOf(listOf(display.base)+also)).map{Id(it.z,it.x,it.y)}.also{require(it.size<=MAX_PAINTED_TILES){"Too large: paint a smaller area or lower the detail."}}else regionTiles(bounds,detail)
        val encoded=painted?.let{PaintedArea.encode(it)};downloadCancel.set(false);downloadRegionId=resume
        val overlays=display.base!=MapSettings.Base.TOPO&&(labels?:includeTopo)
        val topoRaster=display.base!=MapSettings.Base.TOPO&&includeTopo
        val extras=also.filter{it!=display.base&&it!=MapSettings.Base.TOPO}.map{b->val shown=display.copy(base=b)
            NativeImagery(context,::fetch,{z,x,y->linz("aerial",Id(z,x,y),"webp")},overviews,::checkPreparation,::localImage,{shown},{file,offset->OverviewStream.tileUrl(overviewBase,file,offset)},::hostedFile,{file,offset->OverviewStream.correctedUrl(overviewBase,file,offset)})}
        // NZ Topo as drawn now: Topo250 or Topo50 by the chosen switch (TopoLayers).
        fun topoUrl(id:Id)=linz(TopoLayers.layer(id.z,display.topoSwitch,context.resources.displayMetrics.density.toDouble()),id,"webp")
        val downloadImagery=NativeImagery(context,::fetch,{z,x,y->linz("aerial",Id(z,x,y),"webp")},overviews,::checkPreparation,::localImage,{display},{file,offset->OverviewStream.tileUrl(overviewBase,file,offset)},::hostedFile,{file,offset->OverviewStream.correctedUrl(overviewBase,file,offset)})
        // Kept going, with its notification, when the phone is locked or the app left.
        DownloadKeeper.begin(context.applicationContext,name.removeSuffix(UNSAVED)){cancelDownload()}
        downloadJobs.execute{
            val region=resume?.let{offline.reopen(it)}?:offline.begin(name,OfflineStore.Metadata(bounds,detail,display.base.name,if(labels!=null)overlays else includeTopo,encoded,also.filter{it!=display.base&&it!=MapSettings.Base.TOPO}.map{it.name},if(labels!=null)topoRaster else null,System.currentTimeMillis(),line?.takeIf{it.isNotEmpty()}?.let{l->PaintedArea.encode(l.associateWith{0})},replaces));downloadRegionId=region;refreshSavedDetail();regionContext.set(region);regionBatch.set(ArrayList());regionJoin.set(ArrayList());val demDone=HashSet<Id>()
            // Pacing: network starts in the last minute (all of the app's requests).
            val starts=java.util.ArrayDeque<Pair<Long,Long>>()
            fun pace(){
                while(true){
                    check(!dead&&!downloadCancel.get()){ "Download cancelled" }
                    val now=android.os.SystemClock.elapsedRealtime();val total=transport.stats().getValue("networkStarts")
                    starts.addLast(now to total);while(starts.size>1&&now-starts.first.first>60_000)starts.removeFirst()
                    if(DownloadPace.allows(total-starts.first.second,now-starts.first.first))return
                    Thread.sleep(100)
                }
            }
            val prefetch=OfflinePrefetch(transport);regionPrefetch=prefetch;transport.region(true,DownloadLimits.REGION_DOC)
            /** Elevation some tile ahead has asked for: that tile comes first, so it takes it. */
            val demAsked=HashSet<Id>()
            fun forget(){prefetch.reset();demAsked.clear();regionSources.set(null)}
            fun checkActive(){check(!dead&&!downloadCancel.get()){ "Download cancelled" }}
            fun inputs(id:Id):List<ResourceKey>{
                val urls=ArrayList(downloadImagery.inputs(id.z,id.x,id.y));for(more in extras)urls+=more.inputs(id.z,id.x,id.y)
                if(overlays&&id.z in 7..15)urls+=vectorUrl(id.z,id.x,id.y)
                if(topoRaster&&id.z<=TOPO_MAX_ZOOM)urls+=topoUrl(id)
                val dz=min(id.z,PaintedArea.ELEVATION_ZOOM);val f=1 shl(id.z-dz);val n=1 shl dz
                if(display.base!=MapSettings.Base.TOPO)for(dy in -1..1)for(dx in -1..1){val dem=Id(dz,Math.floorMod(id.x/f+dx,n),(id.y/f+dy).coerceIn(0,n-1));if(dem !in demDone&&demAsked.add(dem))urls+=linz("elevation",dem,"png")}
                return urls.distinct().map{ResourceKey(it,false)}
            }
            fun dem(id:Id){
                if(!demDone.add(id))return;checkActive()
                val pixels=try{demPixels(fetch(linz("elevation",id,"png")))}catch(e:TileHttpException){if(e.code==404&&id.z>0)null else{demDone.remove(id);throw e}}
                    catch(e:Exception){demDone.remove(id);throw e}
                if((pixels==null||pixels.any{!it.isFinite()})&&id.z>0)dem(id.parent())
            }
            var savedPercent=-1;var stageText="";var fullStorage=false
            // Mobile data: a large download asks first, and may wait for Wi-Fi (also when Wi-Fi drops part way).
            val choice=java.util.concurrent.atomic.AtomicReference(lastChoice?.takeIf{android.os.SystemClock.elapsedRealtime()-it.first<60_000}?.second);var asked=false
            val whole=estimateIds(tiles,base,includeTopo).mib*(1+extras.size)
            fun gate(left:Double){
                if(!DataSaver.holds(metered,choice.get(),left))return
                flushBatch(region)
                if(choice.get()==null&&!asked){asked=true;view.post{if(!dead)onMeteredDownload?.invoke(left.roundToInt()){choice.set(it)}?:choice.set(DataSaver.Choice.WIFI)}}
                view.post{if(!dead){progress(if(stageText.isEmpty())"Waiting for Wi-Fi" else "$stageText · Waiting for Wi-Fi");DownloadKeeper.progress(context,"Waiting for Wi-Fi",null)}}
                while(DataSaver.holds(metered,choice.get(),left)){checkActive();Thread.sleep(300)}
            }
            /** [work], tried again while its failure may pass (no signal, a busy server): the
             * download waits rather than ends. */
            fun <T> patient(most:Int=100,work:()->T):T{
                var tries=0
                while(true)try{return work()}catch(e:Exception){
                    checkActive()
                    val wait=(if(tries<most)DownloadRetry.wait(e,tries) else null)?:throw e
                    tries++;forget()
                    val why=if(e is TileHttpException)"Map server busy, trying again" else "Waiting for a connection"
                    if(tries>1||wait>4000)view.post{if(!dead){progress(if(stageText.isEmpty())why else "$stageText · $why");DownloadKeeper.progress(context,why,null)}}
                    val until=android.os.SystemClock.elapsedRealtime()+wait
                    while(android.os.SystemClock.elapsedRealtime()<until){checkActive();Thread.sleep(250)}
                }
            }
            try{
                // The walker's extras first (small): usable offline even if the map stops part way.
                // Each stage counts up in the bar: "Huts and pages · 3 / 12", "DOC tracks · 40 / 140", "Map · 1,240 / 5,600".
                fun stage(name:String,done:Int,total:Int){val text=String.format(java.util.Locale.ROOT,"%s · %,d / %,d",name,done,maxOf(total,1));stageText=text
                    view.post{if(!dead){progress(text);val f=if(name=="Map")done.toDouble()/maxOf(total,1) else null;DownloadKeeper.progress(context,if(f!=null)"${(f*100).toInt()}%" else name,f)}}}
                if(resume==null)gate(whole)
                if(extra!=null){stage("Huts and pages",0,1)
                    // The walker's extras report each step by asking for STEP (no fetch): "step:3/12".
                    extra{url->checkActive()
                        if(url.startsWith(STEP)){val (i,n)=url.removePrefix(STEP).split("/").map{it.toIntOrNull()?:0};stage("Huts and pages",i,n);null}
                        else stored(url)?:try{patient(3){fetch(url)}}catch(e:Exception){checkActive();null}}}
                // DOC's walks in the area: their lines, the walk list, and each walk's details,
                // line, page and alerts, so a tapped track opens with its profile offline.
                // Only walks whose line runs through the area itself (DOC's data squares are about
                // 30 x 40 km, so every walk touching them was saved before, up to 200, often most
                // of them outside the area); their files are fetched eight walks at a time.
                run{
                    stage("DOC tracks",0,1)
                    fun keep(url:String)=stored(url)?:try{patient(3){fetch(url)}}catch(e:Exception){checkActive();null}
                    val infos=keep(DocWalks.listUrl())?.let{runCatching{DocWalks.parseList(String(it,Charsets.UTF_8))}.getOrNull()}.orEmpty()
                    val guids=LinkedHashSet<String>()
                    val dataTiles=DocWalks.dataTiles(bounds.west,bounds.south,bounds.east,bounds.north,painted)
                    for((i,xy) in dataTiles.withIndex()){checkActive();val (x,y)=xy;stage("Finding DOC tracks",i,dataTiles.size)
                        keep(DocWalks.linesUrl(DocWalks.DATA_ZOOM,x,y))?.let{runCatching{DocTracks.parseWalkLines(String(it,Charsets.UTF_8))}.getOrNull()}
                            ?.forEach{if(it.guid !in guids&&walkInArea(it,bounds,painted))guids+=it.guid}}
                    val walks=guids.take(MAX_REGION_WALKS)
                    fun files(g:String)=listOf(DocTracks.walkByGuidUrl(g),DocTracks.lineUrl(g),
                        infos[g]?.page?.takeIf{it.startsWith("https://")}?:"https://www.doc.govt.nz/link/${g.replace("-","")}.aspx",
                        "https://www.doc.govt.nz/api/alerts/guid/${g.lowercase()}")
                    for(start in walks.indices step WALK_BATCH){checkActive()
                        val chunk=walks.subList(start,minOf(walks.size,start+WALK_BATCH));val urls=chunk.flatMap(::files)
                        // Those not on the phone are all asked for at once (the transport runs them
                        // side by side), then kept in order as each arrives.
                        val keys=offline.keysOf(urls);val have=offline.existing(keys)
                        val lease=transport.consumer(1000,true)
                        try{
                            for((u,k) in urls.zip(keys))if(k !in have)lease.acquire(resourceKey(u))
                            regionSources.set(lease)
                            for((i,u) in urls.withIndex()){checkActive();if(i%4==0)stage("DOC tracks",start+i/4,walks.size);keep(u)}
                        }finally{regionSources.set(null);lease.release(true)}
                    }
                }
                for(line in profiles)for(fine in listOf(false,true)){
                    val plan=RouteProfile.plan(line,fine,null)
                    val urls=plan.tiles.filter{!fine||it.z<=detail}.map{linz("elevation",Id(it.z,it.x,it.y),"png")}
                    for(some in urls.chunked(OfflinePrefetch.FILES)){pace()
                        val keys=offline.keysOf(some);val have=offline.existing(keys);val lease=transport.consumer(1000,true)
                        try{for((u,k) in some.zip(keys))if(k !in have)lease.acquire(resourceKey(u))
                            regionSources.set(lease)
                            for(u in some){checkActive();if(stored(u)==null)runCatching{fetch(u)}}
                        }finally{regionSources.set(null);lease.release(true)}}
                }
                transport.region(true)
                var index=0;val missed=ArrayList<Id>();var inRow=0
                var aheadKeys:List<List<String>> = emptyList();var knownStored:Set<String> = emptySet()
                // Every file a tile needs: its imagery (each map), labels, Topo and the elevation around it.
                fun tileUrls(id:Id):List<String>{
                    val urls=ArrayList(downloadImagery.inputs(id.z,id.x,id.y));for(more in extras)urls+=more.inputs(id.z,id.x,id.y)
                    if(overlays&&id.z in 7..15)urls+=vectorUrl(id.z,id.x,id.y)
                    if(topoRaster&&id.z<=TOPO_MAX_ZOOM)urls+=topoUrl(id)
                    val dz=min(id.z,PaintedArea.ELEVATION_ZOOM);val f=1 shl(id.z-dz);val n=1 shl dz
                    if(display.base!=MapSettings.Base.TOPO)for(dy in -1..1)for(dx in -1..1)urls+=linz("elevation",Id(dz,Math.floorMod(id.x/f+dx,n),(id.y/f+dy).coerceIn(0,n-1)),"png")
                    return urls.distinct()
                }
                fun say(i:Int){
                    if(i%5==0||i==tiles.lastIndex)stage("Map",i+1,tiles.size)
                    // How far it got, kept with the region (a stopped or interrupted download shows it).
                    val percent=(i+1)*100/tiles.size;if(percent>savedPercent&&percent<100){savedPercent=percent;offline.status(region,"Downloading · $percent%")}
                }
                fun save(at:Int,list:List<Id>){
                    val id=list[at];pace()
                    regionSources.set(prefetch.advance(at,list.size){inputs(list[it])})
                    downloadImagery.save(id.z,id.x,id.y)
                    for(more in extras)more.save(id.z,id.x,id.y)
                    if(overlays&&id.z in 7..15)try{fetch(vectorUrl(id.z,id.x,id.y))}catch(e:TileHttpException){if(e.code!=404)throw e}
                    if(topoRaster&&id.z<=TOPO_MAX_ZOOM)try{fetch(topoUrl(id))}catch(e:TileHttpException){if(e.code!=404)throw e}
                    val dz=min(id.z,PaintedArea.ELEVATION_ZOOM);val f=1 shl(id.z-dz);val n=1 shl dz
                    if(display.base!=MapSettings.Base.TOPO)for(dy in -1..1)for(dx in -1..1)dem(Id(dz,Math.floorMod(id.x/f+dx,n),(id.y/f+dy).coerceIn(0,n-1)))
                }
                while(index<tiles.size){val id=tiles[index]
                    checkActive()
                    // Already on the phone (an edit, a resume, an area another region holds): the tile's
                    // files join this region, nothing fetched or decoded again.
                    // Looked up 200 tiles at a time: one query, not one per tile.
                    if(index%200==0){val ahead=tiles.subList(index,minOf(tiles.size,index+200)).map{offline.keysOf(tileUrls(it))};aheadKeys=ahead;knownStored=offline.existing(ahead.flatten())}
                    val keys=aheadKeys.getOrNull(index%200)?:offline.keysOf(tileUrls(id))
                    if(keys.isNotEmpty()&&knownStored.containsAll(keys)){
                        regionJoin.get()?.addAll(keys);if((regionJoin.get()?.size?:0)>=KEEP_BATCH*8)flushBatch(region)
                        say(index);index++;continue
                    }
                    // One tile that cannot be had does not end the download: it is tried once more at
                    // the end. A dozen in a row is the source itself gone, or the phone full.
                    gate(whole*(tiles.size-index)/tiles.size)
                    try{patient{save(index,tiles)};inRow=0}
                    catch(e:Exception){checkActive();if(DownloadRetry.storageFull(e)||++inRow>=12)throw e;missed+=id}
                    say(index);index++
                }
                forget()
                // A tile the source does not have (404) is as complete as it will be.
                val lost=missed.indices.count{i->try{patient(3){save(i,missed)};false}catch(e:Exception){checkActive();if(DownloadRetry.storageFull(e))throw e;(e as? TileHttpException)?.code!=404}}
                flushBatch(region)
                if(lost>0)throw MissingTiles(lost)
                flushBatch(region)
                offline.status(region,"Ready")
                // An edit, complete: it takes the original's place, under the original's name.
                // (An edit of a stopped edit's copy replaces the copy and the region it was of.)
                if(replaces!=null&&replaces!=region){val older=offline.metadataOf(replaces)?.replaces;offline.replace(replaces,region);if(older!=null&&older!=region)offline.replace(older,region);runCatching{offline.rename(region,name.removeSuffix(UNSAVED));offline.updateMetadata(region){it.copy(replaces=null)}}}
                lastDownloadOutcome="Ready"
            }catch(e:Exception){runCatching{flushBatch(region)};val stopped=downloadCancel.get()||dead;fullStorage=DownloadRetry.storageFull(e);lastDownloadOutcome=if(stopped)"cancelled" else if(fullStorage)"full" else "failed"
                val at=if(savedPercent>=0)" · $savedPercent%" else ""
                offline.status(region,(if(stopped)"Partial · cancelled" else if(fullStorage)"Partial · storage full" else if(e is MissingTiles)"Partial · ${e.count} tiles missing" else "Partial · source unavailable")+at)
                // An edit that did not finish: the region it was to replace stays as it was; this
                // copy says what it is (Resume finishes it).
                if(replaces!=null&&replaces!=region)runCatching{offline.rename(region,name.removeSuffix(UNSAVED)+UNSAVED)}}
            finally{lastChoice=choice.get()?.let{android.os.SystemClock.elapsedRealtime() to it};regionBatch.remove();regionJoin.remove();regionSources.remove();prefetch.close();transport.region(false);if(regionPrefetch===prefetch)regionPrefetch=null;regionContext.remove();refreshSavedDetail()
                val app=context.applicationContext;val how=when(lastDownloadOutcome){"Ready"->"Saved for offline use";"full"->"Stopped: the phone's storage is full";"cancelled"->null;else->"Stopped${if(savedPercent>=0)" at $savedPercent%" else ""}. Open Razorback to resume."}
                android.os.Handler(android.os.Looper.getMainLooper()).post{DownloadKeeper.end(app,how);if(!dead)done()}}
        }
    }
    private val profileJobs=Executors.newSingleThreadScheduledExecutor()
    private var profileJob:Future<*>?=null
    private val profileRevision=AtomicLong()
    private data class ProfileDelivery(val revision:Long,val values:List<NativeGeo.ProfilePoint>,val quality:IntArray,val callback:(List<NativeGeo.ProfilePoint>)->Unit)
    @Volatile private var profileDelivery:ProfileDelivery?=null
    private val refineLock=Any();private var refineWake:ScheduledFuture<*>?=null
    fun cancelProfile(){profileRevision.incrementAndGet();profileJob?.cancel(true);profileDelivery=null;synchronized(refineLock){refineWake?.cancel(false);refineWake=null}}
    private fun profileRasters()=synchronized(decoded){decoded.values.map{it.raster}.associateBy{it.id}}
    private fun localProfile(point:Coordinate,quality:Int,rasters:Map<GpuUploadQueue.Id,Dem>,zooms:List<Int>):Pair<Double,Int>?{
        val mx=(point.longitude+180)/360;val my=(1-asinh(tan(Math.toRadians(point.latitude)))/PI)/2
        for(z in zooms)if(z>quality){val n=1 shl z;val id=GpuUploadQueue.Id(z,floor(mx*n).toInt(),floor(my*n).toInt());if(id !in rasters)continue;val height=DemSampling.point(z,mx,my){rasters[it]}?.toDouble();if(height!=null&&height.isFinite())return height to z}
        return null
    }
    private fun refineProfileSoon(){
        if(profileDelivery==null||dead||profileJobs.isShutdown)return
        synchronized(refineLock){if(refineWake!=null&&!refineWake!!.isDone)return;refineWake=profileJobs.schedule({
            synchronized(refineLock){refineWake=null};val old=profileDelivery?:return@schedule
            if(old.revision!=profileRevision.get())return@schedule
            val rasters=profileRasters();val zooms=rasters.keys.map{it.z}.distinct().sortedDescending();val quality=old.quality.copyOf();var changed=false
            val values=old.values.mapIndexed{i,p->localProfile(p.point,quality[i],rasters,zooms)?.let{(height,z)->quality[i]=z;changed=changed||p.height!=height;p.copy(height=height)}?:p}
            if(old.revision!=profileRevision.get())return@schedule
            profileDelivery=old.copy(values=values,quality=quality)
            if(changed)view.post{if(!dead&&old.revision==profileRevision.get())old.callback(values)}
        },150,TimeUnit.MILLISECONDS)}
    }
    private val profileFetches=Executors.newFixedThreadPool(4){Thread(it,"ridgeline-profile").apply{isDaemon=true}}
    /** Capacitor's profile engine: a quick preview, then 5 m samples from z17
     * LINZ elevation (2 m in view at zoom 15+). [detail] false stops after the
     * preview (while drawing); [previewFirst] false keeps the current chart
     * until the refined result arrives. */
    fun profile(points:List<Coordinate>,detail:Boolean,focus:RouteProfile.Bounds?,previewFirst:Boolean=true,callback:(List<NativeGeo.ProfilePoint>,Boolean)->Unit){
        cancelProfile();val revision=profileRevision.get()
        val route=points.toList()
        profileJob=profileJobs.schedule({
            val stale={dead||revision!=profileRevision.get()||Thread.currentThread().isInterrupted}
            fun stage(fine:Boolean):Boolean{
                val result=sampleProfile(route,fine,if(fine)focus else null,stale)?:return false
                val final=fine||!detail
                profileDelivery=ProfileDelivery(revision,result.values,result.zooms,{values->callback(values,final)})
                view.post{if(!dead&&revision==profileRevision.get())callback(result.values,final)}
                refineProfileSoon()
                return true
            }
            if(previewFirst||!detail){if(!stage(false))return@schedule}
            if(detail)stage(true)
        },if(detail)220 else 350,TimeUnit.MILLISECONDS)
    }
    /** Elevation samples along [route] (a quick pass, or 5 m samples from z17
     * with [fine]); null when [stale] turns true. */
    private fun sampleProfile(route:List<Coordinate>,fine:Boolean,focus:RouteProfile.Bounds?,stale:()->Boolean):RouteProfile.Result?{
        val plan=RouteProfile.plan(route,fine,focus)
        val futures=plan.tiles.associateWith{id->profileFetches.submit<Dem?>{
            if(stale())null
            else{profileContext.set(true);try{raw(Id(id.z,id.x,id.y))}catch(_:Exception){null}finally{profileContext.remove()}}
        }}
        val fetched=HashMap<GpuUploadQueue.Id,Dem?>()
        try{for((id,future) in futures){if(stale())return null;fetched[id]=try{future.get()}catch(e:java.util.concurrent.ExecutionException){null}}}
        catch(_:InterruptedException){return null}
        finally{if(stale())futures.values.forEach{it.cancel(true)}}
        val result=RouteProfile.sample(plan,fetched,{id->profileContext.set(true);try{raw(Id(id.z,id.x,id.y))}catch(_:Exception){null}finally{profileContext.remove()}},stale)
        return if(stale())null else result
    }
    private val trackJobs=Executors.newSingleThreadExecutor{Thread(it,"ridgeline-track-profile").apply{isDaemon=true}}
    private val trackRevision=AtomicLong()
    /** A DOC track's elevation, apart from the route profile (neither cancels
     * the other): a quick pass, then 5 m samples ([callback]'s flag: final). */
    fun trackProfile(points:List<Coordinate>,callback:(List<NativeGeo.ProfilePoint>,Boolean)->Unit){
        val revision=trackRevision.incrementAndGet();val route=points.toList()
        runCatching{trackJobs.execute{
            val stale={dead||revision!=trackRevision.get()}
            for(fine in listOf(false,true)){val result=sampleProfile(route,fine,null,stale)?:return@execute
                view.post{if(!dead&&revision==trackRevision.get())callback(result.values,fine)}}
        }}
    }
    fun cancelTrackProfile(){trackRevision.incrementAndGet()}
    private val compareJobs=Executors.newSingleThreadExecutor{Thread(it,"ridgeline-compare-profile").apply{isDaemon=true}}
    /** Compare's profiles: 5 m samples along [points], one line at a time, cancelling neither
     * the route's nor the track's profile ([callback]: empty when it could not be read). */
    fun compareProfile(points:List<Coordinate>,callback:(List<NativeGeo.ProfilePoint>)->Unit){
        val route=points.toList()
        runCatching{compareJobs.execute{
            val values=runCatching{sampleProfile(route,true,null){dead}?.values}.getOrNull()?:emptyList()
            view.post{if(!dead)callback(values)}
        }}.onFailure{callback(emptyList())}
    }
    /** A quick elevation pass along [points] for work in the background (saving a download's
     * weather): blocking, and neither the route's nor the track's profile is cancelled. */
    fun profileNow(points:List<Coordinate>):List<NativeGeo.ProfilePoint>? = if(dead)null else runCatching{sampleProfile(points.toList(),false,null){dead}?.values}.getOrNull()
    fun memoryPressure(){
        pipelinePauseUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(30)
        for(task in jobs.values){task.inputs.clear();task.decodeWait.clear()}
        synchronized(ready){val it=ready.entries.iterator();while(it.hasNext()){val row=it.next();if(row.key !in wanted){readyBytes-=row.value.capacity();it.remove()}}}
        transport.memoryPressure();clearWarm()
        synchronized(decoded){while(decoded.size>minOf(16,demLimit))decoded.remove(decoded.keys.first())}
    }
    fun setActive(value:Boolean){active=value;if(value){readNetwork();cameraChanged()}else{transport.batchDemand{for(task in jobs.values)task.cancel();clearWarm()}}}
    fun close() {
        if(CardMapImage.source===cardTiles)CardMapImage.source=null
        runCatching{connectivity?.unregisterNetworkCallback(networkCallback)}
        escapedWrites.drain()
        runCatching{storedWork.execute{storedTiles.save()};storedWork.shutdown()}
        derivedReads.close()
        dead = true;transport.batchDemand{for(task in jobs.values)task.cancel();clearWarm();transport.close()};localImages.close();preparedWrites.close();attachmentJobs.shutdown();downloadCancel.set(true);downloadJobs.shutdown();offlineQueries.shutdownNow(); profileRevision.incrementAndGet();profileJob?.cancel(true);profileJobs.shutdownNow();trackJobs.shutdownNow();profileFetches.shutdownNow();timer?.cancel(true); scheduler.shutdownNow(); geometryWorkers.shutdownNow();imageWorkers.shutdownNow()
        client.dispatcher.cancelAll(); client.dispatcher.executorService.shutdown(); synchronized(ready) { ready.clear(); readyBytes=0 }; synchronized(decoded) { decoded.clear() }
        // Closing pooled TLS connections writes to the network: never on the main thread (a
        // relaunch, e.g. after a font or display size change, would crash with NetworkOnMainThread).
        Thread({runCatching{client.connectionPool.evictAll()}},"ridgeline-close-connections").start()
        Thread({downloadJobs.awaitTermination(60,TimeUnit.SECONDS);offlineQueries.awaitTermination(5,TimeUnit.SECONDS);profileJobs.awaitTermination(60,TimeUnit.SECONDS);trackJobs.awaitTermination(60,TimeUnit.SECONDS);geometryWorkers.awaitTermination(60,TimeUnit.SECONDS);imageWorkers.awaitTermination(60,TimeUnit.SECONDS);attachmentJobs.awaitTermination(60,TimeUnit.SECONDS);localImages.awaitClosed();transport.awaitClosed();runCatching{overviews.close()};runCatching{offline.close()};runCatching{client.cache?.close()}},"ridgeline-offline-close").start()
    }
    init{
        readNetwork()
        runCatching{connectivity?.registerDefaultNetworkCallback(networkCallback)}
        refreshSavedDetail();sweepRegions()
        // DNS, TCP and TLS for both providers overlap start-up instead of
        // delaying the first visible tiles.
        if(!offlineOnly)runCatching{scheduler.execute{if(!dead&&!offlineOnly)backend.warm(WARM_ORIGINS)}}
        imageryReady.whenComplete{_,error->if(error==null)cameraChanged()else view.post{if(!dead)view.onStatus("Imagery metadata unavailable")}}
        view.onInvalidUpload={tile->
            for(geometry in listOf(true,false)){
                if(tile.kind==GpuUploadQueue.Kind.GEOMETRY&&!geometry||tile.kind==GpuUploadQueue.Kind.IMAGE&&geometry)continue
                val source=Source(Id(tile.id.z,tile.id.x,tile.id.y),geometry)
                val bytes=if(geometry)tile.heights else tile.rgba
                val removed=synchronized(ready){if(ready[source]===bytes){readyBytes-=ready.remove(source)!!.capacity();true}else false}
                // Do not re-offer the same permanently invalid buffer each frame.
                if(removed)failures[source]=Failure(1,Long.MAX_VALUE)
            }
            view.onStatus("Invalid prepared tile; see loading diagnostics")
        }
    }
}
