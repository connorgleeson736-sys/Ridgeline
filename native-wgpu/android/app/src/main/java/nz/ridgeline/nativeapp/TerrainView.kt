package nz.ridgeline.nativeapp

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.view.*
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.*

data class CameraPose(val longitude:Double=170.14219572,val latitude:Double=-43.5955671,
                      val zoom:Double=11.9,val bearing:Float=-24f,val pitch:Float=58f,val elevation:Float=3724f)

/** One GPU owner, coalesced native display-vsync frames and bounded uploads.
 * Camera gesture dynamics are still a prototype; see open parity gates. */
/** Render scale while moving with "Lower resolution while moving" (44% fewer pixels). */
private const val MOTION_SCALE=.75f
/** Power saving: drawing scale when still and while moving; frames at most 30 a second. */
// Power saving: one fixed 60% render scale (no resize on touch), at most 20 frames a second.
private const val POWER_SCALE=.6f
/** The aerial map's tilt when the compass (or leaving NZ Topo) tips it up. */
private const val TILT=58f
private const val POWER_MOTION_SCALE=.6f
private const val POWER_FRAME_NANOS=50_000_000L
/** Names further than this many screen widths from the view's centre are not shown. */
/** Names further than this many screens from the view's centre are not shown (farLabels). */
internal const val FAR_LABEL_SCREENS=2.5

