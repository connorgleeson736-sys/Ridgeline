package nz.ridgeline.nativeapp
import android.view.Surface
import java.nio.ByteBuffer
object NativeBridge {
 init {System.loadLibrary("ridgeline_renderer")}
 @JvmStatic external fun discardFrame(handle:Long)
 @JvmStatic external fun renderScale(handle:Long,scale:Float,prepare:Float)
 /** The centre of perspective raised by [fraction] of the view's height (a sheet over the map). */
 @JvmStatic external fun viewShift(fraction:Float)
 /** Disk-cache coverage grid (256x256 RGBA) over Mercator bounds; null hides it. */
 @JvmStatic external fun coverage(handle:Long,rgba:ByteBuffer?,west:Double,north:Double,east:Double,south:Double):Boolean
 @JvmStatic external fun acquire(handle:Long,width:Int,height:Int):Int
 @JvmStatic external fun prepareFrame(handle:Long,remainingNanos:Long,idle:Boolean)
 @JvmStatic external fun frameStats(handle:Long,output:ByteBuffer)
 @JvmStatic external fun frameWake(handle:Long,callback:Runnable)
 @JvmStatic external fun create(surface:Surface,width:Int,height:Int):Long
 @JvmStatic external fun terrainProfile(data:ByteBuffer):Boolean
 @JvmStatic external fun uploadGeometry(handle:Long,z:Int,x:Int,y:Int,data:ByteBuffer):Boolean
 @JvmStatic external fun uploadImage(handle:Long,z:Int,x:Int,y:Int,data:ByteBuffer):Boolean
 @JvmStatic external fun uploadInterior(handle:Long,z:Int,x:Int,y:Int,token:Long,data:ByteBuffer):Boolean
 @JvmStatic external fun clearInterior(handle:Long,z:Int,x:Int,y:Int,token:Long)
 @JvmStatic external fun uploadPlaneResult(handle:Long,z:Int,x:Int,y:Int):Int
 @JvmStatic external fun uploadGeometryResult(handle:Long,z:Int,x:Int,y:Int,data:ByteBuffer):Int
 @JvmStatic external fun uploadImageResult(handle:Long,z:Int,x:Int,y:Int,data:ByteBuffer):Int
 /** Writes new pixels over an image tile already held (a coarse NZ Topo tile changing map), else uploads it. */
 @JvmStatic external fun replaceImageResult(handle:Long,z:Int,x:Int,y:Int,data:ByteBuffer):Int
 @JvmStatic external fun uploadResult(handle:Long,z:Int,x:Int,y:Int,heights:ByteBuffer,rgba:ByteBuffer):Int
 @JvmStatic external fun demand(handle:Long,input:ByteBuffer):Boolean
 @JvmStatic external fun residency(handle:Long,output:ByteBuffer):Boolean
 @JvmStatic external fun cameraSafety(handle:Long,width:Int,height:Int,longitude:Double,latitude:Double,zoom:Double,bearing:Float,pitch:Float,elevation:Float,output:ByteBuffer):Boolean
 @JvmStatic external fun pickSnapshot(handle:Long,x:Double,y:Double,width:Int,height:Int,longitude:Double,latitude:Double,zoom:Double,bearing:Float,pitch:Float,elevation:Float,threeD:Boolean,relief:Float,output:ByteBuffer):Boolean
 @JvmStatic external fun pick(handle:Long,x:Double,y:Double,output:ByteBuffer):Boolean
 @JvmStatic external fun mipmapProof(handle:Long,output:ByteBuffer):Boolean
 @JvmStatic external fun routes(handle:Long,input:ByteBuffer):Boolean
 @JvmStatic external fun waypoints(handle:Long,output:ByteBuffer):Int
 @JvmStatic external fun location(handle:Long,longitude:Double,latitude:Double,enabled:Boolean):Boolean
 @JvmStatic external fun inspect(handle:Long,longitude:Double,latitude:Double,enabled:Boolean):Boolean
 /** 1 applied, 2 a referenced group is gone (re-send every body), 0 rejected. */
 @JvmStatic external fun cartography(handle:Long,input:ByteBuffer):Int
 @JvmStatic external fun project(handle:Long,input:ByteBuffer,output:ByteBuffer):Int
 /** As [project], for a curve's points in order: points without terrain yet take heights between their neighbours'. */
 @JvmStatic external fun projectCurve(handle:Long,input:ByteBuffer,output:ByteBuffer):Int
 @JvmStatic external fun labelVisibility(handle:Long,output:ByteBuffer,count:Int):Long
 @JvmStatic external fun labelMetadata(handle:Long,metadata:ByteBuffer):Boolean
 @JvmStatic external fun labelAtlas(handle:Long,width:Int,height:Int,rgba:ByteBuffer,metadata:ByteBuffer):Boolean
 /** Rows y0.. of an atlas the renderer already holds at this size: 1 done, 2 send the whole atlas, 0 invalid. */
 @JvmStatic external fun labelAtlasRows(handle:Long,width:Int,height:Int,y0:Int,rows:ByteBuffer,metadata:ByteBuffer):Int
 @JvmStatic external fun placeLabels(handle:Long,input:ByteBuffer):Boolean
 @JvmStatic external fun configure(handle:Long,input:ByteBuffer):Boolean
 @JvmStatic external fun clearGeometry(handle:Long)
 @JvmStatic external fun clearImages(handle:Long)
 @JvmStatic external fun stats(output:ByteBuffer):Int
 @JvmStatic external fun plan(width:Int,height:Int,longitude:Double,latitude:Double,zoom:Double,bearing:Float,pitch:Float,elevation:Float,budget:Int,target:Double,maxZoom:Int,margin:Double,output:ByteBuffer):Int
 @JvmStatic external fun planFocused(width:Int,height:Int,longitude:Double,latitude:Double,zoom:Double,bearing:Float,pitch:Float,elevation:Float,budget:Int,target:Double,maxZoom:Int,margin:Double,focusLongitude:Double,focusLatitude:Double,focusRange:Double,output:ByteBuffer):Int
 @JvmStatic external fun releaseUnused(handle:Long)
 @JvmStatic external fun gpuBacklog(handle:Long):Int
 /** Uncaptured GPU errors since launch (recorded, no longer fatal). */
 @JvmStatic external fun gpuErrors():Long
 @JvmStatic external fun textureBackend(mode:Int)
 @JvmStatic external fun tileBudget(handle:Long,tiles:Int)
 @JvmStatic external fun overlayBudget(handle:Long,layers:Int)
 @JvmStatic external fun destroy(handle:Long)
 @JvmStatic external fun render(handle:Long,width:Int,height:Int,longitude:Double,latitude:Double,zoom:Double,logicalZoom:Double,bearing:Float,pitch:Float,elevation:Float,cameraRevision:Long,cameraInputNanos:Long,cameraLatchNanos:Long):Int
 @JvmStatic external fun upload(handle:Long,z:Int,x:Int,y:Int,heights:ByteBuffer,rgba:ByteBuffer):Boolean
}
