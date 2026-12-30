package nz.ridgeline.nativeapp

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.*
import kotlin.math.*

/** Visible source tiles only; one optional background transfer shares the existing transport. */
internal class MapLayers(private val view:TerrainView,private val loader:TileLoader):AutoCloseable {
    internal companion object{
        /** Capacitor's topographic source: maxzoom 14, overzoomed beyond. */
        const val VECTOR_MAX_ZOOM=14
        const val PARALLEL_TILES=4
        /** Newly arrived overlay tiles appear within this time while moving. */
        const val GESTURE_PUBLISH_MILLIS=100L
        /** View selection runs at most this often, never postponed by movement. */
        const val SELECTION_MILLIS=50L
        /** Hunting permit area outline and name colours (blaze orange). */
        val HUNTING_LINE=0xF0FF6A13.toInt();val HUNTING_TEXT=0xFFFFA25F.toInt()
        /** Hunting areas shaded by translucent blaze-orange hatching under their outline. */
        val HUNTING_HATCH=0x4DFF6A13
        /** Te Araroa: the trail's red on a dark edge, its bypasses dashed, as on the website. */
        val TA_LINE=0xFFEF3B5D.toInt();val TA_HALO=0xBF280A10.toInt();val TA_OPTION=0xE6EF3B5D.toInt()
        /** Food stops and shops by kind: supermarket, store, café, send a box. */
        fun foodColour(kind:String)=FoodIcons.colour(kind)
        /** Label keys: taps on them open Te Araroa's pages ([TA_NAME]: the trail). */
        const val POWER_PLACEMENT_MILLIS=200L;const val POWER_SELECTION_MILLIS=250L
        const val TA_NAME="te-araroa-name";const val TA_STOP="te-araroa-stop";const val TA_SHOP="te-araroa-shop";const val TA_PLACE="te-araroa-place"
        /** The data zoom Te Araroa's lines are simplified for, by camera zoom. */
        fun taZoom(zoom:Double)=when{zoom<7->5;zoom<9.5->8;zoom<12->11;else->13}
        /** DOC's walks drawn from this zoom, until the map's own tracks start (its
         * vector tiles carry tracks from zoom 12 only): lines only, no names. */
        const val FAR_TRACKS_ZOOM=9.0
        const val NEAR_TRACKS_ZOOM=12.0
        /** The trail's name lettering (IM FELL English SC, OFL; assets/te-araroa). */
        const val TA_FONT="te-araroa/IMFellEnglishSC-Regular.ttf"
        const val TA_ORDER=1_000_000
        /** The painted Te Araroa name's height (dp) at the middle of its zoom band. */
        const val NAME_PX=12.0
        /** Large DOC walks (Great Walks, circuits, multi-day walks) named from here, one
         * zoom before the map's own track names start (zoom 12, as Capacitor). */
        const val FAR_NAMES_ZOOM=11.0
        /** How far from a track line (in dp on screen) a tap still opens it. */
        const val TAP_DP=18.0
        /** The map's track style at its first zoom (topography-style.json nz-tracks, -halo). */
        val TRACK_HALO=0xCC0F1E1F.toInt();val TRACK_LINE=0xFFF6DB94.toInt()
        /** Styled zoom bands kept per tile. */
        const val STYLES_PER_TILE=3
        /** Map tiles followed for a tapped track's line (zoom 14, ~1.7 km in NZ). */
        const val TRACK_TILES=160
        /** Map tiles visited along a large DOC walk (about 200 km of track). */
        const val WALK_TILES=240
        /** Map tiles read around a walk for its start and end options (zoom 14, about 1.7 km). */
        const val AREA_TILES=120
        /** The map this far around DOC's line is read for a walk's options. */
        const val AREA_METERS=2000.0
        /** DOC connections are re-warmed this often while track names are shown. */
        const val WARM_MILLIS=240_000L
        /** Start a request on a fresh consumer. Any refusal releases the consumer
         * and returns null: a closed transport throws IllegalStateException, but
         * its 512-request guard throws IllegalArgumentException, which used to
         * escape and leak the slot. Four leaks (after a busy area such as
         * Wanaka) stopped all overlay downloads for the rest of the session. */
        fun <T> startLeased(consumer:TileTransport.Consumer,start:()->T):T?=try{start()}catch(_:Exception){consumer.release(true);null}
        /** Retry a refused request after this long. */
        const val REFUSED_RETRY_MILLIS=750L
        /** An overlay download outstanding this long is released and retried:
         * a request whose result never arrives must not hold one of the four
         * slots while its tile stays in view (overlays then stopped until the
         * map was moved away or overlays were toggled). */
        const val STALE_LEASE_MILLIS=20_000L
        /** Download rank of DOC pages read only for map names: after every map
         * tile (those rank 0 to 24 in view order). */
        const val BACKGROUND_RANK=150
        /** DOC walk pages read at once for map names. */
        const val NAMING_ROUTES=2
        /** Tile zooms read to follow tracks between two taps, finest first. */
        val FOLLOW_ZOOMS=listOf(14,13,12)
        /** The first of [zooms] whose tiles over [points] widened by [margin]
         * metres number at most [AREA_TILES], or null. */
        fun areaZoom(points:List<Coordinate>,margin:Double,zooms:List<Int>):Int?{
            val lat=points.sumOf{it.latitude}/points.size;val dy=margin/111_320.0;val dx=dy/cos(Math.toRadians(lat))
            return zooms.firstOrNull{z->val n=(1 shl z).toDouble()
                val x0=floor((points.minOf{it.longitude}-dx+180)/360*n).toInt();val x1=floor((points.maxOf{it.longitude}+dx+180)/360*n).toInt()
                val y0=floor(CameraMath.mercatorY(points.maxOf{it.latitude}+dy)*n).toInt();val y1=floor(CameraMath.mercatorY(points.minOf{it.latitude}-dy)*n).toInt()
                (x1-x0+1)*(y1-y0+1)<=AREA_TILES}
        }
        /** A tap this close (dp) to a hut's dot locks onto the hut. */
        const val HUT_TAP_DP=24.0
        private const val HUT_RING="hut"
        /** The same on NZ Topo, where tracks are often beside the hut's small printed square. */
        const val PRINTED_HUT_TAP_DP=16.0
        /** What taps on NZ Topo need of the map's tiles: its tracks and huts. */
        private val PRINTED_LAYERS=setOf("streets","pois")
        /** A dragged point slides along track this close to where the drag began (finely split). */
        const val DRAG_SPLIT_METERS=2000.0
        /** Leases older than [limit] at [now], given their start times. */
        /** One tile's pieces of the foot track [name], clipped to the tile, and
         * the neighbouring tiles the track continues into (a piece ending on an
         * edge or corner). */
        fun trackPieces(id:GpuUploadQueue.Id,features:List<VectorTile.Feature>,name:String):Pair<List<List<VectorTile.Point>>,List<GpuUploadQueue.Id>>{
            val b=id.bounds;val eps=(b[2]-b[0])*1e-6;val n=1 shl id.z
            val parts=ArrayList<List<VectorTile.Point>>();val next=LinkedHashSet<GpuUploadQueue.Id>()
            // The same name however written ("Mt Iron Track" on the map, "Mount Iron Track" at DOC).
            for(f in features)if(f.layer=="streets"&&f.properties["kind"]=="track"&&(f.properties["name"] as? String)?.let{it==name||DocWalks.sameName(it,name)}==true)for(path in f.paths)for(part in BoundaryIndex.clip(path,b))if(part.size>=2){
                parts.add(part)
                for(end in listOf(part.first(),part.last())){
                    val dx=when{abs(end.x-b[0])<eps->-1;abs(end.x-b[2])<eps->1;else->0};val dy=when{abs(end.y-b[1])<eps->-1;abs(end.y-b[3])<eps->1;else->0}
                    for((ox,oy) in listOf(dx to 0,0 to dy,dx to dy))if(ox!=0||oy!=0){
                        val t=GpuUploadQueue.Id(id.z,id.x+ox,id.y+oy);if(t.x in 0 until n&&t.y in 0 until n)next.add(t)}
                }
            }
            return parts to next.toList()
        }
        fun staleLeases(started:Map<GpuUploadQueue.Id,Long>,now:Long,limit:Long=STALE_LEASE_MILLIS)=started.filterValues{now-it>=limit}.keys
    }
    /** [mask]: source layers decoded so far. A zoom that enables another layer
     * decodes only that layer; nothing is decoded twice (previously the whole
     * tile was decoded again whenever the enabled set changed: 260 decodes for
     * 39 tiles). Styling filters layers by camera zoom itself. */
    private data class Tile(val body:TileBody,var mask:Set<String>,var features:List<VectorTile.Feature>){
        /** Names with tracks marked by their DOC walk, per (settings, zoom, DOC
         * revision): kept apart from [styles], whose lines DOC's data never changes. */
        val walkLabels=object:LinkedHashMap<Any,List<TopographyStyle.Label>>(4,.75f,true){override fun removeEldestEntry(eldest:MutableMap.MutableEntry<Any,List<TopographyStyle.Label>>)=size>STYLES_PER_TILE}
        /** [features] with tracks marked by their DOC walk, for [markedRevision]. */
        var marked:List<VectorTile.Feature>?=null;var markedRevision=-1L
        /** Styled output and packed groups (per display clip) for the most recent
         * (settings, quarter zoom) keys, so pinching back and forth reuses them. */
        val styles=object:LinkedHashMap<Any,Styled>(4,.75f,true){override fun removeEldestEntry(eldest:MutableMap.MutableEntry<Any,Styled>)=size>STYLES_PER_TILE}
    }
    private class Styled(val output:TopographyStyle.Output){val groups=HashMap<List<Double>,LineGroup>()}
    private val worker=Executors.newSingleThreadScheduledExecutor{run->Thread({android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DEFAULT);run.run()},"RidgelineCartography")}
    private val main=Handler(Looper.getMainLooper())
    private val style=TopographyStyle(view.context.assets.open("topography-style.json").bufferedReader().use{it.readText()})
    private val tiles=LinkedHashMap<GpuUploadQueue.Id,Tile>()
    /** Prepared tiles kept after they leave the view (decoded, styled, packed),
     * like MapLibre's tile cache: panning back or zooming out and in reuses
     * them with no download, decode or styling. Sized to RAM. */
    private val cachedTiles=run{
        val am=view.context.getSystemService(android.app.ActivityManager::class.java);val info=android.app.ActivityManager.MemoryInfo();am.getMemoryInfo(info)
        val gb=info.totalMem/(1L shl 30).toDouble()
        when{am.isLowRamDevice->8;gb<=3.2->24;gb<=4.2->40;else->64}
    }
    /** Mark [keep] most recently used and drop the least recently used others
     * beyond the cache size. */
    private fun trimTiles(keep:Set<GpuUploadQueue.Id>){
        for(id in keep)tiles.remove(id)?.let{tiles[id]=it}
        var excess=tiles.size-tiles.keys.count{it in keep}-cachedTiles
        val it=tiles.keys.iterator()
        while(excess>0&&it.hasNext()){if(it.next() !in keep){it.remove();excess--}}
    }
    private val retry=HashMap<GpuUploadQueue.Id,Long>()
    private var current=emptyList<GpuUploadQueue.Id>()
    // Like MapLibre's vector source: several visible tiles load in parallel and
    // keep loading during gestures. (Previously one tile at a time, none while
    // moving, so tracks could take seconds to appear after stopping.)
    private val leases=ConcurrentHashMap<GpuUploadQueue.Id,TileTransport.Consumer>()
    private fun releaseAll(){for((id,owned)in leases.entries.toList())if(leases.remove(id,owned))owned.release(true);leaseStarted.clear();releaseHunting();releaseDoc()}
    /** When each outstanding overlay download started (worker thread). */
    private val leaseStarted=ConcurrentHashMap<GpuUploadQueue.Id,Long>()
    private var staleReleases=0L;private var refused=0L
    private var leaseWatch:ScheduledFuture<*>?=null
    /** Release overlay downloads outstanding too long, then refill the slots. */
    private fun releaseStale(){
        val now=System.currentTimeMillis()
        leaseStarted.keys.retainAll(leases.keys)
        for(id in staleLeases(leaseStarted,now)){val owned=leases[id]?:continue
            if(leases.remove(id,owned)){owned.release(true);leaseStarted.remove(id);retry.remove(id);staleReleases++}}
    }
    private fun watchLeases(){
        if(closed||leases.isEmpty()||leaseWatch?.isDone==false)return
        leaseWatch=worker.schedule({leaseWatch=null;releaseStale();pump();watchLeases()},5,TimeUnit.SECONDS)
    }
    private var lastPublishAt=0L;private var lastSelectionAt=0L
    private var timer:ScheduledFuture<*>?=null;private var publication:ScheduledFuture<*>?=null;private var retryWake:ScheduledFuture<*>?=null
    @Volatile private var closed=false
    @Volatile private var active=true
    private var lastKey:Any?=null;private var lastLabels=emptyList<TopographyStyle.Label>();private var atlas=NativeLabelAtlas.empty()
    private var lastGroups=emptyList<LineGroup>();private val borderGroups=HashMap<GpuUploadQueue.Id,LineGroup>()
    private val plan=ByteBuffer.allocateDirect(32*12).order(ByteOrder.LITTLE_ENDIAN)
    private var boundary:BoundaryIndex?=null
    @Volatile private var diagnostics="Map layers: waiting for view"
    private var decoded=0L;private var lastDecodeMs=0L;private var lastBuildMs=0L;private var lastAtlasMs=0L
    private var displayState=loader.mapSettings.state
    private data class Projection(val revision:Long,val atlas:NativeLabelAtlas,val positions:FloatArray,val width:Int,val height:Int,val scale:Float)
    private val projectionRevision=java.util.concurrent.atomic.AtomicLong()
    private val projection=java.util.concurrent.atomic.AtomicReference<Projection?>()
    private val placementQueued=java.util.concurrent.atomic.AtomicBoolean()
    init{view.onLayerProjection={data,positions->
        projection.set(Projection(projectionRevision.incrementAndGet(),data,positions,view.width,view.height,view.pixelScale.toFloat()))
        schedulePlacement()
    }}
    private var lastPlacementAt=0L
    private fun schedulePlacement(){
        if(closed||!placementQueued.compareAndSet(false,true))return
        // Power saving: labels placed at most every 200 ms instead of every frame.
        val wait=if(view.powerSaving)(POWER_PLACEMENT_MILLIS-(android.os.SystemClock.uptimeMillis()-lastPlacementAt)).coerceIn(0,POWER_PLACEMENT_MILLIS)else 0L
        // Not on the cartography thread: a tap's ring waited there behind tiles being decoded.
        runCatching{spriteWorker.schedule({
            try{lastPlacementAt=android.os.SystemClock.uptimeMillis()
                val next=projection.getAndSet(null)
                if(next!=null&&!closed&&active){val start=System.nanoTime();val selection=NativeLabels.place(next.atlas,next.positions,next.width,next.height,next.scale)
                    placedTracks=trackRects(next,selection);placedHuts=hutRects(next,selection)
                    main.post{if(!closed&&active&&projectionRevision.get()==next.revision)view.placeMapLabels(next.atlas,selection)}
                    diagnostics=diagnostics.substringBefore("\nLabel placement:")+"\nLabel placement: ${selection.getInt(0)}/${next.atlas.labels.size} · ${(System.nanoTime()-start)/1_000_000} ms · background"
                }
            }finally{placementQueued.set(false);if(projection.get()!=null)schedulePlacement()}
        },wait,TimeUnit.MILLISECONDS)}.onFailure{placementQueued.set(false)}
    }
    fun snapshot()=diagnostics
    /** Screen boxes (left, top, right, bottom in view pixels) of the track
     * names last placed, for taps. */
    private class Placed(val box:FloatArray,val label:TopographyStyle.Label)
    @Volatile private var placedTracks=emptyList<Placed>()
    private fun trackRects(p:Projection,selection:ByteBuffer):List<Placed>{
        val out=ArrayList<Placed>();val b=selection.duplicate().order(ByteOrder.LITTLE_ENDIAN);val n=b.getInt(0)
        for(k in 0 until n){val e=NativeLabels.ENTRY;val i=b.getInt(4+k*e);val ox=b.getFloat(8+k*e);val oy=b.getFloat(12+k*e)
            val row=p.atlas.labels.getOrNull(i)?:continue
            if(!(row.label.key.startsWith(TopographyStyle.TRACK_LABELS+":")||row.label.key.startsWith(TopographyStyle.HUT_LABELS+":")||row.label.key.startsWith("te-araroa"))||i*3+1>=p.positions.size)continue
            val x=p.positions[i*3]+ox*p.scale;val y=p.positions[i*3+1]+oy*p.scale
            out.add(Placed(floatArrayOf(x,y,x+row.width*p.scale,y+row.height*p.scale),row.label))}
        return out
    }
    /** Huts on screen (dots and names), for taps that lock onto a hut. */
    private class PlacedHut(val x:Float,val y:Float,val box:FloatArray,val name:String,val point:VectorTile.Point)
    @Volatile private var placedHuts=emptyList<PlacedHut>()
    private fun hutRects(p:Projection,selection:ByteBuffer):List<PlacedHut>{
        val names=HashMap<Long,String>()
        fun at(q:VectorTile.Point)=(floor(q.x*TopographyStyle.LABEL_GRID).toLong() shl 24) xor floor(q.y*TopographyStyle.LABEL_GRID).toLong()
        for(row in p.atlas.labels)if(row.label.key.startsWith(TopographyStyle.HUT_LABELS+":"))names[at(row.label.point)]=row.label.text
        val out=ArrayList<PlacedHut>();val b=selection.duplicate().order(ByteOrder.LITTLE_ENDIAN);val n=b.getInt(0)
        for(k in 0 until n){val e=NativeLabels.ENTRY;val i=b.getInt(4+k*e);val ox=b.getFloat(8+k*e);val oy=b.getFloat(12+k*e)
            val row=p.atlas.labels.getOrNull(i)?:continue
            val dot=row.label.key.startsWith(TopographyStyle.HUT_DOTS+":")
            if(!(dot||row.label.key.startsWith(TopographyStyle.HUT_LABELS+":"))||i*3+1>=p.positions.size)continue
            val name=if(dot)names[at(row.label.point)]?:continue else row.label.text
            val px=p.positions[i*3];val py=p.positions[i*3+1];val x=px+ox*p.scale;val y=py+oy*p.scale
            out.add(PlacedHut(px,py,floatArrayOf(x,y,x+row.width*p.scale,y+row.height*p.scale),name,row.label.point))}
        return out
    }
    /** The huts of the tiles in view on NZ Topo, whose own map draws them. */
    @Volatile private var printedHuts=emptyList<PlacedHut>()
    private fun hutsPrinted(zoom:Double):List<PlacedHut> = tiles.values.flatMap{it.features}.filter{it.layer=="pois"&&(it.properties["building"]=="hut"||it.properties["amenity"]=="bivouac")}.mapNotNull{f->
        val name=(f.properties["name"] as? String)?.trim().orEmpty();val at=f.paths.firstOrNull()?.firstOrNull()
        if(at==null||name.isEmpty()&&zoom<13)null else PlacedHut(0f,0f,FloatArray(4),name.ifEmpty{if(f.properties["amenity"]=="bivouac")"Bivouac" else "Hut"},at)}
    /** The printed hut under a tap: the map lies flat, so the tap's place is its place on the ground. */
    private fun printedHutAt(x:Double,y:Double):Pair<String,Coordinate>?{
        val pose=view.cameraPose;val at=CameraMath.anchor(pose,view.width,view.height,view.pixelScale,x,y)?:return null
        val reach=PRINTED_HUT_TAP_DP/(512.0*2.0.pow(pose.zoom))
        val hit=printedHuts.minByOrNull{hypot(it.point.x-at.mx,it.point.y-at.my)}?.takeIf{hypot(it.point.x-at.mx,it.point.y-at.my)<=reach}?:return null
        return hit.name to Coordinate(hit.point.x*360-180,CameraMath.latitude(hit.point.y))
    }
    /** The names NZ Topo prints, once read (MainActivity reads them off the main thread). */
    @Volatile var printedNames:PrintedNames?=null
    /** The hut or track name of NZ Topo's picture under a tap, while its Topo50 is the map shown. */
    fun printedNameAt(x:Double,y:Double):PrintedNames.Name?{
        val state=loader.mapSettings.state;if(state.base!=MapSettings.Base.TOPO)return null
        val pose=view.cameraPose;val from=if(state.topoSwitch.isFinite())state.topoSwitch else TopoLayers.defaultSwitch(view.pixelScale)
        if(pose.zoom<maxOf(PrintedNames.MIN_ZOOM,from.toDouble()))return null
        val at=CameraMath.anchor(pose,view.width,view.height,view.pixelScale,x,y)?:return null
        return printedNames?.at(at.mx,at.my,pose.zoom,PrintedNames.TAP_DP)
    }
    /** The hut whose dot or name is under a tap (within a finger's [HUT_TAP_DP]),
     * nearest dot first: its name and exact place. */
    fun hutAt(x:Double,y:Double):Pair<String,Coordinate>?{
        if(loader.mapSettings.state.base==MapSettings.Base.TOPO)return printedHutAt(x,y)
        val margin=HUT_TAP_DP*view.pixelScale
        val hit=placedHuts.filter{val r=it.box;hypot(it.x-x,it.y-y)<=margin||x>=r[0]-margin/2&&x<=r[2]+margin/2&&y>=r[1]-margin/2&&y<=r[3]+margin/2}
            .minByOrNull{hypot(it.x-x,it.y-y)}?:return null
        return hit.name to Coordinate(hit.point.x*360-180,CameraMath.latitude(hit.point.y))
    }
    /** The track name under a tap (with a finger's margin), nearest first. */
    /** The track or hut name under a tap (with a finger's margin), nearest first. */
    fun labelAt(x:Double,y:Double):TopographyStyle.Label?{
        val margin=10*view.pixelScale
        return placedTracks.filter{val r=it.box;x>=r[0]-margin&&x<=r[2]+margin&&y>=r[1]-margin&&y<=r[3]+margin}
            .minByOrNull{val r=it.box;hypot((r[0]+r[2])/2-x,(r[1]+r[3])/2-y)}?.label
    }
    /** Zoom-14 map tiles visited from [start] (loaded tiles reused, others
     * fetched six at a time); [take] reads a tile and names more to visit.
     * [done] runs on the worker once nothing is left, or after 15 s. */
    private fun visitTiles(start:Collection<GpuUploadQueue.Id>,limit:Int,take:(GpuUploadQueue.Id,List<VectorTile.Feature>)->List<GpuUploadQueue.Id>,layers:Set<String> = setOf("streets"),done:()->Unit){
        val queued=LinkedHashSet(start.take(limit));val pending=ArrayDeque(queued)
        var inFlight=0;var finished=false
        fun finish(){if(!finished){finished=true;done()}}
        fun visit(){
            if(finished)return
            while(inFlight<6&&pending.isNotEmpty()){val id=pending.removeFirst()
                val cached=tiles[id]
                if(cached!=null&&cached.mask.containsAll(layers)){for(t in take(id,cached.features))if(queued.size<limit&&queued.add(t))pending.addLast(t);continue}
                val owned=loader.layerConsumer(1)
                val body=startLeased(owned){loader.layerBody(owned,loader.vectorUrl(id.z,id.x,id.y))}?:continue
                inFlight++
                body.whenComplete{r,e->runCatching{worker.execute{
                    owned.close();inFlight--
                    if(!finished&&e==null&&r!=null&&r.status in 200..299)runCatching{for(t in take(id,VectorTile.decode(r.bytes,id.z,id.x,id.y,layers)))if(queued.size<limit&&queued.add(t))pending.addLast(t)}
                    visit()
                }}.onFailure{owned.close()}}
            }
            if(inFlight==0&&pending.isEmpty())finish()
        }
        visit()
        // A request that never answers must not hold the summary back.
        worker.schedule({finish()},15,TimeUnit.SECONDS)
    }
    private fun lonLat(pieces:List<List<VectorTile.Point>>)=pieces.map{p->p.map{Coordinate(it.x*360-180,CameraMath.latitude(it.y))}}
    /** The map's own line for the track named [name] through [at]: the same
     * LINZ data (zoom 14, about 0.4 m precision) the map draws, followed from
     * the tapped tile into each neighbour the track leaves through (at most
     * [TRACK_TILES]). Pieces are clipped to their tiles, in longitude/latitude. */
    fun trackLine(name:String,at:Coordinate,callback:(List<List<Coordinate>>)->Unit){runCatching{worker.execute{
        val z=VECTOR_MAX_ZOOM;val n=1 shl z
        val start=GpuUploadQueue.Id(z,floor((at.longitude+180)/360*n).toInt().coerceIn(0,n-1),floor(CameraMath.mercatorY(at.latitude)*n).toInt().coerceIn(0,n-1))
        val pieces=ArrayList<List<VectorTile.Point>>()
        visitTiles(listOf(start),TRACK_TILES,{id,features->val (parts,next)=trackPieces(id,features,name);pieces.addAll(parts);next}){
            val out=lonLat(pieces);main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(emptyList())}}
    /** The map's own track pieces (with their names) along [corridor]: every
     * zoom-14 tile it crosses, each piece mostly within 40 m of it. */
    fun alongLine(corridor:List<List<Coordinate>>,callback:(List<Pair<String,List<Coordinate>>>)->Unit){runCatching{worker.execute{
        val line=DocWalks.lines(listOf(DocTracks.WalkLine("",0.0,corridor))).first()
        val z=VECTOR_MAX_ZOOM;val n=(1 shl z).toDouble();val ids=LinkedHashSet<GpuUploadQueue.Id>()
        for(p in line.paths)for(i in 1 until p.size){val a=p[i-1];val b=p[i];val steps=max(1,ceil(hypot(b.x-a.x,b.y-a.y)*n*4).toInt())
            for(k in 0..steps){val t=k.toDouble()/steps;ids.add(GpuUploadQueue.Id(z,floor((a.x+(b.x-a.x)*t)*n).toInt(),floor((a.y+(b.y-a.y)*t)*n).toInt()))}}
        val index=DocWalks.Index(listOf(line));val pieces=ArrayList<Pair<String,List<VectorTile.Point>>>()
        visitTiles(ids,WALK_TILES,{id,features->
            for(f in features)if(f.layer=="streets"&&f.properties["kind"]=="track")for(path in f.paths)for(part in clip(path,id.bounds))if(part.size>=2){
                val r=DocWalks.worldMeters(40.0,part[0].y);val hit=HashSet<Int>()
                val near=part.count{p->hit.clear();index.near(p.x,p.y,r,hit);hit.isNotEmpty()}
                if(near>=part.size*.6)pieces.add((f.properties["name"] as? String).orEmpty() to part)}
            emptyList()
        }){val out=pieces.map{(name,p)->name to lonLat(listOf(p)).first()};main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(emptyList())}}

    /** A walk's start and end options (WalkOptions) over the map's tracks
     * within [AREA_METERS] of DOC's line [doc]: null when DOC's legs give none
     * or the area is too large. Main thread callback. */
    fun walkOptions(guid:String,legs:List<DocPages.Leg>,starts:List<DocPages.Start>,walk:String,time:String,doc:List<List<Coordinate>>,callback:(WalkOptions.Choice?)->Unit){runCatching{worker.execute{
        options[guid]?.let{c->main.post{if(!closed)callback(c)};return@execute}
        // Not kept when none were found: the map may not have loaded in time.
        fun finish(c:WalkOptions.Choice?){if(c!=null)options[guid]=c;main.post{if(!closed)callback(c)}}
        area(doc.flatten(),AREA_METERS){area->
            if(area==null){finish(null);return@area}
            val places=PlaceSearch.get(view.context.assets)
            val locate:(String,Coordinate)->Coordinate?={name,near->places?.locate(name,near,15.0)?.let{Coordinate(it.longitude,it.latitude)}}
            // DOC's legs; else the starts DOC's description gives.
            finish(runCatching{WalkOptions.choose(legs,doc,area,locate)?:WalkOptions.fromStarts(starts,walk,time,doc,area,locate)}.getOrNull())
        }
    }}.onFailure{callback(null)}}
    private val options=java.util.concurrent.ConcurrentHashMap<String,WalkOptions.Choice>()
    /** [line] (a walk's, shorter than DOC states) continued to the natural ends
     * of the map's tracks (WalkOptions.extend), or null. Main thread callback. */
    fun extendWalk(line:List<Coordinate>,target:Double,callback:(List<Coordinate>?)->Unit){runCatching{worker.execute{
        area(line,(target-DocTracks.length(line)).coerceIn(500.0,3000.0)){area->
            val out=area?.let{runCatching{WalkOptions.extend(line,it,target)}.getOrNull()}
            main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(null)}}
    /** DOC's walk followed the way its description tells it (WalkDirections),
     * or null. [doc]: DOC's line. Main thread callback. */
    fun followWalk(sections:List<DocPages.Section>,walk:String,distance:String,time:String,doc:List<List<Coordinate>>,current:List<Coordinate>,callback:(WalkDirections.Result?)->Unit){runCatching{worker.execute{
        area(doc.flatten(),AREA_METERS){area->
            val out=area?.let{a->runCatching{
                val box=a.box?:return@runCatching null
                val places=PlaceSearch.get(view.context.assets)?.within(box).orEmpty().map{Triple(it.kind,it.name,Coordinate(it.longitude,it.latitude))}
                WalkDirections.route(sections,walk,distance,time,doc,a,places,current)}.getOrNull()}
            main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(null)}}
    /** A drawn route's next piece from [from] along the map's tracks to the
     * track beside [to] (TrackFollow), or null when [to] is not within [reach]
     * metres of a track or no track joins them. Main thread callback. */
    fun followTracks(from:Coordinate,to:Coordinate,reach:Double,callback:(List<Coordinate>?)->Unit){runCatching{worker.execute{
        val margin=(NativeGeo.distance(from,to)*.35).coerceIn(400.0,3000.0)
        // Long legs read coarser tiles (zoom 13, then 12) rather than giving up.
        area(listOf(from,to),margin,FOLLOW_ZOOMS,follow=true){area->
            val out=area?.let{runCatching{TrackFollow.route(from,to,it.tracks,reach,it.ways,it.water)}.getOrNull()}
            main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(null)}}
    /** The tracks, walkable roads and rivers around [points] as one network
     * (TrackFollow.Graph), for dragging a route point along them: split finely
     * within [DRAG_SPLIT_METERS] of [around]. Null when not to hand. Main thread callback. */
    fun trackGraph(points:List<Coordinate>,around:Coordinate,callback:(TrackFollow.Graph?)->Unit){runCatching{worker.execute{
        val span=points.maxOf{a->points.maxOf{b->NativeGeo.distance(a,b)}}
        area(points,(span*.35).coerceIn(500.0,3000.0),FOLLOW_ZOOMS,follow=true){area->
            val graph=area?.let{a->runCatching{TrackFollow.Graph(a.tracks,a.ways,a.water){c->DocTracks.meters(c,around)<=DRAG_SPLIT_METERS}}.getOrNull()}
            main.post{if(!closed)callback(graph)}}
    }}.onFailure{callback(null)}}
    /** A loop walk's [line] closed over the map's tracks (WalkOptions.closeLoop), or null. Main thread callback. */
    fun closeWalk(line:List<Coordinate>,target:Double,clockwise:Boolean?,callback:(List<Coordinate>?)->Unit){runCatching{worker.execute{
        area(line,(target-DocTracks.length(line)).coerceIn(500.0,3000.0)){area->
            val out=area?.let{runCatching{WalkOptions.closeLoop(line,it,target,clockwise)}.getOrNull()}
            main.post{if(!closed)callback(out)}}
    }}.onFailure{callback(null)}}
    /** The map's tracks, aerial lifts and named peaks within [margin] metres
     * of [points] (at most [AREA_TILES] zoom-14 tiles, else null), read on
     * the walk-route thread: [done] runs there. */
    /** [zooms]: tile zooms to read, finest first: the first whose tiles over the
     * area number at most [AREA_TILES] (the map's tracks are in its tiles from
     * zoom 12, to a metre or two). */
    /** [follow]: also the walkable roads and rivers (TrackFollow), not lifts or peaks. */
    private fun area(points:List<Coordinate>,margin:Double,zooms:List<Int> = listOf(VECTOR_MAX_ZOOM),follow:Boolean=false,done:(WalkOptions.Area?)->Unit){
        if(points.isEmpty()){runCatching{routeJobs.execute{done(null)}};return}
        val z=areaZoom(points,margin,zooms)?:run{runCatching{routeJobs.execute{done(null)}};return}
        val lat=points.sumOf{it.latitude}/points.size;val dy=margin/111_320.0;val dx=dy/cos(Math.toRadians(lat))
        val n=(1 shl z).toDouble()
        val x0=floor((points.minOf{it.longitude}-dx+180)/360*n).toInt();val x1=floor((points.maxOf{it.longitude}+dx+180)/360*n).toInt()
        val y0=floor(CameraMath.mercatorY(points.maxOf{it.latitude}+dy)*n).toInt();val y1=floor(CameraMath.mercatorY(points.minOf{it.latitude}-dy)*n).toInt()
        val ids=ArrayList<GpuUploadQueue.Id>();for(x in x0..x1)for(y in y0..y1)ids.add(GpuUploadQueue.Id(z,x,y))
        val box=doubleArrayOf(x0/n*360-180,CameraMath.latitude((y1+1)/n),(x1+1)/n*360-180,CameraMath.latitude(y0/n))
        val tracks=ArrayList<Pair<String,List<Coordinate>>>();val lifts=ArrayList<List<Coordinate>>();val peaks=ArrayList<Pair<String,Coordinate>>();val roads=ArrayList<Pair<String,List<Coordinate>>>()
        val ways=ArrayList<Pair<String,List<Coordinate>>>();val water=ArrayList<List<Coordinate>>()
        visitTiles(ids,AREA_TILES,{id,features->if(follow)WalkOptions.read(id,features,tracks,lifts,peaks,null,ways,water)else WalkOptions.read(id,features,tracks,lifts,peaks,roads);emptyList()},if(follow)WalkOptions.FOLLOW_LAYERS else WalkOptions.LAYERS){
            runCatching{routeJobs.execute{done(WalkOptions.Area(tracks,lifts,peaks,box,roads,ways,water))}}
        }
    }

    // Walk routes: each large DOC walk followed leg by leg over its DOC line
    // (WalkRoutes), for track names (only the walk itself, not side trips or
    // extensions on DOC's line, carries the walk's name) and for summaries.
    private class RouteState{var done=false;var route:WalkRoutes.Route?=null;var sections:List<DocPages.Section> = emptyList();var paths:List<List<Coordinate>> = emptyList();var overview:DocPages.Overview?=null;val waiting=ArrayList<(WalkRoutes.Route?,List<DocPages.Section>,List<List<Coordinate>>,DocPages.Overview?)->Unit>()}
    private val routes=HashMap<String,RouteState>()
    private var routeRevision=0L
    private val routeJobs=Executors.newSingleThreadExecutor{Thread(it,"RidgelineWalkRoutes").apply{isDaemon=true;priority=Thread.MIN_PRIORITY}}
    private fun docLine(guid:String)=docTiles.values.asSequence().flatMap{it.lines.asSequence()}.firstOrNull{it.guid==guid}?.let{lonLat(it.paths)}
    /** DOC's walk [guid] as DOC describes it: its route (null when DOC's page
     * has no legs to follow) and its page sections. [page]: DOC's page link;
     * [doc]: DOC's line when the map has not loaded it. Main thread callback. */
    /** [background]: for map names only (not a summary someone opened): fetched
     * behind every map tile. */
    fun walkRoute(guid:String,page:String,doc:List<List<Coordinate>>?=null,background:Boolean=false,callback:(WalkRoutes.Route?,List<DocPages.Section>,List<List<Coordinate>>,DocPages.Overview?)->Unit={_,_,_,_->}){runCatching{worker.execute{
        val state=routes.getOrPut(guid){RouteState()}
        if(state.done){val r=state.route;val sec=state.sections;val ps=state.paths;val o=state.overview;main.post{if(!closed)callback(r,sec,ps,o)};return@execute}
        val first=state.waiting.isEmpty();state.waiting.add(callback)
        if(!first)return@execute
        var lineUsed=emptyList<List<Coordinate>>()
        fun finish(route:WalkRoutes.Route?,sections:List<DocPages.Section>){
            state.paths=lineUsed
            state.route=route;state.sections=sections;state.done=true;routeRevision++;docRevision++;lastKey=null;schedulePublication()
            val waiting=state.waiting.toList();state.waiting.clear();val ps=lineUsed;val o=state.overview;main.post{if(!closed)for(w in waiting)w(route,sections,ps,o)}
        }
        fun get(url:String,done:(ByteArray?)->Unit){
            val owned=loader.layerConsumer(if(background)BACKGROUND_RANK else 9)
            val body=startLeased(owned){loader.layerBody(owned,url)}
            if(body==null){done(null);return}
            body.whenComplete{r,e->runCatching{worker.execute{owned.close();done(if(e==null&&r!=null&&r.status in 200..299)r.bytes else null)}}.onFailure{owned.close()}}
        }
        fun withLine(paths:List<List<Coordinate>>){
            lineUsed=paths
            if(!page.startsWith("https://")){finish(null,emptyList());return}
            get(page){bytes->
                val html=bytes?.let{String(it,Charsets.UTF_8)}
                state.overview=html?.let{runCatching{DocPages.overview(it)}.getOrNull()}
                val sections=html?.let{runCatching{DocPages.parse(it)}.getOrNull()}.orEmpty()
                val legs=DocPages.legs(sections)
                if(legs.isEmpty()||paths.isEmpty()){finish(null,sections);return@get}
                runCatching{routeJobs.execute{
                    val places=PlaceSearch.get(view.context.assets)
                    val route=runCatching{WalkRoutes.route(paths,legs){name,near->places?.locate(name,near,40.0)?.let{Coordinate(it.longitude,it.latitude)}}}.getOrNull()
                    runCatching{worker.execute{finish(route,sections)}}
                }}.onFailure{finish(null,sections)}
            }
        }
        val known=docLine(guid)?:doc?.takeIf{it.isNotEmpty()}
        if(known!=null)withLine(known)
        // DOC's line, live; where DOC's service no longer has it (or cannot be reached),
        // the copy bundled with the app (WalkLines).
        else get(DocTracks.lineUrl(guid)){bytes->withLine(bytes?.let{runCatching{DocTracks.parseLines(String(it,Charsets.UTF_8))}.getOrNull()}.orEmpty().ifEmpty{runCatching{WalkLines.get(view.context.assets,guid)}.getOrDefault(emptyList())})}
    }}}
    /** Walks on DOC's lines but not in DOC's walk list (the Milford Track):
     * their name, difficulty and time from their DOC page. */
    private val pageInfos=HashMap<String,DocWalks.Info>();private val pageInfoLoading=HashSet<String>();private val pageInfoFailed=HashSet<String>()
    private var infosAll:Map<String,DocWalks.Info> = emptyMap();private var infosKey=-1L
    private fun infos():Map<String,DocWalks.Info>{val key=docInfos.size*100_003L+pageInfos.size;if(key!=infosKey){infosAll=docInfos+pageInfos;infosKey=key};return infosAll}
    private fun pageOf(guid:String)="https://www.doc.govt.nz/link/${guid.replace("-","")}.aspx"
    private fun loadPageInfos(index:DocWalks.Index){
        if(docInfos.isEmpty())return
        for(l in index.lines){
            if(pageInfoLoading.size>=3)return
            if(l.guid in docInfos||l.guid in pageInfos||l.guid in pageInfoLoading||l.guid in pageInfoFailed)continue
            val owned=loader.layerConsumer(BACKGROUND_RANK);val guid=l.guid
            val body=startLeased(owned){loader.layerBody(owned,pageOf(guid))}?:return
            pageInfoLoading.add(guid)
            body.whenComplete{r,e->runCatching{worker.execute{
                owned.close();pageInfoLoading.remove(guid)
                val o=if(e==null&&r!=null&&r.status in 200..299)runCatching{DocPages.overview(String(r.bytes,Charsets.UTF_8))}.getOrNull()else null
                if(o==null||o.title.isBlank())pageInfoFailed.add(guid)
                else{pageInfos[guid]=DocWalks.Info(guid,o.title,o.difficulty,o.time,pageOf(guid));docRevision++;lastKey=null;schedulePublication()}
                loadPageInfos(index)
            }}.onFailure{owned.close()}}
        }
    }
    fun walkInfo(guid:String):DocWalks.Info?=docInfos[guid]?:pageInfos[guid]
    /** The walk-line index used to name tracks: large walks by the walk itself
     * (WalkRoutes.extent: DOC's legs, the line's longest end-to-end path or
     * the whole line, whichever DOC's stated length fits), so side trips and extensions on DOC's line keep their own names;
     * a large walk is left out until that is known. Others as DOC drew them. */
    private val markIndexes=HashMap<GpuUploadQueue.Id,Triple<Long,DocWalks.Index,DocWalks.Index>>()
    /** Walks whose pages are being read for map names (at most [NAMING_ROUTES]). */
    private val namingRoutes=java.util.Collections.synchronizedSet(HashSet<String>())
    private fun markIndex(id:GpuUploadQueue.Id):DocWalks.Index?{
        val base=docTiles[id]?:return null
        val all=infos()
        markIndexes[id]?.let{if(it.first==routeRevision*1_000_003L+all.size&&it.second===base)return it.third}
        val lines=base.lines.flatMap{l->
            val info=all[l.guid]
            if(info==null||!info.large)return@flatMap listOf(l)
            val state=routes[l.guid]
            // Two walks' pages at a time for names; the rest when those are in.
            if(state==null){if(namingRoutes.size<NAMING_ROUTES&&namingRoutes.add(l.guid))walkRoute(l.guid,info.page.ifBlank{pageOf(l.guid)},background=true){_,_,_,_->namingRoutes.remove(l.guid)};return@flatMap emptyList()}
            if(!state.done)return@flatMap emptyList()
            val (walk,_)=WalkRoutes.extent(state.route,state.paths.ifEmpty{lonLat(l.paths)},state.overview?.distance.orEmpty())
            // The walk itself names tracks; DOC's whole line matches its own-named tracks.
            listOf(DocWalks.Line(l.guid,l.meters,l.paths,true))+(if(walk.isEmpty())emptyList()else DocWalks.lines(listOf(DocTracks.WalkLine(l.guid,l.meters,walk))))
        }
        val index=DocWalks.Index(lines);markIndexes[id]=Triple(routeRevision*1_000_003L+all.size,base,index);return index
    }

    // DOC walks for track names (see DocWalks): the walk list once, then walk
    // lines per zoom-10 data tile in view.
    @Volatile private var docInfos:Map<String,DocWalks.Info> = emptyMap()
    private var docListLoading=false;private var docListRetry=0L
    private val docTiles=object:LinkedHashMap<GpuUploadQueue.Id,DocWalks.Index>(16,.75f,true){override fun removeEldestEntry(e:MutableMap.MutableEntry<GpuUploadQueue.Id,DocWalks.Index>)=size>40}
    private val docLeases=HashMap<GpuUploadQueue.Id,TileTransport.Consumer>()
    private val docRetry=HashMap<GpuUploadQueue.Id,Long>()
    private var docWanted=emptyList<GpuUploadQueue.Id>()
    private var docRevision=0L
    private fun releaseDoc(){for((_,owned)in docLeases)owned.release(true);docLeases.clear()}
    /** Whether tracks can be tapped: those drawn, or those printed on NZ Topo (whatever is ticked). */
    private fun tapTracks(state:MapSettings.State)=state.base==MapSettings.Base.TOPO||state.tracks&&state.overlays()
    /** DOC's walks drawn as lines where the map's tracks are not yet (zoom 9 to 12). */
    private fun farTracks(state:MapSettings.State,zoom:Double)=tapTracks(state)&&zoom>=FAR_TRACKS_ZOOM&&zoom<NEAR_TRACKS_ZOOM
    private fun updateDocWalks(on:Boolean,view:List<GpuUploadQueue.Id>){
        val z=DocWalks.DATA_ZOOM
        // Coarser view tiles (zoomed out past zoom 10): their zoom-10 data tiles.
        val wanted=if(!on)emptyList()else view.flatMap{id->
            if(id.z>=z)listOf(GpuUploadQueue.Id(z,id.x shr(id.z-z),id.y shr(id.z-z)))
            else{val f=1 shl(z-id.z);buildList{for(dy in 0 until f)for(dx in 0 until f)add(GpuUploadQueue.Id(z,id.x*f+dx,id.y*f+dy))}}
        }.distinct().take(24)
        if(wanted!=docWanted){docWanted=wanted
            for((id,owned)in docLeases.entries.toList())if(id !in wanted){docLeases.remove(id);owned.release(true)}}
        pumpDocWalks()
    }
    private var docWarmAt=0L
    private fun pumpDocWalks(){
        if(closed||!active||docWanted.isEmpty())return
        val now=System.currentTimeMillis()
        // Track and hut names are on screen: keep DOC's connections open (they
        // idle out after 5 minutes) so a tap's page request skips the handshake.
        if(now-docWarmAt>WARM_MILLIS){docWarmAt=now;loader.warm(listOf(DocPages.SITE,DocTracks.ORG))}
        if(docInfos.isEmpty()&&!docListLoading&&docListRetry<=now){
            val owned=loader.layerConsumer(9)
            val body=startLeased(owned){loader.layerBody(owned,DocWalks.listUrl())}
            if(body==null)docListRetry=now+REFUSED_RETRY_MILLIS
            else{docListLoading=true;body.whenComplete{r,e->runCatching{worker.execute{
                owned.close();docListLoading=false
                val list=if(e==null&&r!=null&&r.status in 200..299)runCatching{DocWalks.parseList(String(r.bytes,Charsets.UTF_8))}.getOrNull()else null
                if(list.isNullOrEmpty())docListRetry=System.currentTimeMillis()+30_000 else{docInfos=list;docRevision++;lastKey=null;schedulePublication()}
                pumpDocWalks()
            }}.onFailure{owned.close()}}}
        }
        for(id in docWanted){
            if(docLeases.size>=3)break
            if(id in docTiles||id in docLeases||(docRetry[id]?:0)>now)continue
            val owned=loader.layerConsumer(10)
            val body=startLeased(owned){loader.layerBody(owned,DocWalks.linesUrl(id.z,id.x,id.y))}?:run{docRetry[id]=now+REFUSED_RETRY_MILLIS;null}?:continue
            docLeases[id]=owned
            body.whenComplete{r,e->runCatching{worker.execute{
                if(docLeases[id]!==owned){owned.close();return@execute};docLeases.remove(id);owned.close()
                val index=if(e==null&&r!=null&&r.status in 200..299)runCatching{
                    val live=DocTracks.parseWalkLines(String(r.bytes,Charsets.UTF_8))
                    // Walks DOC's service has dropped (the Kepler and Routeburn tracks): the
                    // lines bundled with the app, so a tap on one opens it, not a section of it.
                    val kept=runCatching{WalkLines.crossing(view.context.assets,DocWalks.tileBox(id.z,id.x,id.y),live.map{it.guid}.toSet())}.getOrDefault(emptyList())
                    DocWalks.Index(DocWalks.lines(live+kept))}.getOrNull()else null
                if(index==null)docRetry[id]=System.currentTimeMillis()+30_000 else{docTiles[id]=index;docRevision++;lastKey=null;schedulePublication()}
                pumpDocWalks()
            }}.onFailure{owned.close()}}
        }
    }
    /** A tile's features with tracks marked by their large DOC walk. */
    private fun marked(id:GpuUploadQueue.Id,tile:Tile):List<VectorTile.Feature>{
        if(tile.markedRevision==docRevision)tile.marked?.let{return it}
        val z=DocWalks.DATA_ZOOM
        val data=if(id.z>=z)GpuUploadQueue.Id(z,id.x shr(id.z-z),id.y shr(id.z-z))else null
        data?.let{docTiles[it]}?.let(::loadPageInfos)
        val index=data?.let(::markIndex)
        val out=DocWalks.mark(tile.features,index,infos())
        tile.marked=out;tile.markedRevision=docRevision;return out
    }
    fun refresh(){if(closed)return;runCatching{worker.execute{
        if(closed)return@execute
        val state=loader.mapSettings.state
        if(state!=displayState){displayState=state;lastKey=null;schedulePublication()}
        // Overlays off and already cleared: no selection, fetching or publishing.
        if(current.isEmpty()&&tiles.isEmpty()&&leases.isEmpty()&&mask(state).isEmpty()&&!(state.borders&&state.base==MapSettings.Base.LINZ)&&!state.hunting&&huntingTiles.isEmpty()&&!farTracks(state,view.planningPose.zoom)&&!(state.teAraroa&&teAraroa!=null)&&taWanted.isEmpty())return@execute
        // Leading-edge throttle (was a 180 ms debounce that every camera frame
        // restarted, so tiles for new ground were not even selected until the
        // finger paused). A pending selection already reads the latest camera.
        if(timer?.isDone==false)return@execute
        val every=if(view.powerSaving)POWER_SELECTION_MILLIS else SELECTION_MILLIS
        val wait=(every-(android.os.SystemClock.uptimeMillis()-lastSelectionAt)).coerceIn(0,every)
        timer=worker.schedule({lastSelectionAt=android.os.SystemClock.uptimeMillis();try{update()}catch(_:Exception){diagnostics="Topographic view selection failed; imagery and routes remain available."}},wait,TimeUnit.MILLISECONDS)
    }}}
    private fun mask(state:MapSettings.State)=if(state.base!=MapSettings.Base.TOPO)style.sourceLayers(state,view.planningPose.zoom)else if(view.planningPose.zoom>=NEAR_TRACKS_ZOOM)PRINTED_LAYERS else emptySet()
    fun setActive(value:Boolean){active=value;if(value)refresh()else{releaseAll();timer?.cancel(false);publication?.cancel(false);retryWake?.cancel(false)}}
    private fun update(){
        if(closed||!active||view.width==0||view.height==0)return
        val state=loader.mapSettings.state;val pose=view.planningPose
        val hunting=state.hunting&&pose.zoom>=HuntingAreas.MIN_ZOOM
        val farTracks=farTracks(state,pose.zoom)
        val trail=state.teAraroa&&teAraroa!=null
        if(mask(state).isEmpty()&&!(state.borders&&state.base==MapSettings.Base.LINZ&&pose.zoom>=8)&&!hunting&&!farTracks&&!trail){releaseAll();current=emptyList();tiles.clear();huntingWanted=emptyList();taWanted=emptyList();lastKey=null;schedulePublication();return}
        val flat=if(!state.threeD)FlatSelection.plan((view.width/view.pixelScale).roundToInt(),(view.height/view.pixelScale).roundToInt(),pose,512.0,24,VECTOR_MAX_ZOOM)else null
        val wanted=if(flat!=null)flat.map{GpuUploadQueue.Id(it.z,it.x,it.y)}else{
            plan.rewind();val focus=view.surfaceFocusFor(pose)
            val n=NativeBridge.planFocused((view.width/view.pixelScale).roundToInt().coerceAtLeast(1),(view.height/view.pixelScale).roundToInt().coerceAtLeast(1),pose.longitude,pose.latitude,pose.zoom,pose.bearing,pose.pitch,pose.elevation,24,512.0,VECTOR_MAX_ZOOM,1.0,focus?.longitude?:Double.NaN,focus?.latitude?:Double.NaN,focus?.range?:Double.NaN,plan)
            plan.rewind();List(n){GpuUploadQueue.Id(plan.int,plan.int,plan.int)}
        }
        if(current.toSet()!=wanted.toSet()){current=wanted;trimTiles(wanted.toSet()+LayerCover.display(wanted,tiles.keys).map{it.source});retry.keys.retainAll(wanted.toSet());for((id,owned)in leases.entries.toList())if(id !in wanted&&leases.remove(id,owned))owned.release(true);lastKey=null}
        current=wanted
        if(mask(state).isEmpty()){for((id,owned)in leases.entries.toList())if(leases.remove(id,owned))owned.release(true);leaseStarted.clear();tiles.clear()}
        updateHunting(if(hunting)HuntingAreas.dataZoom(pose.zoom)else -1,wanted)
        val trailWanted=if(trail){val z=taZoom(pose.zoom);wanted.map{id->if(id.z>=z)GpuUploadQueue.Id(z,id.x shr(id.z-z),id.y shr(id.z-z))else id}.distinct().take(96)}else emptyList()
        if(trailWanted!=taWanted){taWanted=trailWanted;lastKey=null}
        updateDocWalks(tapTracks(state)&&pose.zoom>=DocWalks.MIN_ZOOM||farTracks,wanted)
        schedulePublication();pump()
    }
    // ---- DOC hunting permit areas: served live by DOC (HuntingAreas), one
    // query per data tile, cached by the map transport like other tiles. ----
    private val huntingTiles=object:LinkedHashMap<GpuUploadQueue.Id,List<HuntingAreas.Area>>(16,.75f,true){override fun removeEldestEntry(e:MutableMap.MutableEntry<GpuUploadQueue.Id,List<HuntingAreas.Area>>)=size>128}
    private val huntingLeases=HashMap<GpuUploadQueue.Id,TileTransport.Consumer>()
    private val huntingRetry=HashMap<GpuUploadQueue.Id,Long>()
    private var huntingWanted=emptyList<GpuUploadQueue.Id>()
    private val huntingGroups=HashMap<GpuUploadQueue.Id,LineGroup>()
    private val farGroups=HashMap<GpuUploadQueue.Id,LineGroup>()
    /** DOC's lines of a data tile with shared paths once (SharedLines), worked out on a thread
     * of its own: on this one, the roads and names of new ground waited behind it. */
    private val farDrawn=object:LinkedHashMap<GpuUploadQueue.Id,Pair<DocWalks.Index,List<List<VectorTile.Point>>>>(16,.75f,true){override fun removeEldestEntry(e:MutableMap.MutableEntry<GpuUploadQueue.Id,Pair<DocWalks.Index,List<List<VectorTile.Point>>>>)=size>40}
    private val farJobs=HashMap<GpuUploadQueue.Id,DocWalks.Index>()
    private val farWorker=Executors.newSingleThreadExecutor{Thread(it,"RidgelineFarTracks").apply{isDaemon=true;priority=Thread.MIN_PRIORITY+1}}
    /** Those of [id], or null while they are being worked out (they are published when done). */
    private fun farLines(id:GpuUploadQueue.Id,index:DocWalks.Index):List<List<VectorTile.Point>>?{
        farDrawn[id]?.let{if(it.first===index)return it.second}
        if(farJobs[id]===index)return null
        farJobs[id]=index;val b=id.bounds
        runCatching{farWorker.execute{
            val parts=runCatching{SharedLines.drawnOnce(index.lines){clip(it,b)}}.getOrElse{index.lines.flatMap{l->l.paths.flatMap{p->clip(p,b)}}}
            runCatching{worker.execute{if(farJobs[id]===index){farJobs.remove(id);farDrawn[id]=index to parts;lastKey=null;schedulePublication()}}}
        }}.onFailure{farJobs.remove(id)}
        return null
    }
    private var huntingRevision=0L;private var huntingFailures=0L
    private fun releaseHunting(){for((_,owned)in huntingLeases)owned.release(true);huntingLeases.clear()}
    /** The data tiles covering the visible [view] tiles: a finer view tile's parent at
     * [dataZoom], a coarser one itself (a distant part of a tilted view). View tiles do
     * not overlap, so neither do these; none is dropped (expanding each distant tile
     * into dataZoom tiles made 64 of them, cut at 32: distant areas never loaded). */
    private fun updateHunting(dataZoom:Int,view:List<GpuUploadQueue.Id>){
        val wanted=if(dataZoom<0)emptyList() else view.map{id->
            if(id.z>=dataZoom)GpuUploadQueue.Id(dataZoom,id.x shr(id.z-dataZoom),id.y shr(id.z-dataZoom)) else id
        }.distinct().take(96)
        if(wanted!=huntingWanted){huntingWanted=wanted;lastKey=null
            for((id,owned)in huntingLeases.entries.toList())if(id !in wanted){huntingLeases.remove(id);owned.release(true)}}
        pumpHunting()
    }
    private fun pumpHunting(){
        if(closed||!active)return
        val now=System.currentTimeMillis()
        for((rank,id)in huntingWanted.withIndex()){
            if(huntingLeases.size>=3)break
            if(id in huntingTiles||id in huntingLeases||(huntingRetry[id]?:0)>now)continue
            val owned=loader.layerConsumer(8+rank)
            val body=startLeased(owned){loader.layerBody(owned,HuntingAreas.url(id.z,id.x,id.y))}?:run{huntingRetry[id]=now+REFUSED_RETRY_MILLIS;null}?:continue
            huntingLeases[id]=owned
            body.whenComplete{result,error->runCatching{worker.execute{
                if(huntingLeases[id]!==owned){owned.close();return@execute};huntingLeases.remove(id);owned.close()
                if(error==null&&result!=null&&result.status in 200..299){
                    try{huntingTiles[id]=HuntingAreas.decode(result.bytes);huntingRevision++;lastKey=null;schedulePublication()}
                    catch(_:Exception){huntingFailures++;huntingRetry[id]=System.currentTimeMillis()+60_000}
                }else{huntingFailures++;huntingRetry[id]=System.currentTimeMillis()+30_000}
                pumpHunting()
            }}}
        }
    }
    /** Areas containing a place (from the tiles loaded), for the tap details. */
    /** A drawn track line under a tap: the walk to open ([walk]: [ref] is its DOC
     * id) or the track by its map name (a [section] of walk [ref] when marked). */
    class TrackHit(val name:String,val ref:String,val walk:Boolean,val section:Boolean)
    /** The track line nearest a tap at [longitude], [latitude] (within a finger's
     * [TAP_DP] at camera [zoom]), opened as its name would be: the map's own
     * tracks from zoom 12, otherwise DOC's walk lines (as drawn from zoom 9). */
    fun trackAt(longitude:Double,latitude:Double,zoom:Double,callback:(TrackHit?)->Unit){runCatching{worker.execute{
        val state=loader.mapSettings.state
        var found:TrackHit?=null
        if(tapTracks(state)&&zoom>=FAR_TRACKS_ZOOM){
            val x=(longitude+180)/360;val y=CameraMath.mercatorY(latitude)
            val reach=TAP_DP/(512.0*2.0.pow(zoom))
            if(zoom>=NEAR_TRACKS_ZOOM){
                var best=reach;var hit:VectorTile.Feature?=null
                for((id,tile) in tiles){val b=id.bounds
                    if(x<b[0]-reach||x>b[2]+reach||y<b[1]-reach||y>b[3]+reach)continue
                    for(f in marked(id,tile))if(f.layer=="streets"&&footTrack(f.properties))for(path in f.paths){val d=TrackHits.distance(path,x,y);if(d<best){best=d;hit=f}}
                }
                hit?.let{f->
                    val own=(f.properties["name"] as? String)?.trim().orEmpty()
                    val walk=f.properties[DocWalks.WALK] as? String;val ref=(f.properties[DocWalks.WALK_ID] as? String).orEmpty()
                    found=when{
                        walk!=null&&ref.isNotEmpty()&&(zoom<DocWalks.CHILD_NAMES||own==walk||own.isEmpty())->TrackHit(walk,ref,true,false)
                        own.isNotEmpty()->TrackHit(own,ref,false,walk!=null&&ref.isNotEmpty())
                        else->null
                    }
                }
            }
            if(found==null){
                val all=infos();var best=reach;var guid:String?=null
                for(index in docTiles.values)for(line in index.lines){if(all[line.guid]?.name.isNullOrBlank())continue
                    for(path in line.paths){val d=TrackHits.distance(path,x,y);if(d<best){best=d;guid=line.guid}}}
                guid?.let{g->found=TrackHit(all[g]!!.name,g,true,false)}
            }
        }
        val result=found
        main.post{if(!closed)callback(result)}
    }}.onFailure{callback(null)}}
    /** Foot tracks as the style draws them (nz-tracks): not vehicle tracks or roads. */
    private fun footTrack(p:Map<String,Any?>)=p["kind"]=="track"&&(p["track_use"]=="foot"||p["subclass"]=="foot_closed"||p["subclass"]=="foot_route_closed")
    // ---- Te Araroa (bundled; see TeAraroa) ----
    /** The trail, once loaded (MainActivity reads it off the main thread). */
    @Volatile var teAraroa:TeAraroa?=null
        set(v){field=v;runCatching{worker.execute{taCache.clear();taGroups.clear();taRevision++;lastKey=null;refresh()}}}
    private var taWanted=emptyList<GpuUploadQueue.Id>();private var taRevision=0L
    // ---- Pictures fixed to the map (MapSprite), by owner: drawn with the names ----
    private val spriteSets=java.util.concurrent.ConcurrentHashMap<String,List<MapSprite>>()
    @Volatile private var spriteRevision=0L
    /** Replaces [owner]'s pictures on the map (empty: removes them). */
    fun sprites(owner:String,list:List<MapSprite>){
        if(list.isEmpty()&&spriteSets[owner]==null)return
        if(list.isEmpty())spriteSets.remove(owner)else spriteSets[owner]=list
        spriteRevision++
        // Straight to the renderer with the names already chosen, on a thread of its own: not
        // behind tile downloads, decoding and the full rebuild on the cartography thread.
        if(spritesPending.compareAndSet(false,true))runCatching{spriteWorker.execute{spritesPending.set(false);runCatching{publishSprites()}}}
    }
    private val spriteWorker=Executors.newSingleThreadScheduledExecutor{Thread(it,"RidgelineMapPictures").apply{isDaemon=true}}
    private val spritesPending=java.util.concurrent.atomic.AtomicBoolean(false)
    /** The names of the last full publication (before the pictures), and its line groups. */
    @Volatile private var baseLabels=emptyList<TopographyStyle.Label>()
    /** Guards the atlas (both publications build it). */
    private val labelLock=Any()
    /** The ring round the hut whose page is open (null: none). */
    fun hutRing(at:Coordinate?)=sprites(HUT_RING,listOfNotNull(at?.let{MapSprite(it,HutIcons.ring)}))
    /** [names] with the pictures: the ring on the hut as drawn, whose name moves clear of it. */
    private fun withPictures(names:List<TopographyStyle.Label>,pose:CameraPose):List<TopographyStyle.Label>{
        fun world(p:Coordinate)=VectorTile.Point((p.longitude+180)/360,CameraMath.mercatorY(p.latitude))
        val ring=spriteSets[HUT_RING]?.firstOrNull()?.let{r->TopographyStyle.ringPlace(world(r.point),
            if(loader.mapSettings.state.base==MapSettings.Base.TOPO)printedHuts.map{it.point}else names.filter{it.key.startsWith(TopographyStyle.HUT_DOTS+":")}.map{it.point})}
        val out=ArrayList(if(ring==null)names else TopographyStyle.clearOfRing(names,ring))
        for((owner,list)in spriteSets)for((i,s)in list.withIndex()){
            if(pose.zoom<s.minZoom)continue
            out.add(TopographyStyle.Label(if(owner==HUT_RING&&ring!=null)ring else world(s.point),"",0f,0,-100.0,key="sprite:$owner:$i",anchor=if(s.bottom)"bottom" else "center",sprite=s.bitmap))
        }
        return out
    }
    /** The pictures changed: the last names with the pictures now, to the renderer. */
    private fun publishSprites(){
        if(closed||!active)return
        val pose=view.planningPose
        synchronized(labelLock){
            val chosen=TopographyStyle.candidates(withPictures(baseLabels,pose),pose,view.width,view.height,view.pixelScale)
            if(chosen==lastLabels)return
            atlas=NativeLabels.atlas(chosen,view.context.assets);lastLabels=chosen
            // Handed over under the lock: the newer of the two publications arrives last.
            val batch=NativeLayerBatch(lastGroups,atlas);main.post{if(!closed)view.mapLayers(batch)}
        }
    }
    private val taGroups=HashMap<GpuUploadQueue.Id,LineGroup>()
    /** The trail's lines in Mercator (main or option), simplified for a tile zoom. */
    private val taCache=HashMap<Int,List<Pair<Boolean,List<VectorTile.Point>>>>()
    private var taNameCache:List<Pair<String,List<List<Coordinate>>>>?=null
    private fun taNameCurves(t:TeAraroa)=taNameCache?:t.nameCurves().also{taNameCache=it}
    private var nameFont:PaintedName.Font?=null
    /** The zoom band the name is painted for (its size on the ground), kept a little past
     * its ends so a camera resting on one does not repaint it back and forth. */
    private var nameBand=-1
    /** Per island: whether its name reads from its curve's end (kept upright, turning only once clearly upside down). */
    private val nameReversed=HashMap<String,Boolean>()
    private val nameGroups=HashMap<String,LineGroup>()
    /** The painted names for the camera now (one group per island, the same objects while
     * neither the zoom band nor the reading direction changes), or null outside zoom 5–11.5. */
    private fun paintedNames(t:TeAraroa,pose:CameraPose):List<LineGroup>?{
        val z=pose.zoom
        if(z<5||z>=11.5){nameBand=-1;return null}
        if(nameBand<0||z<nameBand-.15||z>=nameBand+1.15)nameBand=floor(z).toInt().coerceIn(5,11)
        val band=nameBand
        val font=nameFont?:runCatching{PaintedName.font(android.graphics.Typeface.createFromAsset(view.context.assets,TA_FONT),"Te Araroa")}.getOrNull()?.also{nameFont=it}?:return null
        // The ink NAME_PX tall at the band's middle zoom: from ~0.7x to ~1.4x that across it.
        val height=NAME_PX/(512.0*2.0.pow(band+.5))
        // The website's curve for these zooms: farther out, longer and smoother.
        val curveBand=when{band<7->0;band<9->1;else->2}
        val hits=ArrayList<Triple<List<VectorTile.Point>,Double,Double>>()
        return taNameCurves(t).mapIndexedNotNull{index,(island,curves)->
            val curve=curves.getOrNull(curveBand)?.takeIf{it.size>=2}?.map{VectorTile.Point((it.longitude+180)/360,CameraMath.mercatorY(it.latitude))}?:return@mapIndexedNotNull null
            val reversed=PaintedName.reversed(PaintedName.chord(font,curve,height),pose.bearing.toDouble(),nameReversed[island]).also{nameReversed[island]=it}
            // The North Island's sits on its curve (moved east of the trail); the South
            // Island's above it, as on the website.
            val above=if(island=="north")0.0 else height*1.2
            hits.add(Triple(curve,height,above))
            nameGroups.getOrPut("$island:$band:$reversed"){
                group(400,index,band*2+(if(reversed)1 else 0),doubleArrayOf(0.0,0.0,1.0,1.0),PaintedName.lines(font,curve,height,reversed,above,0xFFB8152F.toInt(),0xD9FAF3E4.toInt(),TA_ORDER+3))}
        }.also{nameHits=hits}
    }
    /** Where the painted names lie now (curve, height, offset north), for taps on them. */
    @Volatile private var nameHits=emptyList<Triple<List<VectorTile.Point>,Double,Double>>()
    /** Whether a tap at this ground point lands on the painted "Te Araroa" name. */
    fun teAraroaNameAt(longitude:Double,latitude:Double):Boolean{
        val font=nameFont?:return false;val p=VectorTile.Point((longitude+180)/360,CameraMath.mercatorY(latitude))
        return nameHits.any{(curve,height,above)->PaintedName.covers(font,curve,height,above,p)}
    }
    private fun taWidths(z:Int)=when{z<=5->2.6f to 1.3f;z<=8->3.2f to 1.7f;z<=11->4f to 2.2f;else->4.8f to 2.7f}
    private fun taPaths(t:TeAraroa,z:Int)=taCache.getOrPut(z){
        val tolerance=.5/(512.0*2.0.pow(z))
        fun merc(line:List<Coordinate>)=simplify(line.map{VectorTile.Point((it.longitude+180)/360,CameraMath.mercatorY(it.latitude))},tolerance)
        t.pieces.filter{it.line.size>=2}.map{true to merc(it.line)}+t.options.flatMap{s->s.parts.filter{it.size>=2}.map{false to merc(it)}}
    }
    /** Douglas–Peucker in Mercator units (ends kept). */
    private fun simplify(points:List<VectorTile.Point>,tolerance:Double):List<VectorTile.Point>{
        if(points.size<3)return points
        val keep=BooleanArray(points.size);keep[0]=true;keep[points.size-1]=true
        val stack=ArrayDeque<IntArray>();stack.add(intArrayOf(0,points.size-1))
        while(stack.isNotEmpty()){val (a,b)=stack.removeLast().let{it[0] to it[1]};if(b-a<2)continue
            val p=points[a];val q=points[b];val dx=q.x-p.x;val dy=q.y-p.y;val len=hypot(dx,dy)
            var best=-1;var bd=tolerance
            for(i in a+1 until b){val r=points[i];val d=if(len==0.0)hypot(r.x-p.x,r.y-p.y)else abs(dy*r.x-dx*r.y+q.x*p.y-q.y*p.x)/len;if(d>bd){bd=d;best=i}}
            if(best>=0){keep[best]=true;stack.add(intArrayOf(a,best));stack.add(intArrayOf(best,b))}}
        return points.filterIndexed{i,_->keep[i]}
    }
    /** The Te Araroa section (or bypass) whose line is under a tap at [zoom]: its slug. */
    fun teAraroaAt(longitude:Double,latitude:Double,zoom:Double,callback:(String?)->Unit){runCatching{worker.execute{
        val t=teAraroa;var found:String?=null
        if(t!=null&&loader.mapSettings.state.teAraroa){
            val x=(longitude+180)/360;val y=CameraMath.mercatorY(latitude);val reach=TAP_DP/(512.0*2.0.pow(zoom))
            var best=reach
            for(p in t.pieces){val b=p.box;if(longitude<b[0]-.05||longitude>b[2]+.05||latitude<b[1]-.05||latitude>b[3]+.05)continue
                val path=p.line.map{VectorTile.Point((it.longitude+180)/360,CameraMath.mercatorY(it.latitude))};val d=TrackHits.distance(path,x,y);if(d<best){best=d;found=p.section}}
            for(s in t.options)for(part in s.parts){val path=part.map{VectorTile.Point((it.longitude+180)/360,CameraMath.mercatorY(it.latitude))};val d=TrackHits.distance(path,x,y);if(d<best*.9){best=d;found=s.slug}}
        }
        val result=found
        main.post{if(!closed)callback(result)}
    }}.onFailure{callback(null)}}
    fun huntingAt(longitude:Double,latitude:Double,callback:(List<HuntingAreas.Area>)->Unit){runCatching{worker.execute{
        val x=(longitude+180)/360;val y=CameraMath.mercatorY(latitude)
        val found=huntingTiles.values.asSequence().flatten().filter{it.contains(x,y)}.distinctBy{it.id}.sortedBy{it.hectares}.toList()
        main.post{if(!closed)callback(found)}
    }}}
    private fun pump(){
        if(closed||!active||mask(loader.mapSettings.state).isEmpty())return
        val now=System.currentTimeMillis()
        while(leases.size<PARALLEL_TILES){
            val id=current.firstOrNull{it !in tiles&&!leases.containsKey(it)&&(retry[it]?:0)<=now}?:break
            val owned=loader.layerConsumer(current.indexOf(id).coerceAtLeast(0));leases[id]=owned
            if(closed||!active){leases.remove(id,owned);owned.release(true);return}
            val bodyFuture=startLeased(owned){loader.layerBody(owned,loader.vectorUrl(id.z,id.x,id.y))}
            if(bodyFuture==null){leases.remove(id,owned);retry[id]=now+REFUSED_RETRY_MILLIS;refused++;break}
            leaseStarted[id]=now;watchLeases()
            bodyFuture.whenComplete{body,error->runCatching{worker.execute{
                if(!leases.remove(id,owned)){owned.close();return@execute};owned.close();leaseStarted.remove(id)
                if(closed||id !in current){pump();return@execute}
                if(error==null&&body!=null&&body.status in 200..299){
                    try{val start=System.nanoTime();val enabled=mask(loader.mapSettings.state);val features=VectorTile.decode(body.bytes,id.z,id.x,id.y,enabled);tiles[id]=Tile(body,enabled,features);decoded++;lastDecodeMs=(System.nanoTime()-start)/1_000_000;lastKey=null}
                    catch(_:Exception){retry[id]=System.currentTimeMillis()+30000;diagnostics="Map layer data could not be decoded; imagery and routes remain available."}
                }else{retry[id]=System.currentTimeMillis()+15000;diagnostics="Topographic data unavailable · check connection or LINZ access."}
                // Admit the next bodies before CPU layout/atlas work; never serialize HTTP behind painting.
                pump();schedulePublication()
            }}}
        }
        // A free slot with refused or failed tiles waiting: wake for the earliest retry.
        if(leases.size<PARALLEL_TILES){
            val wake=current.filter{it !in tiles&&!leases.containsKey(it)}.mapNotNull{retry[it]}.minOrNull()
            if(wake!=null&&(retryWake==null||retryWake!!.isDone))retryWake=worker.schedule({retryWake=null;pump()},(wake-now).coerceAtLeast(1),TimeUnit.MILLISECONDS)
        }
    }
    private fun schedulePublication(delay:Long=8){if(closed||publication!=null&&!publication!!.isDone)return;publication=worker.schedule({publication=null;try{publish()}catch(_:Exception){diagnostics="Visible topographic data exceeds the current layer budget or could not be prepared; imagery and routes remain available.";lastKey=null}},delay.coerceAtLeast(1),TimeUnit.MILLISECONDS)}
    private fun publish(){
        if(closed||!active)return
        // During gestures, publish newly arrived overlay tiles at a bounded rate
        // (draping runs on background workers), instead of freezing until the
        // camera stops as before.
        val now=android.os.SystemClock.uptimeMillis()
        if(view.gestureInProgress&&now-lastPublishAt<GESTURE_PUBLISH_MILLIS){schedulePublication(GESTURE_PUBLISH_MILLIS-(now-lastPublishAt));return}
        lastPublishAt=now
        val state=loader.mapSettings.state;val pose=view.planningPose;val zoom=floor(pose.zoom*4)/4
        val ordered=current.sortedWith(compareBy<GpuUploadQueue.Id>{it.z}.thenBy{it.x}.thenBy{it.y})
        val painted=if(state.teAraroa)teAraroa?.let{paintedNames(it,pose)}else null
        if(painted==null)nameHits=emptyList()
        val key=listOf(state,ordered,tiles.mapValues{it.value.body.stamp?.fingerprint?:it.value.body.bytes.hashCode()},zoom,huntingRevision,huntingWanted,docRevision,taWanted,taRevision,painted)
        if(key==lastKey)return;lastKey=key
        // Like MapLibre's buckets: each source tile is decoded, styled, clipped and
        // packed once per styling; a publication only concatenates cached groups,
        // and the renderer repaints only overlay textures whose groups changed.
        val start=System.nanoTime();val groups=ArrayList<LineGroup>();val labels=ArrayList<TopographyStyle.Label>();val enabled=mask(state)
        val patches=LayerCover.display(ordered,tiles.keys)
        trimTiles(current.toSet()+patches.map{it.source})
        // NZ Topo prints its own tracks and huts: read for taps, not drawn.
        printedHuts=if(state.base==MapSettings.Base.TOPO){for((id,tile)in tiles)complete(id,tile,enabled);hutsPrinted(zoom)}else emptyList()
        if(state.overlays())for(patch in patches){val id=patch.source;val tile=tiles[id]?:continue
            complete(id,tile,enabled)
            // MapLibre evaluates ["zoom"] in filters at the tile's own zoom, layer
            // ranges and paint at the camera zoom.
            // Track sections named by their DOC walk (circuits) when the walk data is in.
            // Lines never depend on DOC's walks (only names do): every DOC page that
            // arrived used to restyle every tile and send all its lines again as new
            // groups, which the renderer then repainted, all on this one thread, so
            // with many walk names in view new tiles' tracks waited behind it.
            val walks=state.tracks&&zoom>=DocWalks.MIN_ZOOM&&docInfos.isNotEmpty()
            val styled=tile.styles.getOrPut(listOf(state,zoom,patch.zoom)){Styled(style.build(tile.features,state,zoom,patch.zoom.toDouble()))}
            val names=if(walks)tile.walkLabels.getOrPut(listOf(state,zoom,docRevision,patch.zoom)){style.build(marked(id,tile),state,zoom,patch.zoom.toDouble(),withLines=false).labels}else styled.output.labels
            val output=styled.output;val b=patch.clip.bounds
            groups.add(styled.groups.getOrPut(b.toList()){
                val clipped=ArrayList<TopographyStyle.Line>()
                for(line in output.lines)for(path in clip(line.points,b))if(path.size>=2)clipped.add(line.copy(points=path))
                group(id.z,id.x,id.y,b,clipped)
            })
            for(l in names)if(l.point.x>=b[0]&&l.point.x<b[2]&&l.point.y>=b[1]&&l.point.y<b[3])labels.add(if(l.symbol.isEmpty())l else l.copy(circle=false,sprite=HutIcons.bitmap(l.symbol,zoom)))
        }
        if(state.borders&&state.base==MapSettings.Base.LINZ&&zoom>=8){
            val parts=boundary?:BoundaryIndex(readBoundary()).also{boundary=it}
            borderGroups.keys.retainAll(ordered.toSet())
            for(id in ordered){
                val fragments=parts.fragments(id)
                if(fragments.isEmpty())continue
                val n=1.0/(1 shl id.z)
                groups.add(borderGroups.getOrPut(id){group(id.z+64,id.x,id.y,doubleArrayOf(id.x*n,id.y*n,(id.x+1)*n,(id.y+1)*n),fragments.map{TopographyStyle.Line(it,0x8c111111.toInt(),1f,.2f,3.8f)})})
                if(zoom>=11)for(clipped in fragments)if(clipped.size>1){val p=clipped[clipped.size/2];labels.add(TopographyStyle.Label(p,"LINZ imagery | Esri World Imagery",10f,0xffdddddd.toInt(),85.0,key="boundary:${p.x}:${p.y}"))}
            }
        }else borderGroups.clear()
        // DOC's walks where the map's tracks are not drawn yet: the track style, and
        // from FAR_NAMES_ZOOM the names of large walks (as the map names them from 12).
        if(state.overlays()&&farTracks(state,zoom)){
            farGroups.keys.retainAll(docWanted.toSet())
            val all=if(zoom>=FAR_NAMES_ZOOM)infos()else emptyMap()
            for(id in docWanted){val index=docTiles[id]?:continue
                if(id !in farGroups)farLines(id,index)?.let{parts->farGroups[id]=run{
                    val b=id.bounds;val lines=ArrayList<TopographyStyle.Line>()
                    for(part in parts)if(part.size>=2){
                        lines.add(TopographyStyle.Line(part,TRACK_HALO,2.6f,0f,0f,7))
                        lines.add(TopographyStyle.Line(part,TRACK_LINE,1.2f,3.6f,2.4f,8))}
                    group(id.z+192,id.x,id.y,b,lines)
                }}
                farGroups[id]?.let{groups.add(it)}
                if(all.isEmpty())continue
                val b=id.bounds
                fun inside(p:VectorTile.Point)=p.x>=b[0]&&p.x<b[2]&&p.y>=b[1]&&p.y<b[3]
                for(line in index.lines){val info=all[line.guid]?:continue
                    if(!info.large||info.name.isBlank())continue
                    val name=info.name.take(256)
                    // Keyed as track names (taps open the walk), by place: the same
                    // label whichever data tile the line came from.
                    fun add(p:VectorTile.Point,where:String)=labels.add(TopographyStyle.Label(p,name,12f,TRACK_LINE,TopographyStyle.WALK_PRIORITY,
                        key="${TopographyStyle.TRACK_LABELS}:$name:$where",spacing=650f,ref=line.guid))
                    for(path in line.paths)for((p,where) in TopographyStyle.crossings(path,floor(zoom).toInt()))if(inside(p))add(p,where)
                    line.paths.maxByOrNull{it.size}?.let{path->path[path.size/2].takeIf(::inside)?.let{add(it,"walk:${line.guid}")}}
                }
            }
        }else farGroups.clear()
        // Hunting permit areas: hatched blaze orange inside a bolder dashed outline, names when closer.
        if(state.hunting&&zoom>=HuntingAreas.MIN_ZOOM){
            huntingGroups.keys.retainAll(huntingWanted.toSet());val named=HashSet<Long>()
            for(id in huntingWanted){val areas=huntingTiles[id]?:continue
                groups.add(huntingGroups.getOrPut(id){
                    val b=id.bounds;val lines=ArrayList<TopographyStyle.Line>()
                    val spacing=HuntingAreas.hatchSpacing(id.z)
                    for(area in areas)for(part in HuntingAreas.hatch(area,b,spacing))lines.add(TopographyStyle.Line(part,HUNTING_HATCH,1.3f,0f,0f,Int.MAX_VALUE-1))
                    for(area in areas)for(ring in area.rings)for(part in clip(ring,b))if(part.size>=2)lines.add(TopographyStyle.Line(part,HUNTING_LINE,2.8f,8f,4f))
                    group(id.z+128,id.x,id.y,b,lines)
                })
                if(zoom>=HuntingAreas.NAME_ZOOM)for(area in areas)if(area.name.isNotBlank()&&named.add(area.id))area.anchor?.let{p->
                    labels.add(TopographyStyle.Label(p,area.name,11f,HUNTING_TEXT,140.0,key=style.labelKey("hunting",area.name,p)))}
            }
        }else huntingGroups.clear()
        // Te Araroa: its line and bypasses, then its food stops, shops and places to stay
        // as dots (names closer in), and the trail's name once on each island.
        val trail=teAraroa
        if(state.teAraroa&&trail!=null){
            taGroups.keys.retainAll(taWanted.toSet())
            for(id in taWanted){val b=id.bounds
                // Paint order is global (layer-major, as MapLibre): above the map's own
                // lines (ordered by style layer), below hunting areas' outlines.
                taGroups.getOrPut(id){
                    val lines=ArrayList<TopographyStyle.Line>();val w=taWidths(id.z)
                    for(path in taPaths(trail,id.z))for(part in clip(path.second,b))if(part.size>=2){
                        if(path.first){lines.add(TopographyStyle.Line(part,TA_HALO,w.first,0f,0f,TA_ORDER));lines.add(TopographyStyle.Line(part,TA_LINE,w.second,0f,0f,TA_ORDER+2))}
                        else lines.add(TopographyStyle.Line(part,TA_OPTION,w.second*.75f,5f,3.6f,TA_ORDER+1))}
                    group(id.z+256,id.x,id.y,b,lines)
                }.takeIf{it.lines>0}?.let{groups.add(it)}
                fun inside(p:VectorTile.Point)=p.x>=b[0]&&p.x<b[2]&&p.y>=b[1]&&p.y<b[3]
                fun merc(c:Coordinate)=VectorTile.Point((c.longitude+180)/360,CameraMath.mercatorY(c.latitude))
                // Food stops (towns) from zoom 9, a level before the campsites (names from 10). From
                // the zoom track names start, each splits into its shops and cafés (named from
                // 14); a stop with none listed (a box to send) keeps its own dot.
                val split=zoom>=TopographyStyle.TRACK_NAME_ZOOM
                if(zoom>=9)for((i,s) in trail.stops.withIndex()){if(split&&i in trail.stocked)continue;val p=merc(s.point);if(!inside(p))continue
                    labels.add(TopographyStyle.Label(p,"",0f,0,40.0,key="$TA_STOP:$i",anchor="center",sprite=FoodIcons.bitmap(s.kind,if(zoom<10)13 else 17)))
                    if(zoom>=10)labels.add(TopographyStyle.Label(p,s.name,11f,0xFFE7F7EC.toInt(),42.0,key="$TA_STOP-name:$i",anchor="top",gap=8f))}
                if(split)for((i,x) in trail.shops.withIndex()){val p=merc(x.point);if(!inside(p))continue
                    labels.add(TopographyStyle.Label(p,"",0f,0,44.0,key="$TA_SHOP:$i",anchor="center",sprite=FoodIcons.bitmap(x.kind,if(zoom<14)14 else 18)))
                    if(zoom>=14)labels.add(TopographyStyle.Label(p,x.name,11f,0xFFECF8EF.toInt(),46.0,key="$TA_SHOP-name:$i",anchor="top",gap=9f))}
                // Places to stay the map does not show itself (huts it does): campsites, holiday parks, lodges.
                if(zoom>=10)for((i,pl) in trail.places.withIndex()){val pt=pl.point?:continue;if(pl.approx||pl.hut)continue;val p=merc(pt);if(!inside(p))continue
                    val lodge=pl.type=="Hostel"||pl.type=="Lodge"
                    labels.add(TopographyStyle.Label(p,"",if(zoom<13)2.2f else 3.2f,if(lodge)TA_LINE else 0xFFFFF4F6.toInt(),48.0,circle=true,key="$TA_PLACE:$i",halo=if(lodge)0xFFFFF4F6.toInt() else TA_LINE))
                    if(zoom>=12)labels.add(TopographyStyle.Label(p,pl.name,11f,0xFFFFE3E8.toInt(),50.0,key="$TA_PLACE-name:$i",anchor="top"))}
            }
            // The name, once on each island (zoom 5 to 11.5): painted onto the map along a
            // smoothed curve of the trail, as print on a paper map (see PaintedName).
            painted?.let{groups.addAll(it)}
        }else taGroups.clear()
        // A camera-dependent atlas order repainted/reuploaded the same strings on pans.
        // Fixed priority/key order keeps atlas slots stable; screen placement still follows camera.
        baseLabels=labels.toList()
        synchronized(labelLock){
            val chosen=TopographyStyle.candidates(withPictures(labels,pose),pose,view.width,view.height,view.pixelScale)
            if(groups.size!=lastGroups.size||groups.indices.any{groups[it]!==lastGroups[it]})lastGroups=groups
            lastBuildMs=(System.nanoTime()-start)/1_000_000
            if(chosen!=lastLabels){val a=System.nanoTime();atlas=NativeLabels.atlas(chosen,view.context.assets);lastLabels=chosen;lastAtlasMs=(System.nanoTime()-a)/1_000_000}
            val batch=NativeLayerBatch(lastGroups,atlas);main.post{if(!closed)view.mapLayers(batch)}
        }
        diagnostics="Topography tiles: ${tiles.size} prepared (${current.count{it in tiles}}/${current.size} in view) · downloading ${leases.size}/$PARALLEL_TILES · oldest ${leaseStarted.values.minOrNull()?.let{(System.currentTimeMillis()-it)/1000}?:0} s · stale releases $staleReleases · refused $refused · decoded $decoded · hunting ${huntingTiles.size}/${huntingWanted.size} tiles, ${huntingLeases.size} loading, $huntingFailures failed\nVector decode: $lastDecodeMs ms · layer build: $lastBuildMs ms · font atlas: $lastAtlasMs ms\nLine groups: ${groups.size} · lines ${groups.sumOf{it.lines}} · label candidates ${atlas.labels.size} · atlas ${atlas.width}×${atlas.height}"
    }
    /** Reads the layers of [tile] now wanted that were not when it was decoded. */
    private fun complete(id:GpuUploadQueue.Id,tile:Tile,enabled:Set<String>){
        val missing=enabled-tile.mask;if(missing.isEmpty())return
        tile.features=tile.features+VectorTile.decode(tile.body.bytes,id.z,id.x,id.y,missing);tile.mask=tile.mask+missing;tile.styles.clear();tile.walkLabels.clear();tile.marked=null;tile.markedRevision=-1;decoded++
    }
    private fun readBoundary():List<List<VectorTile.Point>>{
        val json=view.context.assets.open("imagery-boundary.geojson").bufferedReader().use{JSONObject(it.readText())};val result=ArrayList<List<VectorTile.Point>>()
        val features=json.getJSONArray("features");for(i in 0 until features.length()){val geo=features.getJSONObject(i).getJSONObject("geometry");val paths=geo.getJSONArray("coordinates");for(j in 0 until paths.length()){val path=paths.getJSONArray(j);result.add(List(path.length()){k->val p=path.getJSONArray(k);VectorTile.Point((p.getDouble(0)+180)/360,(1-asinh(tan(Math.toRadians(p.getDouble(1))))/PI)/2)})}}
        return result
    }
    private fun group(z:Int,x:Int,y:Int,clip:DoubleArray,lines:List<TopographyStyle.Line>)=LineGroup.pack(z,x,y,clip,lines)
    private fun clip(path:List<VectorTile.Point>,box:DoubleArray)=BoundaryIndex.clip(path,box)
    override fun close(){closed=true;spriteWorker.shutdownNow();farWorker.shutdownNow();routeJobs.shutdownNow();timer?.cancel(false);publication?.cancel(false);retryWake?.cancel(false);releaseAll();worker.shutdownNow();view.onLayerProjection={_,_->}}
}