class TerrainView(context:Context):SurfaceView(context),SurfaceHolder.Callback {
    // Above the decode workers (default priority): on two fast cores the
    // frame must not queue behind tile decoding.
    private val thread=HandlerThread("ridgeline-gpu",android.os.Process.THREAD_PRIORITY_DISPLAY).apply{start()}
    private val gpu=Handler(thread.looper)
    private val inputThread=HandlerThread("RidgelineInput",android.os.Process.THREAD_PRIORITY_DISPLAY).apply{start()}
    private val input=Handler(inputThread.looper)
    @Volatile private var handle=0L
    @Volatile private var live=false
    @Volatile private var active=true
    private val cameraPreferences=context.getSharedPreferences("camera",0)
    private val latestCamera=LatestCamera(runCatching{
        CameraPose(Double.fromBits(cameraPreferences.getLong("lon",170.14219572.toBits())),Double.fromBits(cameraPreferences.getLong("lat",(-43.5955671).toBits())),Double.fromBits(cameraPreferences.getLong("zoom",11.9.toBits())),cameraPreferences.getFloat("bearing",-24f),cameraPreferences.getFloat("pitch",58f),cameraPreferences.getFloat("elevation",3724f)).also{
            require(it.longitude in 165.0..180.0&&it.latitude in -49.0..-33.0&&it.zoom in 4.0..19.0&&it.bearing.isFinite()&&it.pitch in 0f..85f&&it.elevation.isFinite())
        }
    }.getOrElse{CameraPose()})
    var cameraPose:CameraPose
        get()=latestCamera.read().pose
        private set(value){latestCamera.publish(value)}
    @Volatile private var groundedPose:CameraPose?=null
    @Volatile private var submittedPose:CameraPose?=null
    @Volatile private var submittedFrom:CameraPose?=null
    val planningPose:CameraPose get()=if(submittedFrom==cameraPose)submittedPose?:cameraPose else cameraPose
    private val surfaceFocus=SurfaceFocusTracker()
    fun surfaceFocusFor(pose:CameraPose):SurfaceFocus?=surfaceFocus.current(pose,width,height,pixelScale,android.os.SystemClock.elapsedRealtime())
    private val frameStats=ByteBuffer.allocateDirect(112).order(ByteOrder.LITTLE_ENDIAN)
    private val frameTimings=java.util.concurrent.atomic.AtomicLongArray(14)
    private fun frameReport():String{val t=LongArray(14){frameTimings.get(it)};return "Acquire wait: ${t[0]/1_000_000.0} ms · submitted revision ${t[2]} · GPU outstanding ${t[9]}\nHost→GPU overlay bytes route/cartography: ${t[10]}/${t[11]} · coherent commits ${t[12]}/${t[13]}\n"+if(t[8]!=0L&&t[3]!=0L)"Actual displayed revision ${t[5]} · last input→display ${if(t[4]>0)"${t[4]/1_000_000.0} ms"else "n/a"} · display queue ${t[6]}"else "Actual display timestamps unavailable on this backend/driver"}
    private val focusBytes=ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN)
    private var focusCoverDirty=false
    val gestureInProgress get()=gestureActive
    @Volatile private var lastBacklog=0
    internal fun loadingSnapshot()="Overlay lines: packets ${lineCounts[0]} · accepted ${lineCounts[1]} · rejected ${lineCounts[2]} · re-sent in full ${lineCounts[3]} · groups ${layerBatch?.lines?.size?:0} (renderer holds ${heldLines?.second?.size?:0}) · names applied ${if(layerBatch===appliedLayers)"yes" else "waiting"}\n"+frameReport()+"\nGPU uploads waiting: ${uploads.size()} · outstanding submissions: $lastBacklog\nGPU admission: ${uploads.outcomeStats()}\nGPU errors recorded: ${runCatching{NativeBridge.gpuErrors()}.getOrDefault(-1L)}\nResident geometry/images: ${residency.geometry.size}/${residency.images.size}\nNative render CPU/wait last/max: $renderLastMs/$renderMaxMs ms\nDetail focus: "+if(surfaceFocusFor(planningPose)!=null)"measured visible terrain"else"map pivot (no current terrain hit)"
    val canPrepareAhead get()=live&&active&&!gestureActive&&lastBacklog==0&&!uploads.isNotEmpty()
    fun checkPreparationRoom(callback:(Boolean)->Unit){gpu.post{
        if(live&&active&&handle!=0L&&!gestureActive&&presentationFailures==0){lastBacklog=NativeBridge.gpuBacklog(handle);callback(canPrepareAhead)}else callback(false)
    }}
    fun updateWarmDemand(geometry:Set<GpuUploadQueue.Id>,images:Set<GpuUploadQueue.Id>){uploads.updateWarm(geometry,images)}
    /** Camera zoom limit: 19, or 16 on NZ Topo (as Capacitor sets for its topo map). */
    var maxZoom=19.0
        set(value){field=value;if(cameraPose.zoom>value){cameraPose=cameraPose.copy(zoom=value);changed()}}
    fun hasResidentTile(id:GpuUploadQueue.Id,geometry:Boolean)=id in(if(geometry)residency.geometryIds else residency.imageIds)
    fun hasResidentCoverage(id:GpuUploadQueue.Id,geometry:Boolean,sharp:Boolean=false):Boolean {
        val current=residency
        return (if(geometry)current.geometryCoverage else current.imageCoverage).complete(id,!sharp)
    }
    internal fun frameReady()=submittedPose==cameraPose
    internal fun groundedFrameReady()=groundedPose==cameraPose&&submittedPose==cameraPose
    val longitude get()=cameraPose.longitude
    val latitude get()=cameraPose.latitude
    val zoom get()=cameraPose.zoom
    val bearing get()=cameraPose.bearing
    val pitch get()=cameraPose.pitch
    val centerElevation get()=cameraPose.elevation
    val pixelScale:Double get()=resources.displayMetrics.density.toDouble()
    val renderZoom:Double get()=zoom+ln(pixelScale)/ln(2.0)
    var onMapTap:((Double,Double,Int)->Unit)?=null
    var routeEditing=false
    var onWaypointDragStart:((Int)->Boolean)?=null
    var onWaypointDrag:((Coordinate)->Unit)?=null
    var onWaypointDragEnd:((Boolean)->Unit)?=null
    @Volatile private var routePacket:ByteBuffer?=null
    private var appliedRoutes:ByteBuffer?=null
    private data class StylePacket(val bytes:ByteBuffer,val resetGeometry:Boolean,val plane:Boolean)
    @Volatile private var stylePacket:StylePacket?=null
    @Volatile private var appliedStyle:StylePacket?=null
    @Volatile private var layerBatch:NativeLayerBatch?=null
    private var appliedLayers:NativeLayerBatch?=null
    @Volatile private var parsedLines:Pair<Long,List<LineGroup>>?=null
    /** Line group ids the renderer [handle] holds (line parser thread only). */
    private var heldLines:Pair<Long,Set<Long>>?=null
    /** Overlay line packets sent / accepted / rejected / re-sent in full (diagnostics). */
    private val lineCounts=java.util.concurrent.atomic.AtomicLongArray(4)
    /** Packet for [groups]: bodies only for groups the renderer does not hold. */
    private fun linePacket(groups:List<LineGroup>,held:Set<Long>)=LineGroup.packet(groups,held)
    private val parsingLines=AtomicBoolean()
    private val lineParser=java.util.concurrent.Executors.newSingleThreadExecutor{run->Thread({android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DEFAULT);run.run()},"RidgelineLinePackets")}
    /** A packet the renderer refused: not re-sent before its back-off ends
     * (it was re-sent every frame, 844 times in one session). */
    private var refusedLines:Triple<Long,List<LineGroup>,Long>?=null;private var lineRefusals=0
    private var deferredLayer:NativeLayerBatch?=null
    private var deferredLayerSince=0L
    private fun prepareMapLines(){
        if(!live||!active||handle==0L||!parsingLines.compareAndSet(false,true))return
        try{lineParser.execute{
            try{while(live&&active){
                val scene=handle;val packet=layerBatch?.lines?:break
                if(scene==0L||parsedLines?.let{it.first==scene&&it.second===packet}==true)break
                val now=android.os.SystemClock.uptimeMillis()
                if(refusedLines?.let{it.first==scene&&it.second===packet&&now<it.third}==true)break
                // Parsing happens before the renderer mutex inside JNI. Never
                // hold the camera or GPU HandlerThread behind a large packet.
                val held=heldLines?.takeIf{it.first==scene}?.second?:emptySet()
                lineCounts.incrementAndGet(0)
                var result=NativeBridge.cartography(scene,linePacket(packet,held))
                if(result==2){lineCounts.incrementAndGet(3);result=NativeBridge.cartography(scene,linePacket(packet,emptySet()))}
                if(result!=1){
                    // Refused before the renderer changed anything: it still holds
                    // what it held, so the next packet stays incremental (forgetting
                    // that made every later packet a full one).
                    lineCounts.incrementAndGet(2)
                    val wait=minOf(30_000L,250L shl minOf(lineRefusals,7));lineRefusals++
                    refusedLines=Triple(scene,packet,now+wait);gpu.postDelayed({requestFrame()},wait);break
                }
                lineCounts.incrementAndGet(1);lineRefusals=0;refusedLines=null
                heldLines=scene to packet.mapTo(HashSet()){it.id}
                if(scene==handle&&live){parsedLines=scene to packet;requestFrame()}
            }}finally{parsingLines.set(false)}
        }}catch(_:java.util.concurrent.RejectedExecutionException){parsingLines.set(false)}
    }
    @Volatile private var inspection:Pair<Long,Coordinate?> = 0L to null
    private var appliedInspection:Pair<Long,Coordinate?>?=null
    @Volatile private var gpsPoint:Pair<Long,Coordinate?> = 0L to null
    private var appliedGps:Pair<Long,Coordinate?>?=null
    fun locationPoint(point:Coordinate?){if(gpsPoint.second==point)return;gpsPoint=gpsPoint.first+1 to point;requestFrame()}
    fun inspect(point:Coordinate?){if(inspection.second==point)return;inspection=inspection.first+1 to point;requestFrame()}
    /** Elevation-chart section ends (A, B), projected each frame like labels. */
    @Volatile private var rangeMarkers:List<Coordinate> = emptyList()
    private val markerInput=ByteBuffer.allocateDirect(32).order(ByteOrder.LITTLE_ENDIAN);private val markerOutput=ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN)
    private var appliedMarkers:List<Coordinate>?=null;private var markerPose:CameraPose?=null;private var markerSize=0L;private var markerShift=0.0
    internal var onRangeMarkers:(List<Coordinate>,FloatArray)->Unit={_,_->}
    fun rangeMarkers(points:List<Coordinate>){if(points==rangeMarkers)return;rangeMarkers=points;requestFrame()}
    /** Points shown as views over the map (waypoint pins, a dropped pin, ruler points and
     * labels), projected each frame the camera moves, as the range markers. */
    @Volatile private var pinPoints:List<Coordinate> = emptyList()
    private var appliedPins:List<Coordinate>?=null;private var pinPose:CameraPose?=null;private var pinSize=0L;private var pinShift=0.0
    private var pinInput:ByteBuffer?=null;private var pinOutput:ByteBuffer?=null
    internal var onPins:(List<Coordinate>,FloatArray)->Unit={_,_->}
    fun pins(points:List<Coordinate>){if(points==pinPoints)return;pinPoints=points;requestFrame()}
    /** Compare's cursor: a dot on each line at the graph's distance, projected as the pins. */
    @Volatile private var dotPoints:List<Coordinate> = emptyList()
    private var appliedDots:List<Coordinate>?=null;private var dotPose:CameraPose?=null;private var dotSize=0L;private var dotShift=0.0
    private var dotInput:ByteBuffer?=null;private var dotOutput:ByteBuffer?=null
    internal var onDots:(List<Coordinate>,FloatArray)->Unit={_,_->}
    fun dots(points:List<Coordinate>){if(points==dotPoints)return;dotPoints=points;requestFrame()}
    /** Where the phone is, projected the same way ([LocationView] draws it). */
    @Volatile private var mePoint:List<Coordinate> = emptyList()
    private var appliedMe:List<Coordinate>?=null;private var mePose:CameraPose?=null;private var meSize=0L;private var meShift=0.0
    private val meInput=ByteBuffer.allocateDirect(16).order(ByteOrder.LITTLE_ENDIAN);private val meOutput=ByteBuffer.allocateDirect(12).order(ByteOrder.LITTLE_ENDIAN)
    internal var onMe:(FloatArray)->Unit={}
    fun me(point:Coordinate?){val next=listOfNotNull(point);if(next==mePoint)return;mePoint=next;requestFrame()}
    /** How far the map runs above the rest of the screen's views, behind the status bar
     * (pixels): what the renderer places is this much lower than in their coordinates. */
    @Volatile var topExtra=0
    /** Press and hold the map (not while drawing a route or painting): x, y in pixels. */
    var onLongPress:((Double,Double)->Unit)?=null
    @Volatile private var labelPlacement:Pair<NativeLabelAtlas,ByteBuffer>?=null
    private var appliedPlacement:Pair<NativeLabelAtlas,ByteBuffer>?=null
    private var curveAtlas:NativeLabelAtlas?=null;private var curveSet:NativeLabels.Curves?=null;private var curvePose:CameraPose?=null;private var curveWidth=-1;private var curveHeight=-1;private var curveShift=Double.NaN
    private val labelProjection=ByteBuffer.allocateDirect(512*12).order(ByteOrder.LITTLE_ENDIAN)
    private var labelPose:CameraPose?=null;private var labelSize=0L;private var labelTime=0L
    /** GPU terrain visibility of every label candidate (read back a few frames
     * late): hidden names are left out of collision placement, as in MapLibre,
     * so names behind a ridge no longer take the space of visible ones. */
    private val labelVisibilityBytes=ByteBuffer.allocateDirect(512)
    private var labelVisibilityRevision=-1L;private var labelVisible:ByteArray?=null
    internal var onLayerProjection:(NativeLabelAtlas,FloatArray)->Unit={_,_->}
    internal fun mapLayers(batch:NativeLayerBatch){layerBatch=batch;prepareMapLines();requestFrame()}
    internal fun placeMapLabels(atlas:NativeLabelAtlas,buffer:ByteBuffer){if(labelPlacement?.let{it.first===atlas&&it.second==buffer}==true)return;labelPlacement=atlas to buffer;requestFrame()}

    /** The map is in 3D (lower resolution while moving applies only then). */
    @Volatile private var threeDNow=true
    internal fun configure(value:MapSettings.State,resetGeometry:Boolean=false){threeDNow=value.threeD;val previous=stylePacket;val bytes=ByteBuffer.allocateDirect(28).order(ByteOrder.LITTLE_ENDIAN).apply{putInt(value.base.ordinal);putInt(if(value.natural)1 else 0);putInt(if(value.hillshade)1 else 0);putFloat(value.relief);putInt(if(value.sky ushr 24==0)(if(NativeUi.dark)NIGHT_SKY else CLEAR_SKY)else value.sky);putInt(if(value.threeD)1 else 0);putInt(0);rewind()};stylePacket=StylePacket(bytes,resetGeometry||(previous?.resetGeometry==true&&previous!==appliedStyle),!value.needsElevation());requestFrame()}
    internal fun clearGeometry(){uploads.clearGeometry();gpu.post{if(handle!=0L){NativeBridge.clearGeometry(handle);refreshResidency()};safetyPose=null;post{onData()};requestFrame()}}
    internal fun clearImages(){uploads.clearImages();gpu.post{if(handle!=0L){NativeBridge.clearImages(handle);refreshResidency()};post{onData()};requestFrame()}}
    @Volatile private var demandPacket:ByteBuffer?=null
    private var appliedDemand:ByteBuffer?=null
    private var uploadDemand:Pair<Set<GpuUploadQueue.Id>,Set<GpuUploadQueue.Id>>?=null
    private val projectedBytes=ByteBuffer.allocateDirect(2000*12).order(ByteOrder.LITTLE_ENDIAN)
    @Volatile private var projected=FloatArray(0)
    /** The waypoints' positions from [projectedBytes]: the same array while nothing
     * moved (it is shared with the UI thread, so a change is always a new array). */
    private fun projectedChanged(count:Int):FloatArray{
        val old=projected;val n=count*3
        if(old.size==n){var same=true;for(i in 0 until n)if(projectedBytes.getFloat(i*4)!=old[i]){same=false;break};if(same)return old}
        return FloatArray(n){projectedBytes.getFloat(it*4)}
    }
    fun projectedWaypoints()=projected
    /** [shape]: the first path's points along a followed track (drawn as line,
     * no waypoint dot, not selectable); empty for none. [gradient]: over them, a line in its colours. */
    internal fun routes(paths:List<Triple<List<Coordinate>,Int,Int>>,shape:List<Boolean> = emptyList(),gradient:Steepness.Painted?=null){
        val flags=shape.takeIf{f->f.any{it}&&paths.isNotEmpty()&&f.size==paths[0].first.size}
        val buffer=ByteBuffer.allocateDirect(4+paths.sumOf{12+it.first.size*16}+(flags?.let{4+it.size}?:if(gradient!=null)4 else 0)+(gradient?.let{4+it.points.size*20}?:0)).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(paths.size)
        for((points,color,selected)in paths){buffer.putInt(points.size);buffer.putInt(color);buffer.putInt(selected);for(p in points){buffer.putDouble(p.longitude);buffer.putDouble(p.latitude)}}
        if(flags!=null){buffer.putInt(flags.size);for(f in flags)buffer.put(if(f)1 else 0)}else if(gradient!=null)buffer.putInt(0)
        if(gradient!=null){buffer.putInt(gradient.points.size);for((i,p)in gradient.points.withIndex()){buffer.putDouble(p.longitude);buffer.putDouble(p.latitude);buffer.putInt(gradient.colors[i])}}
        waypointShape=flags.orEmpty()
        buffer.rewind();routePacket=buffer;requestFrame()
    }
    @Volatile private var waypointShape:List<Boolean> = emptyList()
    private fun nearestWaypoint(x:Double,y:Double):Int {
        val points=projected;val radius=20*pixelScale;var best=radius*radius;var found=-1;val shape=waypointShape
        for(i in 0 until points.size/3)if(points[i*3+2]>0&&!shape.getOrElse(i){false}){val dx=x-points[i*3];val dy=y-points[i*3+1];val d=dx*dx+dy*dy;if(d<best){best=d;found=i}}
        return found
    }
    private var focusAnimation:android.animation.ValueAnimator?=null
    /** Where the map was last sent (a hut, a route, the location) with nobody having moved it
     * since: kept in the middle while the ground's height there loads (CameraMath.settled). */
    private var aim:Coordinate?=null
    private fun aim(at:CameraPose){aim=runCatching{Coordinate(at.longitude,at.latitude)}.getOrNull();recenterPending=true}
    override fun onSizeChanged(w:Int,h:Int,oldw:Int,oldh:Int){
        super.onSizeChanged(w,h,oldw,oldh)
        // A sheet resizes the map from below: what was at the old view's middle stays
        // where it is on screen, so the map does not jump as the sheet settles.
        if(oldw==w&&oldh>0&&h>0&&h!=oldh&&!gestureActive&&focusAnimation==null){
            val pose=cameraPose
            val a=CameraMath.anchor(pose,w,oldh,pixelScale,w*.5,oldh*.5)?:return
            CameraMath.anchored(pose,a,w,h,pixelScale,w*.5,oldh*.5)?.let{if(it!=pose){cameraPose=it;changed()}}
        }
    }
    /** Frames [points]; [animate]: eased there over 900 ms (as the website's fit), a touch stops it.
     * [glide]: quicker (650 ms), and when the target is far off the map zooms out on the way so
     * the move reads as a pan across, not a blur (opening a route). */
    fun focus(points:List<Coordinate>,maximumZoom:Double=14.0,animate:Boolean=false,glide:Boolean=false){
        if(points.isEmpty())return
        focusAnimation?.let{focusAnimation=null;it.removeAllListeners();it.cancel()}
        val minLon=points.minOf{it.longitude};val maxLon=points.maxOf{it.longitude}
        val minLat=points.minOf{it.latitude};val maxLat=points.maxOf{it.latitude}
        val span=max((maxLon-minLon)/360,(asinh(tan(Math.toRadians(maxLat)))-asinh(tan(Math.toRadians(minLat))))/(2*PI))
        // The map above a sheet ([bottomInset]): sized to it, centred in it.
        val visible=visibleHeight()
        val size=min(width/pixelScale,visible/pixelScale)*.65
        val z=if(span>0)ln(size/(512*span))/ln(2.0) else 15.0
        val target=(cameraPose.copy(longitude=(minLon+maxLon)/2,latitude=CameraMath.latitude((CameraMath.mercatorY(minLat)+CameraMath.mercatorY(maxLat))*.5),zoom=z.coerceIn(4.0,maximumZoom.coerceIn(4.0,maxZoom)),pitch=min(pitch,45f)))
        aim(target)
        val from=cameraPose
        val still=abs(target.longitude-from.longitude)<1e-9&&abs(target.latitude-from.latitude)<1e-9&&abs(target.zoom-from.zoom)<1e-6&&target.pitch==from.pitch
        if(!animate||still||width==0||!active){cameraPose=target;changed();return}
        moveTo(target,size,glide)
    }
    /** Back to [view] (an earlier [cameraPose]) with the same glide as a route or track opening. */
    /** The camera to [view] at once (the Region frame following its bar). */
    /** A glide (glideTo, focus) is under way. */
    val gliding get()=focusAnimation!=null
    fun place(view:CameraPose){focusAnimation?.let{focusAnimation=null;it.removeAllListeners();it.cancel()};cameraPose=view;changed()}
    fun glideTo(view:CameraPose){
        focusAnimation?.let{focusAnimation=null;it.removeAllListeners();it.cancel()}
        aim(view)
        val from=cameraPose
        val still=abs(view.longitude-from.longitude)<1e-9&&abs(view.latitude-from.latitude)<1e-9&&abs(view.zoom-from.zoom)<1e-6&&view.pitch==from.pitch&&view.bearing==from.bearing
        if(still)return
        if(width==0||!active){cameraPose=view;changed();return}
        moveTo(view,min(width/pixelScale,visibleHeight()/pixelScale)*.65,true)
    }
    /** A tapped hut to the middle of the map above its page: the same zoom, tilt and bearing. [height]:
     * the ground's there (as pick gives it), so the hut does not shift once the map has arrived
     * (in 3D: the flat map lies at no height, and raising the camera would zoom it out).
     * Nothing when it is there already, or a finger is moving the map. */
    fun slideTo(point:Coordinate,height:Double?=null){
        if(gestureActive)return
        val pose=cameraPose
        if(CameraMath.apart(pose,point.longitude,point.latitude)<CameraMath.CENTRED)return
        val target=pose.copy(longitude=point.longitude,latitude=point.latitude,elevation=height?.takeIf{threeDNow&&it.isFinite()}?.toFloat()?:pose.elevation)
        focusAnimation?.let{focusAnimation=null;it.removeAllListeners();it.cancel()}
        aim(target)
        if(width==0||!active){cameraPose=target;changed();return}
        moveTo(target,0.0,glide=true,dips=false,raises=true)
    }
    private fun moveTo(target:CameraPose,size:Double,glide:Boolean,dips:Boolean=glide,raises:Boolean=false){
        val from=cameraPose
        stopMotion()
        // Centre in Mercator, zoom and tilt eased together (MapLibre's ease curve).
        val fx=(from.longitude+180)/360;val tx=(target.longitude+180)/360;val fy=CameraMath.mercatorY(from.latitude);val ty=CameraMath.mercatorY(target.latitude)
        // Gliding: the zoom that shows both ends at once; below the lower of the two ends'
        // zooms, the path dips to it at the middle (a sine), so both stay in sight.
        val dip=if(dips){val apart=max(abs(tx-fx),abs(ty-fy));if(apart>0){val both=ln(size*.9/(512*apart))/ln(2.0);(min(from.zoom,target.zoom)-both).coerceIn(0.0,6.0)}else 0.0}else 0.0
        // The bearing turns the short way round (unchanged for a focus).
        val turn=((target.bearing-from.bearing)%360f+540f)%360f-180f
        focusAnimation=android.animation.ValueAnimator.ofFloat(0f,1f).apply{
            duration=if(glide)650 else 900;interpolator=android.view.animation.PathInterpolator(.25f,.1f,.25f,1f)
            addUpdateListener{if(focusAnimation!==it)return@addUpdateListener
                val t=(it.animatedValue as Float).toDouble()
                val z=from.zoom+(target.zoom-from.zoom)*t-dip*sin(PI*t)
                cameraPose=cameraPose.copy(longitude=(fx+(tx-fx)*t)*360-180,latitude=CameraMath.latitude(fy+(ty-fy)*t),zoom=z.coerceIn(4.0,maxZoom),pitch=(from.pitch+(target.pitch-from.pitch)*t).toFloat(),bearing=from.bearing+turn*t.toFloat(),elevation=if(raises)from.elevation+(target.elevation-from.elevation)*t.toFloat() else cameraPose.elevation);changed()}
            addListener(object:android.animation.AnimatorListenerAdapter(){override fun onAnimationEnd(animation:android.animation.Animator){if(focusAnimation===animation){focusAnimation=null;recenterPending=true;changed()}}})
            start()
        }
    }
    fun goTo(point:Coordinate,minimumZoom:Double=4.0){cameraPose=(cameraPose.copy(longitude=point.longitude,latitude=point.latitude,zoom=max(zoom,minimumZoom).coerceIn(4.0,maxZoom)));aim(cameraPose);changed()}
    /** Height of the map covered by a sheet at its stop (pixels): framing sizes to
     * the map above it (the view shift centres it there). */
    @Volatile var bottomInset=0
    /** Over the lock screen (LockPage): the map moves, but nothing on it opens, is drawn or is painted. */
    var quiet=false
    private fun visibleHeight()=(height-bottomInset).coerceAtLeast(height/3)
    /** Height of the map a sheet covers now (pixels), following it as it moves: the
     * picture's centre of perspective is raised to the middle of the map above it
     * (MapLibre's padding), with no resize, so the map re-centres smoothly. */
    fun cover(px:Int){
        val f=if(height>0)(px.toDouble()/height).coerceIn(0.0,.7)else 0.0
        if(abs(f-CameraMath.shift)<1e-4)return
        CameraMath.shift=f;NativeBridge.viewShift(f.toFloat());labelPose=null;changed()
    }
    var onCamera:()->Unit={}
    /** The ground under the middle has loaded at another height: the view is the same, but its
     * centre (cameraPose) is now elsewhere, with nobody having moved the map. */
    internal var onSettle:()->Unit={}
    var onData:()->Unit={}
    internal var onInvalidUpload:(GpuUploadQueue.Tile)->Unit={}
    var onStatus:(String)->Unit={}
    private data class InteriorPacket(val id:GpuUploadQueue.Id,val token:Long,val data:ByteBuffer,val valid:()->Boolean)
    private val interiorPackets=java.util.concurrent.ConcurrentHashMap<GpuUploadQueue.Id,InteriorPacket>()
    internal fun offerInterior(id:GpuUploadQueue.Id,token:Long,data:ByteBuffer,valid:()->Boolean){interiorPackets[id]=InteriorPacket(id,token,data,valid);requestFrame()}
    internal fun clearInterior(id:GpuUploadQueue.Id,token:Long){interiorPackets[id]?.let{if(it.token==token)interiorPackets.remove(id,it)};gpu.post{if(handle!=0L)NativeBridge.clearInterior(handle,id.z,id.x,id.y,token);requestFrame()}}
    private val uploads=GpuUploadQueue(192)
    private data class Residency(val geometry:LongArray,val images:LongArray,
        val geometryIds:Set<GpuUploadQueue.Id> = ids(geometry),val imageIds:Set<GpuUploadQueue.Id> = ids(images),
        val geometryCoverage:ResidentCoverage.Index = ResidentCoverage.Index(geometryIds),
        val imageCoverage:ResidentCoverage.Index = ResidentCoverage.Index(imageIds)){
        fun updated(ground:LongArray,photos:LongArray):Residency {
            val sameGround=geometry.contentEquals(ground);val samePhotos=images.contentEquals(photos)
            if(sameGround&&samePhotos)return this
            val g=if(sameGround)geometryIds else ids(ground);val i=if(samePhotos)imageIds else ids(photos)
            return Residency(ground,photos,g,i,if(sameGround)geometryCoverage else ResidentCoverage.Index(g),if(samePhotos)imageCoverage else ResidentCoverage.Index(i))
        }
        companion object {
            private fun ids(rows:LongArray)=rows.mapTo(HashSet(rows.size*2)){GpuUploadQueue.Id((it ushr 44).toInt(),((it ushr 22)and 0x3fffff).toInt(),(it and 0x3fffff).toInt())}
        }
    }
    @Volatile private var residency=Residency(LongArray(0),LongArray(0))
    private val residencyBytes=ByteBuffer.allocateDirect(4096).order(ByteOrder.LITTLE_ENDIAN)
    fun isResident(id:GpuUploadQueue.Id,geometry:Boolean)=if(geometry)id in residency.geometryIds else id in residency.imageIds
    internal fun residentSourceCounts()=residency.let{it.geometry.size to it.images.size}
    private fun refreshResidency(){
        val token=generation.get();residencyBytes.rewind()
        if(NativeBridge.residency(handle,residencyBytes)){
            val g=residencyBytes.int;val i=residencyBytes.int
            val previous=residency
            val next=previous.updated(LongArray(g){residencyBytes.long},LongArray(i){residencyBytes.long})
            if(live&&generation.get()==token){
                // A real release invalidates capacity backoff immediately; a
                // retry must not sleep for hundreds of ms after room is freed.
                if(g<previous.geometry.size)uploads.wakeRetries(GpuUploadQueue.Kind.GEOMETRY)
                if(i<previous.images.size)uploads.wakeRetries(GpuUploadQueue.Kind.IMAGE)
                residency=next
            }
        }
    }
    private val queued=AtomicBoolean(false)
    private val generation=AtomicLong()
    private var presentationFailures=0
    private val safetyBytes=ByteBuffer.allocateDirect(12).order(ByteOrder.LITTLE_ENDIAN)
    private var safetyPose:CameraPose?=null
    private var safetySize=0L
    private var safetyValid=false
    // Created and used exclusively on the GPU HandlerThread's Looper.
    private val choreographer by lazy{Choreographer.getInstance()}
    private var frameTimeNanos=0L
    private var activeFrameNanos=16_666_667L
    private val vsync:Choreographer.FrameCallback=Choreographer.FrameCallback{stamp->
        // Power saving: at most 30 frames a second (a later vsync draws the frame).
        if(powerSaving&&lastDrawNanos!=0L&&stamp-lastDrawNanos<POWER_FRAME_NANOS){queued.set(true);choreographer.postFrameCallback(vsyncAgain);return@FrameCallback}
        lastDrawNanos=stamp
        frameTimeNanos=stamp
        // The display's rate, read at most once a second (Display.getRefreshRate can
        // refresh the whole display info: too much for every vsync).
        if(stamp-refreshRateRead>=1_000_000_000L){refreshRateRead=stamp
            val rate=display?.refreshRate?:0f
            if(rate.isFinite()&&rate in 20f..240f)activeFrameNanos=(1_000_000_000.0/rate).toLong()}
        drawFrame()
    }
    private val vsyncAgain:Choreographer.FrameCallback=Choreographer.FrameCallback{stamp->vsync.doFrame(stamp)}
    private var lastDrawNanos=0L
    private var refreshRateRead=Long.MIN_VALUE/2
    private val adaptiveWake=Runnable{requestFrame()}
    private val focusWake=Runnable{requestFrame()}
    private val retryWake=Runnable{requestFrame()}
    private val uploadAdmission=UploadAdmission()
    private var optionalSince=0L
    @Volatile private var renderLastMs=0L
    @Volatile private var renderMaxMs=0L
    private val clearanceBytes=ByteBuffer.allocateDirect(12).order(ByteOrder.LITTLE_ENDIAN)
    private fun drawFrame() {
        queued.set(false)
        if(!live||!active)return
        gpu.removeCallbacks(retryWake)
        if(handle==0L){recoverGpu();return}
        stylePacket?.let{if(it!==appliedStyle){if(it.resetGeometry){uploads.clearGeometry();NativeBridge.clearGeometry(handle);refreshResidency();post{onData()}};if(NativeBridge.configure(handle,it.bytes)){appliedStyle=it;safetyPose=null;labelPose=null}}}
        // Nonblocking completion polling measures real outstanding submissions.
        // Keep the newest camera; do not queue more old frames behind a busy GPU.
        val backlog=NativeBridge.gpuBacklog(handle);lastBacklog=backlog
        if(backlog>=2){requestFrame();return}
        val demand=demandPacket
        if(demand!=null&&demand!==appliedDemand&&NativeBridge.demand(handle,demand)){appliedDemand=demand;safetyPose=null}
        val moved=cameraPose!=submittedFrom
        val covered=uploadDemand?.let{(g,i)->g.isNotEmpty()&&i.isNotEmpty()&&g.all{hasResidentCoverage(it,true)}&&i.all{hasResidentCoverage(it,false)}}==true
        val nowAdmission=android.os.SystemClock.uptimeMillis()
        if(moved&&covered&&optionalSince==0L)optionalSince=nowAdmission
        val cameraFirst=moved&&covered&&nowAdmission-optionalSince<64
        var deferredOptional=false
        val stationary=!moved&&!gestureActive
        val started=System.nanoTime();val allowance=uploadAdmission.allowance(gestureActive,activeFrameNanos,(started-frameTimeNanos).coerceAtLeast(0),stationary)
        var count=0;var bytes=0;var accepted=false;var geometryChanged=false;var deviceUnavailable=false
        var geometryThisFrame=0;var imagesThisFrame=0
        while(presentationFailures==0){
            val next=uploads.peek()?:break
            if(next.kind==GpuUploadQueue.Kind.GEOMETRY){
                // A retired mode must never block imagery at the head of the
                // queue. Discard it without permanently blacklisting the tile.
                val desired=stylePacket
                if(desired!=null&&next.plane!=desired.plane){uploads.acknowledge(next,GpuUploadQueue.INVALID);continue}
                if(next.plane!=(appliedStyle?.plane==true)){deferredOptional=true;break}
            }
            val urgent=!hasResidentCoverage(next.id,next.kind!=GpuUploadQueue.Kind.IMAGE)
            // During movement a bounded minimum keeps terrain and imagery
            // refining instead of waiting for the camera to stop.
            val minimum=!stationary&&!urgent&&uploadAdmission.movementMinimum(next.kind,System.nanoTime()-started,count,bytes,next.bytes,backlog,geometryThisFrame,imagesThisFrame,System.nanoTime())
            if(cameraFirst&&!urgent&&!minimum){deferredOptional=true;break}
            // While still, the first upload of each frame always proceeds, even a
            // known over-budget one: it can only delay a refinement-only frame.
            // Never smuggle it into a zero-budget gesture or movement frame.
            if(!minimum&&!uploadAdmission.allows(next.kind,System.nanoTime()-started,count,bytes,next.bytes,allowance,backlog,urgent,stationary))break
            val tile=next
            val id=tile.id;val uploadStarted=System.nanoTime()
            val outcome=when(tile.kind){
                GpuUploadQueue.Kind.COMBINED->NativeBridge.uploadResult(handle,id.z,id.x,id.y,tile.heights,tile.rgba)
                GpuUploadQueue.Kind.GEOMETRY->if(tile.plane)NativeBridge.uploadPlaneResult(handle,id.z,id.x,id.y)else NativeBridge.uploadGeometryResult(handle,id.z,id.x,id.y,tile.heights)
                GpuUploadQueue.Kind.IMAGE->if(tile.replace)NativeBridge.replaceImageResult(handle,id.z,id.x,id.y,tile.rgba)else NativeBridge.uploadImageResult(handle,id.z,id.x,id.y,tile.rgba)
            }
            uploads.acknowledge(tile,outcome)
            val ok=outcome==GpuUploadQueue.ACCEPTED
            if(outcome==GpuUploadQueue.INVALID)post{onInvalidUpload(tile)}
            if(outcome==GpuUploadQueue.DEVICE_UNAVAILABLE){deviceUnavailable=true;break}
            uploadAdmission.uploaded(tile.kind,System.nanoTime()-uploadStarted)
            if(tile.kind==GpuUploadQueue.Kind.GEOMETRY)geometryThisFrame++ else imagesThisFrame++
            if(minimum)uploadAdmission.movementUploaded(tile.kind,System.nanoTime())
            count++;bytes+=tile.bytes;accepted=accepted||ok;geometryChanged=geometryChanged||(ok&&tile.kind!=GpuUploadQueue.Kind.IMAGE)
        }
        if(deviceUnavailable){recoverGpu();return}
        // Provisional terrain interiors are terrain uploads: same per-frame
        // allowance when still, same bounded minimum while moving.
        if(interiorPackets.isNotEmpty())for(interior in interiorPackets.values.sortedBy{it.token}){
            val now=System.nanoTime();val elapsed=now-started
            val admitted=backlog<2&&count<4&&(if(stationary)(allowance>0&&elapsed+1_000_000<=allowance||geometryThisFrame==0)
                else (!cameraFirst&&allowance>0&&elapsed+1_000_000<=allowance||uploadAdmission.movementMinimum(GpuUploadQueue.Kind.GEOMETRY,elapsed,count,bytes,interior.data.capacity(),backlog,geometryThisFrame,imagesThisFrame,now)))
            if(!admitted){deferredOptional=true;break}
            if(!interiorPackets.remove(interior.id,interior))continue
            val uploadStarted=System.nanoTime()
            if(interior.valid()&&NativeBridge.uploadInterior(handle,interior.id.z,interior.id.x,interior.id.y,interior.token,interior.data)){geometryChanged=true;accepted=true}
            uploadAdmission.uploaded(GpuUploadQueue.Kind.GEOMETRY,System.nanoTime()-uploadStarted)
            geometryThisFrame++;count++;bytes+=interior.data.capacity()
            if(!stationary)uploadAdmission.movementUploaded(GpuUploadQueue.Kind.GEOMETRY,System.nanoTime())
        }

        if(count>0)refreshResidency()
        focusCoverDirty=focusCoverDirty||accepted
        if(accepted)post{onStatus("");onData()}
        val layers=layerBatch
        if(cameraFirst&&layers!=null&&layers!==appliedLayers)deferredOptional=true
        if(layers!=null&&layers!==appliedLayers){
            prepareMapLines()
            if(deferredLayer!==layers){deferredLayer=layers;deferredLayerSince=nowAdmission}
            val atlas=layers.atlas;val old=appliedLayers?.atlas
            val changedAtlas=atlas!==old
            // Newly drawn names change a few rows of the shared atlas buffer: send
            // only those. The whole atlas goes only when it is new or resized.
            val band=if(changedAtlas&&old!=null&&atlas.rgba===old.rgba&&atlas.height==old.height)NativeLabels.changedRows(old.revision,atlas.revision)else null
            val full=changedAtlas&&band==null
            val bandBytes=if(band!=null&&band.size==2)(band[1]-band[0])*atlas.width*4 else 0
            // Lines are already in the renderer (parsed off this thread); a few
            // atlas rows are cheap, so names update during gestures too (they
            // used to wait until the map had been still for 250 ms).
            // A grown atlas (new names such as huts) used to wait until the map
            // was still: its predicted cost never fitted a gesture frame. Up to
            // 4 MiB (2048x512) goes during gestures too, and anything waits at
            // most 200 ms while moving.
            val cheap=if(full)atlas.rgba.capacity()<=4*1_048_576 else bandBytes<=1_048_576
            val predicted=if(full)250_000L+atlas.rgba.capacity().toLong()*4 else 50_000L
            val starvedIdle=!moved&&!gestureActive&&nowAdmission-deferredLayerSince>=250||nowAdmission-deferredLayerSince>=200
            val lineReady=parsedLines?.let{it.first==handle&&it.second===layers.lines}==true
            if(!cameraFirst&&lineReady&&(cheap||System.nanoTime()-started+predicted<=allowance||starvedIdle)){
                fun whole()=NativeBridge.labelAtlas(handle,atlas.width,atlas.height,atlas.rgba,atlas.metadata)
                val atlasReady=when{
                    !changedAtlas->true
                    full->whole()
                    band!!.isEmpty()->NativeBridge.labelMetadata(handle,atlas.metadata)
                    else->{val rows=atlas.rgba.duplicate().apply{position(band[0]*atlas.width*4);limit(band[1]*atlas.width*4)}.slice()
                        // Anything but "done" sends the whole atlas: never retry rows every frame.
                        if(NativeBridge.labelAtlasRows(handle,atlas.width,atlas.height,band[0],rows,atlas.metadata)==1)true else whole()}
                }
                if(atlasReady){appliedLayers=layers;deferredLayer=null;if(changedAtlas){labelPose=null;appliedPlacement=null}}
            }else deferredOptional=true
        }
        if(!cameraFirst)optionalSince=0L
        val placement=labelPlacement
        if(placement!=null&&placement.first===appliedLayers?.atlas){
            // Names along curves (Te Araroa's) are laid out again whenever the camera
            // moved, for the frame just drawn, so they follow their curve smoothly; the
            // other names keep the background placement.
            val atlas=placement.first
            if(curveAtlas!==atlas){curveAtlas=atlas;curveSet=NativeLabels.curves(atlas)}
            val curves=curveSet;val drawn=submittedPose
            if(curves!=null&&drawn!=null){
                // Laid out for this pose, size and view shift (compared field by field: no key object per frame).
                if(placement!==appliedPlacement||drawn!=curvePose||width!=curveWidth||height!=curveHeight||CameraMath.shift!=curveShift){
                    val merged=NativeLabels.withCurves(atlas,curves,placement.second,{i,o->NativeBridge.projectCurve(handle,i,o)},width,height,pixelScale.toFloat(),drawn.zoom)
                    if(NativeBridge.placeLabels(handle,merged)){appliedPlacement=placement;curvePose=drawn;curveWidth=width;curveHeight=height;curveShift=CameraMath.shift}
                }
            }else if(placement!==appliedPlacement&&NativeBridge.placeLabels(handle,placement.second))appliedPlacement=placement
        }
        val cursor=inspection
        if(cursor!==appliedInspection&&NativeBridge.inspect(handle,cursor.second?.longitude?:0.0,cursor.second?.latitude?:0.0,cursor.second!=null))appliedInspection=cursor
        val gps=gpsPoint
        if(gps!==appliedGps&&NativeBridge.location(handle,gps.second?.longitude?:0.0,gps.second?.latitude?:0.0,gps.second!=null))appliedGps=gps
        val packet=routePacket
        if(packet!=null&&packet!==appliedRoutes&&NativeBridge.routes(handle,packet))appliedRoutes=packet
        val frameWidth=width;val frameHeight=height
        NativeBridge.prepareFrame(handle,if(presentationFailures==0)(allowance-(System.nanoTime()-started)).coerceAtLeast(0)else 0,!moved&&!gestureActive)
        val acquireGeneration=generation.get()
        val acquired=NativeBridge.acquire(handle,frameWidth,frameHeight)
        if(acquired<=0){presentationFailures++;if(acquired==-6||acquired==-5&&presentationFailures>=3)recoverGpu()else requestFrame(if(acquired==-2)250 else 16);return}
        if(!live||!active||generation.get()!=acquireGeneration||width!=frameWidth||height!=frameHeight){NativeBridge.discardFrame(handle);if(live&&active)requestFrame();return}
        // Acquisition may block; latch input only after it returns. All camera,
        // clearance, picking and label bookkeeping below use this same packet.
        val latched=latestCamera.read()
        val latchedAt=System.nanoTime()
        val requested=latched.pose
        val size=(frameWidth.toLong() shl 32) or frameHeight.toLong()
        if(requested!=safetyPose||size!=safetySize||geometryChanged){
            safetyBytes.rewind();safetyValid=NativeBridge.cameraSafety(handle,frameWidth,frameHeight,requested.longitude,requested.latitude,requested.zoom+ln(pixelScale)/ln(2.0),requested.bearing,requested.pitch,requested.elevation,safetyBytes)
            safetyPose=requested;safetySize=size
        }
        safetyBytes.rewind()
        val floor=if(safetyValid)safetyBytes.float else Float.NEGATIVE_INFINITY
        val ground=if(safetyValid)safetyBytes.float else Float.NaN
        val groundZoom=if(safetyValid)safetyBytes.float.toInt() else -1
        val lift=if(floor.isFinite())max(0.0,(floor-requested.elevation).toDouble())else 0.0
        var pose=if(gestureActive){
            val held=max(gestureHeldElevation,if(floor.isFinite())floor else gestureHeldElevation)
            if(abs(held-requested.elevation)>.01f)requested.copy(elevation=held)else requested
        }else CameraMath.clearTerrain(requested,frameHeight,pixelScale,lift)
        if(!gestureActive&&pose!=requested){
            for(pass in 0 until 2){
                clearanceBytes.rewind()
                if(!NativeBridge.cameraSafety(handle,frameWidth,frameHeight,pose.longitude,pose.latitude,pose.zoom+log2(pixelScale),pose.bearing,pose.pitch,pose.elevation,clearanceBytes))break
                val nextFloor=clearanceBytes.float
                if(!nextFloor.isFinite()||nextFloor<=pose.elevation+.01f)break
                pose=CameraMath.clearTerrain(pose,frameHeight,pixelScale,(nextFloor-pose.elevation).toDouble())
            }
        }
        // Refined terrain changes the pivot, not the physical eye. No per-frame
        // frameHeight-follow animation, and no collision correction fed back at rest.
        val shouldRecenter=ground.isFinite()&&groundZoom>=0&&!gestureActive&&(geometryChanged||recenterPending)
        val corrected=pose
        if(gestureActive&&corrected!=requested)post{if(cameraPose==requested&&live&&active){
            cameraPose=corrected;applyGesture()
        }}
        val renderStarted=System.nanoTime()
        // Power saving: fewer pixels always, fewer still while moving.
        // Lower resolution while moving saves GPU work in 3D only: a flat map is cheap to draw and
        // its fine print (NZ Topo above all) would blur, so it stays at full resolution.
        val scale=if(powerSaving)(if(gestureActive)POWER_MOTION_SCALE else POWER_SCALE) else if(motionResolution&&gestureActive&&threeDNow)MOTION_SCALE else 1f
        val prepare=if(powerSaving)POWER_MOTION_SCALE else if(motionResolution)MOTION_SCALE else 1f
        if(scale!=appliedScale||prepare!=appliedPrepare){NativeBridge.renderScale(handle,scale,prepare);appliedScale=scale;appliedPrepare=prepare}
        coveragePacket?.let{c->if(c!==appliedCoverage){val b=c.second;if(NativeBridge.coverage(handle,c.first,b?.get(0)?:0.0,b?.get(1)?:0.0,b?.get(2)?:0.0,b?.get(3)?:0.0))appliedCoverage=c}}
        val shown=NativeBridge.render(handle,frameWidth,frameHeight,pose.longitude,pose.latitude,pose.zoom+ln(pixelScale)/ln(2.0),pose.zoom,pose.bearing,pose.pitch,pose.elevation,latched.revision,latched.inputNanos,latchedAt)
        NativeBridge.frameStats(handle,frameStats)
        for(i in 0 until 14)frameTimings.set(i,frameStats.getLong(i*8))
        val renderElapsed=System.nanoTime()-renderStarted
        renderLastMs=renderElapsed/1_000_000;renderMaxMs=maxOf(renderMaxMs,renderLastMs)
        uploadAdmission.rendered(renderElapsed)
        if(shown>0){presentationFailures=0
            val previous=submittedPose;submittedPose=pose;submittedFrom=requested
            // Names along curves follow the frame just drawn: once more after the camera stops.
            if(curveSet!=null&&curvePose!=pose)requestFrame()
            val rendered=pose
            if(previous!=pose&&pose!=requested)post{if(cameraPose==requested&&live&&active)onCamera()}
            val focusNow=android.os.SystemClock.elapsedRealtime()
            val sampleFocus=surfaceFocus.needsSample(pose,frameWidth,frameHeight,pixelScale,focusNow,focusCoverDirty,gestureActive)
            var centerPoint:DoubleArray?=null
            gpu.removeCallbacks(focusWake)
            if(sampleFocus||shouldRecenter){
                focusBytes.rewind()
                centerPoint=if(NativeBridge.pick(handle,frameWidth*.5,frameHeight*.5,focusBytes))DoubleArray(3){focusBytes.double}else null
                val changedFocus=surfaceFocus.update(pose,frameWidth,frameHeight,pixelScale,focusNow,centerPoint)
                focusCoverDirty=false
                if(changedFocus)post{if(cameraPose==requested&&live&&active)onCamera()}
            }else if(surfaceFocus.pending(pose,frameWidth,frameHeight,pixelScale,focusCoverDirty))gpu.postDelayed(focusWake,240)
            if(shouldRecenter){
            recenterPending=false
            val token=gestureEpoch
            val point=centerPoint
            post{if(token==gestureEpoch&&!gestureActive&&cameraPose==requested&&live&&active){
                // Sent to a place: it stays in the middle, on its own ground.
                val held=aim?.takeIf{focusAnimation==null}?.let{CameraMath.settled(requested,it.longitude,it.latitude,ground)}
                if(held!=null){if(held!=requested){cameraPose=held;onSettle();changed()};groundedPose=held;return@post}
                if(point==null)return@post
                val recentered=CameraMath.recenter(rendered,frameHeight,pixelScale,point[2])
                if(recentered!=null){cameraPose=recentered;groundedPose=recentered;onSettle();changed()}
                else if(abs(point[2]-rendered.elevation)<.001)groundedPose=requested
            }}
        }
            val count=NativeBridge.waypoints(handle,projectedBytes)
            projectedBytes.rewind();projected=projectedChanged(count)
            if(geometryChanged)labelPose=null
            val markers=rangeMarkers
            if(markers!==appliedMarkers||markers.isNotEmpty()&&(markerPose!=pose||markerSize!=size||markerShift!=CameraMath.shift||geometryChanged)){
                val positions=if(markers.isEmpty())FloatArray(0)else{
                    // Reused buffers (A and B only): no native allocation per frame.
                    val input=if(markers.size==2)markerInput.also{it.clear()}else ByteBuffer.allocateDirect(markers.size*16).order(ByteOrder.LITTLE_ENDIAN)
                    for(m in markers)input.putDouble((m.longitude+180)/360).putDouble(CameraMath.mercatorY(m.latitude))
                    input.rewind();val output=if(markers.size==2)markerOutput.also{it.clear()}else ByteBuffer.allocateDirect(markers.size*12).order(ByteOrder.LITTLE_ENDIAN)
                    val n=NativeBridge.project(handle,input,output);output.rewind();FloatArray(n*3){output.float}
                }
                appliedMarkers=markers;markerPose=pose;markerSize=size;markerShift=CameraMath.shift
                post{if(rangeMarkers===markers)onRangeMarkers(markers,positions)}
            }
            val pinsNow=pinPoints
            if(pinsNow!==appliedPins||pinsNow.isNotEmpty()&&(pinPose!=pose||pinSize!=size||pinShift!=CameraMath.shift||geometryChanged)){
                val positions=if(pinsNow.isEmpty())FloatArray(0)else{
                    // The renderer reads whole buffers: sized exactly, reused while the count holds.
                    val input=pinInput?.takeIf{it.capacity()==pinsNow.size*16}?:ByteBuffer.allocateDirect(pinsNow.size*16).order(ByteOrder.LITTLE_ENDIAN).also{pinInput=it}
                    val output=pinOutput?.takeIf{it.capacity()==pinsNow.size*12}?:ByteBuffer.allocateDirect(pinsNow.size*12).order(ByteOrder.LITTLE_ENDIAN).also{pinOutput=it}
                    input.clear();for(m in pinsNow)input.putDouble((m.longitude+180)/360).putDouble(CameraMath.mercatorY(m.latitude))
                    input.rewind();output.clear()
                    val n=NativeBridge.project(handle,input,output);output.rewind();FloatArray(n*3){output.float}
                }
                appliedPins=pinsNow;pinPose=pose;pinSize=size;pinShift=CameraMath.shift
                post{if(pinPoints===pinsNow)onPins(pinsNow,positions)}
            }
            val meNow=mePoint
            if(meNow!==appliedMe||meNow.isNotEmpty()&&(mePose!=pose||meSize!=size||meShift!=CameraMath.shift||geometryChanged)){
                val positions=if(meNow.isEmpty())FloatArray(0)else{
                    meInput.clear();for(m in meNow)meInput.putDouble((m.longitude+180)/360).putDouble(CameraMath.mercatorY(m.latitude))
                    meInput.rewind();meOutput.clear()
                    val n=NativeBridge.project(handle,meInput,meOutput);meOutput.rewind();FloatArray(n*3){meOutput.float}
                }
                appliedMe=meNow;mePose=pose;meSize=size;meShift=CameraMath.shift
                post{if(mePoint===meNow)onMe(positions)}
            }
            val dotsNow=dotPoints
            if(dotsNow!==appliedDots||dotsNow.isNotEmpty()&&(dotPose!=pose||dotSize!=size||dotShift!=CameraMath.shift||geometryChanged)){
                val positions=if(dotsNow.isEmpty())FloatArray(0)else{
                    val input=dotInput?.takeIf{it.capacity()==dotsNow.size*16}?:ByteBuffer.allocateDirect(dotsNow.size*16).order(ByteOrder.LITTLE_ENDIAN).also{dotInput=it}
                    val output=dotOutput?.takeIf{it.capacity()==dotsNow.size*12}?:ByteBuffer.allocateDirect(dotsNow.size*12).order(ByteOrder.LITTLE_ENDIAN).also{dotOutput=it}
                    input.clear();for(m in dotsNow)input.putDouble((m.longitude+180)/360).putDouble(CameraMath.mercatorY(m.latitude))
                    input.rewind();output.clear()
                    val n=NativeBridge.project(handle,input,output);output.rewind();FloatArray(n*3){output.float}
                }
                appliedDots=dotsNow;dotPose=pose;dotSize=size;dotShift=CameraMath.shift
                post{if(dotPoints===dotsNow)onDots(dotsNow,positions)}
            }
            val atlas=appliedLayers?.atlas;val now=android.os.SystemClock.uptimeMillis()
            if(atlas!=null&&atlas.labels.isNotEmpty()){
                val revision=NativeBridge.labelVisibility(handle,labelVisibilityBytes,atlas.labels.size)
                if(revision!=labelVisibilityRevision){
                    labelVisibilityRevision=revision
                    labelVisiblePrevious=labelVisible
                    labelVisible=if(revision<0)null else ByteArray(atlas.labels.size).also{labelVisibilityBytes.rewind();labelVisibilityBytes.get(it)}
                    labelPose=null
                }
            }
            if(atlas!=null&&atlas.labels.isNotEmpty()&&(labelPose!=pose||labelSize!=size)&&now-labelTime>=(if(gestureActive)100 else 33)){
                val n=NativeBridge.project(handle,atlas.points,labelProjection);labelProjection.rewind();val positions=FloatArray(n*3){labelProjection.float}
                // Behind terrain: hidden once two readings in a row agree, so names on a
                // ridge's edge do not flash on and off as the view moves.
                labelVisible?.takeIf{it.size==n}?.let{visible->val before=labelVisiblePrevious?.takeIf{it.size==n}
                    for(i in 0 until n)if(visible[i].toInt()==0&&(before==null||before[i].toInt()==0))positions[i*3+2]=0f}
                // Far beyond the view (towards the horizon when tilted): not shown.
                farLabels(atlas,pose,positions,n)
                // A name along a curve: its whole curve, as laid out each frame (not cut short by terrain or tiles).
                if(curveAtlas===atlas&&positions.size==atlas.labels.size*3)curveSet?.let{set->NativeLabels.project(atlas,set,positions){i,o->NativeBridge.projectCurve(handle,i,o)}}
                labelPose=pose;labelSize=size;labelTime=now
                post{if(live&&layerBatch?.atlas===atlas)onLayerProjection(atlas,positions)}
            }else if(atlas!=null&&atlas.labels.isNotEmpty()&&(labelPose!=pose||labelSize!=size)){
                // Placement for the final camera after a gesture, once its interval passes.
                requestFrame((if(gestureActive)100 else 33)-(now-labelTime))
            }

        }else {
            presentationFailures++
            // Stop feeding uploads while a busy GPU drains; transient failure
            // must never permanently stop presentation after an arbitrary count.
            if(shown==-6||(shown==-5&&presentationFailures>=3)||(shown==-4&&presentationFailures>=6)||shown==0&&presentationFailures>=6){
                recoverGpu()
            }else requestFrame(when(shown){-2->250L;-3->16L;else->minOf(250L,16L shl minOf(presentationFailures,4))})
        }
        gpu.removeCallbacks(adaptiveWake)
        if(shown>1)gpu.postDelayed(adaptiveWake,(shown-2).toLong())
        if(shown>0)uploads.nextDelayMillis()?.let{requestFrame(it)}
        if(deferredOptional)requestFrame(32)
    }
    private var lastRecovery=0L
    private fun registerFrameWake(){
        val token=generation.get()
        NativeBridge.frameWake(handle,Runnable{if(live&&active&&generation.get()==token)requestFrame()})
    }
    private fun recoverGpu(){
        surfaceFocus.clear()
        val now=android.os.SystemClock.uptimeMillis()
        if(now-lastRecovery<2000){requestFrame(250);return}
        lastRecovery=now
        if(!live||!active)return
        if(handle!=0L)NativeBridge.destroy(handle)
        NativeBridge.textureBackend(0) // Automatic (the choice left Advanced)
        handle=NativeBridge.create(holder.surface,width,height);appliedScale=-1f;appliedPrepare=-1f;appliedCoverage=null
        residency=Residency(LongArray(0),LongArray(0));safetyPose=null;safetyValid=false;appliedRoutes=null;appliedDemand=null;appliedLayers=null;appliedPlacement=null;appliedStyle=null;appliedInspection=null;appliedGps=null;labelPose=null
        if(handle!=0L){
            registerFrameWake()
            uploads.wakeRetries()
            val am=context.getSystemService(android.app.ActivityManager::class.java)
            NativeBridge.tileBudget(handle,if(am.isLowRamDevice)32 else(am.memoryClass/2).coerceIn(64,128));NativeBridge.overlayBudget(handle,overlayLayers(am))
            presentationFailures=0;post{onStatus("");onData()};requestFrame()
        }else{post{onStatus("GPU recovering…")};requestFrame(250)}
    }
    /** Overlay textures (1 MiB each) by device RAM: phones with 3-4 GB were
     * under memory pressure with the fixed 49 (trace: kswapd, direct reclaim). */
    private fun overlayLayers(am:android.app.ActivityManager):Int{
        val info=android.app.ActivityManager.MemoryInfo();am.getMemoryInfo(info);val gb=info.totalMem/(1L shl 30).toDouble()
        return when{am.isLowRamDevice||gb<=3.2->16;gb<=4.2->24;gb<=6.2->40;else->48}
    }
    private fun requestFrame(delay:Long=0) {
        if(delay>0){if(live&&active){
            // On the GPU thread (most calls, from the frame): no Runnable per call.
            if(android.os.Looper.myLooper()===gpu.looper){gpu.removeCallbacks(retryWake);gpu.postDelayed(retryWake,delay)}
            else gpu.post{gpu.removeCallbacks(retryWake);gpu.postDelayed(retryWake,delay)}};return}
        if(live&&active&&queued.compareAndSet(false,true))gpu.post {
            if(live&&active)choreographer.postFrameCallbackDelayed(vsync,delay)else queued.set(false)
        }
    }
    private fun cancelFrames(){queued.set(false);gpu.post{gpu.removeCallbacks(adaptiveWake);gpu.removeCallbacks(focusWake);gpu.removeCallbacks(retryWake);choreographer.removeFrameCallback(vsync);choreographer.removeFrameCallback(vsyncAgain)}}
    private fun changed(){requestFrame();onCamera()}
    init{holder.addCallback(this)}
    override fun surfaceCreated(holder:SurfaceHolder) {
        live=true;val token=generation.incrementAndGet();val surface=holder.surface
        gpu.post {
            if(!live||generation.get()!=token)return@post
            surfaceFocus.clear();focusCoverDirty=false
            NativeBridge.textureBackend(0) // Automatic
            val created=NativeBridge.create(surface,width,height)
            if(!live||generation.get()!=token){if(created!=0L)NativeBridge.destroy(created);return@post}
            handle=created;appliedScale=-1f;appliedPrepare=-1f;appliedCoverage=null;safetyPose=null;safetyValid=false;appliedRoutes=null;appliedDemand=null;appliedLayers=null;appliedPlacement=null;appliedStyle=null;appliedInspection=null;appliedGps=null;labelPose=null;presentationFailures=0
            if(handle!=0L){registerFrameWake();val am=context.getSystemService(android.app.ActivityManager::class.java);NativeBridge.tileBudget(handle,if(am.isLowRamDevice)32 else (am.memoryClass/2).coerceIn(64,128));NativeBridge.overlayBudget(handle,overlayLayers(am))}
            post{onStatus(if(created==0L)"Native GPU initialization failed"else "Loading terrain and imagery…")};requestFrame()
        }
        changed()
    }
    override fun surfaceChanged(holder:SurfaceHolder,format:Int,width:Int,height:Int){changed()}
    override fun surfaceDestroyed(holder:SurfaceHolder) {
        surfaceFocus.clear();gestureEpoch++;anchorPending=false;gestureActive=false;input.removeCallbacksAndMessages(null)
        live=false;submittedPose=null;generation.incrementAndGet();residency=Residency(LongArray(0),LongArray(0));queued.set(false)
        val done=CountDownLatch(1)
        // After close() the GPU thread has quit and drops posts: waiting then blocked
        // the main thread for 5 s on every restart (the renderer was already destroyed).
        if(!gpu.post{gpu.removeCallbacks(adaptiveWake);gpu.removeCallbacks(focusWake);gpu.removeCallbacks(retryWake);choreographer.removeFrameCallback(vsync);if(handle!=0L)NativeBridge.destroy(handle);handle=0L;done.countDown()})done.countDown()
        done.await(5,TimeUnit.SECONDS)
    }
    fun setActive(value:Boolean){
        if(!value){stopMotion();gestureEpoch++;gestureActive=false;savePose(false)}
        active=value;cancelFrames();if(value&&live)requestFrame()}
    /** Keeps the camera for the next start; [now] writes it before returning (a restart follows). */
    fun savePose(now:Boolean){
        val pose=cameraPose
        val edit=cameraPreferences.edit().putLong("lon",pose.longitude.toBits()).putLong("lat",pose.latitude.toBits()).putLong("zoom",pose.zoom.toBits()).putFloat("bearing",pose.bearing).putFloat("pitch",pose.pitch).putFloat("elevation",pose.elevation)
        if(now)edit.commit()else edit.apply()
    }
    fun textureBackend(mode:Int){context.getSharedPreferences("display",0).edit().putInt("textureBackend",mode.coerceIn(0,2)).apply();gpu.post{lastRecovery=0L;recoverGpu()}}
    fun memoryPressure(){gpu.post{
        if(handle!=0L){NativeBridge.releaseUnused(handle);refreshResidency();safetyPose=null}
    }}
    fun close() {
        lineParser.shutdownNow()
        input.removeCallbacksAndMessages(null);inputThread.quitSafely()
        stopMotion();active=false;live=false;generation.incrementAndGet();uploads.clear();queued.set(false)
        gpu.post{gpu.removeCallbacks(adaptiveWake);gpu.removeCallbacks(focusWake);gpu.removeCallbacks(retryWake);choreographer.removeFrameCallback(vsync);if(handle!=0L)NativeBridge.destroy(handle);handle=0;thread.quitSafely()}
    }
    fun updateUploadDemand(geometry:Set<GpuUploadQueue.Id>,images:Set<GpuUploadQueue.Id>){
        val next=geometry to images
        if(next==uploadDemand)return
        uploadDemand=next
        uploads.updateDemand(geometry,images)
        val buffer=ByteBuffer.allocateDirect(8+(geometry.size+images.size)*12).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(geometry.size);buffer.putInt(images.size)
        for(id in geometry.toList()+images.toList()){buffer.putInt(id.z);buffer.putInt(id.x);buffer.putInt(id.y)}
        buffer.rewind();demandPacket=buffer;requestFrame()
    }
    fun updateRankedUploadDemand(geometry:Map<GpuUploadQueue.Id,Int>,images:Map<GpuUploadQueue.Id,Int>){
        updateUploadDemand(geometry.keys,images.keys)
        // Camera-only changes can reorder a plan without changing membership.
        uploads.updateRankedDemand(geometry,images)
    }
    fun upload(z:Int,x:Int,y:Int,heights:ByteBuffer,rgba:ByteBuffer){if(uploads.offer(GpuUploadQueue.Tile(GpuUploadQueue.Id(z,x,y),heights,rgba)))requestFrame()}
    fun uploadGeometry(z:Int,x:Int,y:Int,data:ByteBuffer,plane:Boolean=false){if(uploads.offer(GpuUploadQueue.Tile(GpuUploadQueue.Id(z,x,y),data,GpuUploadQueue.EMPTY,GpuUploadQueue.Kind.GEOMETRY,plane)))requestFrame()}
    /** [replace]: written over the tile already held (a coarse NZ Topo tile changing map). */
    fun uploadImage(z:Int,x:Int,y:Int,data:ByteBuffer,replace:Boolean=false){if(uploads.offer(GpuUploadQueue.Tile(GpuUploadQueue.Id(z,x,y),GpuUploadQueue.EMPTY,data,GpuUploadQueue.Kind.IMAGE,replace=replace)))requestFrame()}
    internal fun checkMipmapContent(callback:(IntArray?)->Unit){gpu.post{
        val output=ByteBuffer.allocateDirect(108).order(ByteOrder.LITTLE_ENDIAN)
        val result=if(live&&handle!=0L&&NativeBridge.mipmapProof(handle,output))IntArray(27){output.int}else null
        post{callback(result)}
    }}
    fun pick(x:Double,y:Double,callback:(DoubleArray?)->Unit) {
        gpu.post {
            val output=ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN)
            val point=if(live&&handle!=0L&&NativeBridge.pick(handle,x,y,output))DoubleArray(3){output.double}else null
            post{callback(point)}
        }
    }
    @Volatile private var gestureActive=false
    private val displayPreferences=context.getSharedPreferences("display",0)
    /** Lower render resolution while the camera moves; full resolution when
     * still. On by default for phones with up to 4 GB of RAM (low-end GPUs). */
    /** Power saving: 30 frames a second and fewer pixels (TileLoader also stops its idle preparation). */
    private var labelVisiblePrevious:ByteArray?=null
    /** Hides names more than [FAR_LABEL_SCREENS] screens from the view's centre on the
     * ground: tilted views otherwise show names hundreds of kilometres away along the
     * horizon. Names along curves (Te Araroa's) are laid out separately. */
    private fun farLabels(atlas:NativeLabelAtlas,pose:CameraPose,positions:FloatArray,n:Int){
        val span=max(width,height)/pixelScale/(512.0*2.0.pow(pose.zoom))
        val limit=span*FAR_LABEL_SCREENS;val cx=(pose.longitude+180)/360;val cy=CameraMath.mercatorY(pose.latitude)
        val points=atlas.points.duplicate().order(ByteOrder.LITTLE_ENDIAN);points.rewind()
        for(i in 0 until min(n,atlas.labels.size)){
            if(points.remaining()<16)break
            val x=points.double;val y=points.double
            if(atlas.labels[i].label.path.isEmpty()&&hypot(x-cx,y-cy)>limit)positions[i*3+2]=0f
        }
    }
    @Volatile var powerSaving=displayPreferences.getBoolean("powerSaving",false)
        set(value){field=value;displayPreferences.edit().putBoolean("powerSaving",value).apply();requestFrame()}
    // Fixed at its default (the choice left Advanced): on for phones with 4 GB or less.
    @Volatile var motionResolution=run{
        val am=context.getSystemService(android.app.ActivityManager::class.java);val info=android.app.ActivityManager.MemoryInfo();am.getMemoryInfo(info)
        am.isLowRamDevice||info.totalMem<=(4.2*(1L shl 30)).toLong()}
        set(value){field=value;displayPreferences.edit().putBoolean("motionResolution",value).apply();requestFrame()}
    private var appliedScale=-1f;private var appliedPrepare=-1f
    /** Pending disk-cache coverage grid (null grid hides it), applied on the GPU thread. */
    @Volatile private var coveragePacket:Pair<ByteBuffer?,DoubleArray?>?=null
    private var appliedCoverage:Pair<ByteBuffer?,DoubleArray?>?=null
    internal fun coverage(grid:ByteArray?,bounds:DoubleArray?){coveragePacket=(grid?.let{ByteBuffer.allocateDirect(it.size).put(it).apply{rewind()}}) to bounds;requestFrame()}
    @Volatile private var gestureHeldElevation=3724f
    @Volatile private var recenterPending=true
    // Used by controlled fixtures and explicit initialization, never terrain-follow.
    fun centerHeight(value:Float){if(value.isFinite()&&!gestureActive){cameraPose=cameraPose.copy(elevation=value);groundedPose=cameraPose;changed()}}
    fun zoomBy(delta:Double){
        if(delta.isFinite())easeControls((zoom+delta).coerceIn(4.0,maxZoom),bearing,width*.5,height*.5*(1-CameraMath.shift))
    }
    fun dimension(threeD:Boolean){cameraPose=cameraPose.copy(pitch=if(threeD)TILT else 0f,elevation=if(threeD)cameraPose.elevation else 0f);if(threeD)aim(cameraPose);surfaceFocus.clear();changed()}
    private fun turned()=(((bearing+180f)%360f+360f)%360f)-180f
    /** The compass tapped: north up; already north, straight down; already that, tilted again
     * ([tilts]: the map has terrain to tilt to). */
    fun compass(tilts:Boolean){
        val x=width*.5;val y=height*.5*(1-CameraMath.shift)
        when{abs(turned())>1f->northUp();pitch>1f->easeControls(zoom,bearing-turned(),x,y,0f);tilts->easeControls(zoom,bearing-turned(),x,y,TILT)}
    }
    fun northUp(){
        val difference=turned()
        if(abs(difference)>.001f)easeControls(zoom,bearing-difference,width*.5,height*.5*(1-CameraMath.shift))
    }
    private var programmaticEase=false
    private var pendingEase:GestureMotion.Coast?=null
    private fun easeControls(targetZoom:Double,targetBearing:Float,x:Double,y:Double,targetPitch:Float=pitch){
        if(targetZoom==zoom&&targetBearing==bearing&&targetPitch==pitch)return
        val tilt=(targetPitch-pitch).toDouble()
        beginGesture(x,y)
        programmaticEase=true
        pendingEase=GestureMotion.Coast(300,0.0,0.0,targetZoom-zoom,(targetBearing-bearing).toDouble(),tilt)
    }
    // One terrain plane per gesture. Loading/refinement cannot change its sensitivity.
    private var gestureEpoch=0L
    private var gestureAnchor:CameraMath.Anchor?=null
    private var anchorPending=false
    private var finishGesturePending=false
    private var touchX=0.0
    private var touchY=0.0
    private var touchZoom=zoom
    private var touchBearing=bearing
    private var touchPitch=pitch
    private val motion=GestureMotion()
    private val twoFingers=TwoFingerGesture()
    private var motionAnimation:android.animation.ValueAnimator?=null
    private var pendingCoast:GestureMotion.Coast?=null
    private data class MultiRelease(val time:Long,val coast:GestureMotion.Coast,val anchor:CameraMath.Anchor,val x:Double,val y:Double,val zoom:Double,val bearing:Float,val pitch:Float)
    private var multiRelease:MultiRelease?=null
    private fun stopMotion(){focusAnimation?.let{focusAnimation=null;it.removeAllListeners();it.cancel()};multiRelease=null;programmaticEase=false;pendingEase=null;motionAnimation?.removeAllListeners();motionAnimation?.cancel();motionAnimation=null;pendingCoast=null;motion.clear()}
    private fun recordMotion(time:Long){motion.record(GestureMotion.Sample(time,touchX/pixelScale,touchY/pixelScale,touchZoom,touchBearing.toDouble(),touchPitch.toDouble()))}
    private fun startCoast(coast:GestureMotion.Coast,inertia:Boolean=true){
        val x=touchX;val y=touchY;val z=touchZoom;val b=touchBearing;val p=touchPitch
        motionAnimation=android.animation.ValueAnimator.ofFloat(0f,1f).apply{
            duration=coast.duration
            interpolator=if(inertia)android.view.animation.PathInterpolator(0f,0f,.3f,1f)else android.view.animation.PathInterpolator(.25f,.1f,.25f,1f)
            addUpdateListener{val t=(it.animatedValue as Float).toDouble()
                touchX=x+coast.x*pixelScale*t;touchY=y+coast.y*pixelScale*t
                touchZoom=(z+coast.zoom*t).coerceIn(4.0,maxZoom);touchBearing=b+(coast.bearing*t).toFloat();touchPitch=(p+(coast.pitch*t).toFloat()).coerceIn(0f,85f)
                applyGesture()
            }
            addListener(object:android.animation.AnimatorListenerAdapter(){override fun onAnimationEnd(animation:android.animation.Animator){motionAnimation=null;programmaticEase=false;endGesture()}})
            start()
        }
    }
    private var multiTouch=false
    private var tilting=false
    private fun beginGesture(x:Double,y:Double,time:Long=android.os.SystemClock.uptimeMillis(),keepHold:Boolean=false){
        stopMotion();gestureActive=true;aim=null
        if(submittedFrom==cameraPose)submittedPose?.let{cameraPose=it}
        finishGesturePending=false
        val token=++gestureEpoch;touchX=x;touchY=y;touchZoom=zoom;touchBearing=bearing;touchPitch=pitch
        val pose=cameraPose
        if(!keepHold)gestureHeldElevation=pose.elevation
        gestureAnchor=CameraMath.anchor(pose,width,height,pixelScale,x,y)
        anchorPending=true
        recordMotion(time)
        input.removeCallbacksAndMessages(null)
        val sceneHandle=handle;val sceneWidth=width;val sceneHeight=height;val sceneScale=pixelScale;val sceneStyle=stylePacket;val sceneThreeD=sceneStyle?.bytes?.getInt(20)!=0;val sceneRelief=sceneStyle?.bytes?.getFloat(12)?:1f
        input.post{
            val output=ByteBuffer.allocateDirect(24).order(ByteOrder.LITTLE_ENDIAN)
            val hit=if(live&&active&&sceneHandle!=0L&&NativeBridge.pickSnapshot(sceneHandle,x,y,sceneWidth,sceneHeight,pose.longitude,pose.latitude,pose.zoom+ln(sceneScale)/ln(2.0),pose.bearing,pose.pitch,pose.elevation,sceneThreeD,sceneRelief,output))DoubleArray(3){output.double}else null
            post{
                if(token!=gestureEpoch||!gestureActive||!live||!active)return@post
                anchorPending=false
                if(sceneHandle==handle&&hit!=null){
                    val real=CameraMath.anchor(pose,width,height,pixelScale,x,y,hit[2])
                    if(real!=null)gestureAnchor=real
                }
                applyGesture()
                val ease=pendingEase;pendingEase=null
                if(ease!=null)startCoast(ease,false)else if(finishGesturePending)endGesture()
            }
        }
    }
    private fun applyGesture(){
        if(anchorPending)return
        val pose=cameraPose.copy(zoom=touchZoom,bearing=touchBearing,pitch=touchPitch)
        val next=gestureAnchor?.let{CameraMath.anchored(pose,it,width,height,pixelScale,touchX,touchY)}?:return
        if(next!=cameraPose){cameraPose=next;changed()}
    }
    private fun endGesture(){
        if(programmaticEase)return
        if(anchorPending){finishGesturePending=true;return}
        finishGesturePending=false
        val coast=pendingCoast;pendingCoast=null
        if(coast!=null){startCoast(coast);return}
        gestureActive=false;gestureEpoch++;anchorPending=false;gestureAnchor=null
        recenterPending=true;requestFrame();onCamera()
    }
    private var draggingWaypoint=false
    private var dragStartX=0.0;private var dragStartY=0.0;private var dragMoved=false
    private var dragEpoch=0L
    private var dragBusy=false
    private var dragTarget:Triple<Double,Double,Boolean>?=null
    private fun dragPick(x:Double,y:Double,finish:Boolean){
        dragTarget=Triple(x,y,finish);drainDrag()
    }
    private fun drainDrag(){
        if(dragBusy)return
        val target=dragTarget?:return;dragTarget=null;dragBusy=true;val token=dragEpoch
        pick(target.first,target.second){hit->
            dragBusy=false
            if(token==dragEpoch&&draggingWaypoint){
                if(hit!=null)onWaypointDrag?.invoke(Coordinate(hit[0],hit[1]))
                if(target.third&&dragTarget==null){draggingWaypoint=false;onWaypointDragEnd?.invoke(true)}else drainDrag()
            }
        }
    }
    private val gestures=GestureDetector(context,object:GestureDetector.SimpleOnGestureListener(){
        override fun onDown(e:MotionEvent)=true
        override fun onSingleTapUp(e:MotionEvent):Boolean {if(pressFired||quiet)return true;if(routeEditing)onMapTap?.invoke(e.x.toDouble(),e.y.toDouble(),nearestWaypoint(e.x.toDouble(),e.y.toDouble()));return true}
        override fun onSingleTapConfirmed(e:MotionEvent):Boolean {if(pressFired||quiet)return true;if(!routeEditing)onMapTap?.invoke(e.x.toDouble(),e.y.toDouble(),nearestWaypoint(e.x.toDouble(),e.y.toDouble()));return true}
        override fun onDoubleTap(e:MotionEvent):Boolean{if(!routeEditing||quiet)easeControls((zoom+1).coerceIn(4.0,maxZoom),bearing,e.x.toDouble(),e.y.toDouble());return true}
        override fun onDoubleTapEvent(e:MotionEvent):Boolean {if(!quiet&&routeEditing&&e.actionMasked==MotionEvent.ACTION_UP)onMapTap?.invoke(e.x.toDouble(),e.y.toDouble(),nearestWaypoint(e.x.toDouble(),e.y.toDouble()));return true}
        override fun onScroll(a:MotionEvent?,b:MotionEvent,dx:Float,dy:Float):Boolean {
            if(b.pointerCount==1&&!multiTouch){multiRelease=null;touchX=b.x.toDouble();touchY=b.y.toDouble();applyGesture();recordMotion(b.eventTime)}
            return true
        }
    }).apply{setIsLongpressEnabled(false)}
    /** Press and hold (the point card): a still finger for [LONG_PRESS_MS], longer than the
     * system's long press so a slow tap or a pause before panning does not open it. */
    private var pressArmed=false;private var pressFired=false;private var pressX=0f;private var pressY=0f
    private val pressRun=Runnable{
        if(!pressArmed)return@Runnable
        pressArmed=false
        if(routeEditing||paintTouch!=null||painting||multiTouch)return@Runnable
        val action=onLongPress?:return@Runnable
        pressFired=true
        performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
        action(pressX.toDouble(),pressY.toDouble())
    }
    private fun disarmPress(){if(pressArmed){pressArmed=false;removeCallbacks(pressRun)}}
    private fun trackPress(event:MotionEvent){
        when(event.actionMasked){
            MotionEvent.ACTION_DOWN->{pressFired=false;disarmPress();if(onLongPress!=null&&paintTouch==null&&!routeEditing){pressArmed=true;pressX=event.x;pressY=event.y;postDelayed(pressRun,LONG_PRESS_MS)}}
            MotionEvent.ACTION_MOVE->if(pressArmed&&hypot(event.x-pressX,event.y-pressY)>touchSlop)disarmPress()
            else->disarmPress()
        }
    }
    private fun focusOf(event:MotionEvent,skip:Int=-1):Pair<Double,Double>{
        var x=0.0;var y=0.0;var count=0
        for(i in 0 until event.pointerCount)if(i!=skip){x+=event.getX(i);y+=event.getY(i);count++}
        return x/count to y/count
    }
    /** While set, the map moves as usual and pressing and holding (then
     * dragging) paints: called with [PAINT_START], [PAINT_MOVE], [PAINT_END]
     * or [PAINT_CANCEL] and the touch position in pixels. A second finger
     * ends the stroke and moves the map. */
    internal var paintTouch:((Int,Float,Float)->Unit)?=null
    private var painting=false
    private var holdArmed=false;private var holdX=0f;private var holdY=0f;private var holdLastX=0f;private var holdLastY=0f
    private val touchSlop=android.view.ViewConfiguration.get(context).scaledTouchSlop
    private val holdStart=Runnable{
        val paint=paintTouch
        if(!holdArmed||paint==null)return@Runnable
        holdArmed=false;painting=true
        // End the map gesture the hold began, then paint from here.
        val now=android.os.SystemClock.uptimeMillis()
        val cancel=MotionEvent.obtain(now,now,MotionEvent.ACTION_CANCEL,holdLastX,holdLastY,0)
        try{mapTouch(cancel)}finally{cancel.recycle()}
        parent?.requestDisallowInterceptTouchEvent(true)
        performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
        paint(PAINT_START,holdLastX,holdLastY)
    }
    private fun disarmHold(){if(holdArmed){holdArmed=false;removeCallbacks(holdStart)}}
    override fun onTouchEvent(event:MotionEvent):Boolean {
        if(!quiet)trackPress(event)
        val paint=if(quiet)null else paintTouch
        if(paint!=null||painting||holdArmed){
            when(event.actionMasked){
                MotionEvent.ACTION_DOWN->if(paint!=null){holdArmed=true;holdX=event.x;holdY=event.y;holdLastX=event.x;holdLastY=event.y;removeCallbacks(holdStart);postDelayed(holdStart,HOLD_TO_PAINT_MS)}
                MotionEvent.ACTION_MOVE->{
                    if(painting){
                        if(paint!=null){for(h in 0 until event.historySize)paint(PAINT_MOVE,event.getHistoricalX(0,h),event.getHistoricalY(0,h));paint(PAINT_MOVE,event.x,event.y)}
                        return true
                    }
                    holdLastX=event.x;holdLastY=event.y
                    if(holdArmed&&hypot(event.x-holdX,event.y-holdY)>touchSlop)disarmHold()
                }
                MotionEvent.ACTION_POINTER_DOWN->{
                    disarmHold()
                    if(painting){
                        // A second finger: keep the stroke, then move the map as if
                        // the first finger had only just gone down.
                        painting=false;paint?.invoke(PAINT_END,event.getX(0),event.getY(0))
                        val down=MotionEvent.obtain(event.downTime,event.eventTime,MotionEvent.ACTION_DOWN,event.getX(0),event.getY(0),0)
                        try{mapTouch(down)}finally{down.recycle()}
                        return mapTouch(event)
                    }
                }
                MotionEvent.ACTION_UP->{disarmHold();if(painting){painting=false;paint?.invoke(PAINT_END,event.x,event.y);parent?.requestDisallowInterceptTouchEvent(false);return true}}
                MotionEvent.ACTION_CANCEL->{disarmHold();if(painting){painting=false;paint?.invoke(PAINT_CANCEL,event.x,event.y);parent?.requestDisallowInterceptTouchEvent(false);return true}}
            }
        }
        return mapTouch(event)
    }
    private fun mapTouch(event:MotionEvent):Boolean {
        if(event.actionMasked==MotionEvent.ACTION_DOWN&&routeEditing&&!quiet){
            val index=nearestWaypoint(event.x.toDouble(),event.y.toDouble())
            if(index>=0&&onWaypointDragStart?.invoke(index)==true){
                stopMotion();parent?.requestDisallowInterceptTouchEvent(true);dragEpoch++;dragTarget=null;draggingWaypoint=true;dragMoved=false;dragStartX=event.x.toDouble();dragStartY=event.y.toDouble()
                return true
            }
        }
        if(draggingWaypoint){
            if(event.actionMasked==MotionEvent.ACTION_CANCEL||event.pointerCount>1){dragEpoch++;draggingWaypoint=false;dragTarget=null;onWaypointDragEnd?.invoke(false)}
            else {
                dragMoved=dragMoved||hypot(event.x-dragStartX,event.y-dragStartY)>=3*pixelScale
                if(event.actionMasked==MotionEvent.ACTION_UP&&!dragMoved){dragEpoch++;draggingWaypoint=false;onWaypointDragEnd?.invoke(true)}
                else if(dragMoved&&(event.actionMasked==MotionEvent.ACTION_MOVE||event.actionMasked==MotionEvent.ACTION_UP))dragPick(event.x.toDouble(),event.y.toDouble(),event.actionMasked==MotionEvent.ACTION_UP)
                return true
            }
        }
        when(event.actionMasked){
            MotionEvent.ACTION_DOWN->{parent?.requestDisallowInterceptTouchEvent(true);multiTouch=false;beginGesture(event.x.toDouble(),event.y.toDouble(),event.eventTime)}
            MotionEvent.ACTION_POINTER_DOWN->{
                multiTouch=true;tilting=false
                val f=focusOf(event);beginGesture(f.first,f.second,event.eventTime,true)
                twoFingers.start(event.getX(0)/pixelScale,event.getY(0)/pixelScale,event.getX(1)/pixelScale,event.getY(1)/pixelScale)
            }
            MotionEvent.ACTION_MOVE->if(event.pointerCount==2){
                val f=focusOf(event)
                val delta=twoFingers.move(event.getX(0)/pixelScale,event.getY(0)/pixelScale,event.getX(1)/pixelScale,event.getY(1)/pixelScale,event.eventTime)
                if(delta.tilting&&!tilting){
                    // MapLibre touchPitch excludes pan/zoom/rotate and pivots about
                    // the map centre, not the arbitrary finger centroid.
                    tilting=true;gestureEpoch++;anchorPending=false;motion.clear()
                    touchX=width*.5;touchY=height*.5*(1-CameraMath.shift)
                    gestureAnchor=CameraMath.Anchor((longitude+180)/360,CameraMath.mercatorY(latitude),centerElevation.toDouble())
                    recordMotion(event.eventTime)
                }
                touchZoom=(touchZoom+delta.zoom).coerceIn(4.0,maxZoom)
                touchBearing+=delta.bearing.toFloat();touchPitch=(touchPitch+delta.pitch.toFloat()).coerceIn(0f,85f)
                if(!delta.tilting){touchX=f.first;touchY=f.second}
                applyGesture();recordMotion(event.eventTime)
            }
            MotionEvent.ACTION_POINTER_UP->{
                val coast=motion.finish(event.eventTime)
                val continuation=if(event.pointerCount==2&&coast!=null)gestureAnchor?.let{MultiRelease(event.eventTime,coast,it,touchX,touchY,touchZoom,touchBearing,touchPitch)}else null
                val f=focusOf(event,event.actionIndex);multiTouch=event.pointerCount-1>1;beginGesture(f.first,f.second,event.eventTime,true)
                multiRelease=continuation
            }
        }
        gestures.onTouchEvent(event)
        if(event.actionMasked==MotionEvent.ACTION_UP||event.actionMasked==MotionEvent.ACTION_CANCEL){
            if(event.actionMasked==MotionEvent.ACTION_CANCEL){gestureEpoch++;anchorPending=false;motion.clear();pendingCoast=null}
            else if(!programmaticEase){
                val continuation=multiRelease;multiRelease=null
                if(continuation!=null&&event.eventTime-continuation.time<=60){
                    gestureEpoch++;anchorPending=false;gestureAnchor=continuation.anchor
                    touchX=continuation.x;touchY=continuation.y;touchZoom=continuation.zoom;touchBearing=continuation.bearing;touchPitch=continuation.pitch
                    pendingCoast=continuation.coast
                }else pendingCoast=motion.finish(event.eventTime)
            }
            endGesture();parent?.requestDisallowInterceptTouchEvent(false)}
        return true
    }
    internal companion object{const val PAINT_START=0;const val PAINT_MOVE=1;const val PAINT_END=2;const val PAINT_CANCEL=3
        /** Press and hold this long (without moving) to start painting. */
        const val HOLD_TO_PAINT_MS=280L
        const val LONG_PRESS_MS=800L}
}
