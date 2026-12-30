package nz.ridgeline.nativeapp
import org.junit.Test
import org.junit.Assert.*
class CameraMathTest {
 @Test fun levelCameraAndRotatedCameraUseCorrectScreenAxes(){
  val p=CameraMath.offset(320,640,0f,0f,180.0,300.0)!!;assertEquals(20.0,p.first,1e-9);assertEquals(20.0,p.second,1e-9)
  val q=CameraMath.offset(320,640,90f,0f,180.0,300.0)!!;assertEquals(20.0,q.first,1e-9);assertEquals(-20.0,q.second,1e-9)
 }
 @Test fun pitchedCameraCenterStaysAtOriginAndHorizonIsNotAnInfinitePan(){
  for(pitch in listOf(0f,45f,58f,80f)){val p=CameraMath.offset(320,640,-24f,pitch,160.0,320.0)!!;assertEquals(0.0,p.first,1e-8);assertEquals(0.0,p.second,1e-8)}
  assertNull(CameraMath.offset(320,640,0f,85f,160.0,0.0))
 }
 @Test fun dragMovesTheCameraOppositeTheFingerAndKeepsTheGrabbedTerrain(){
  for(bearing in listOf(0f,-24f,90f,175f))for(pitch in listOf(0f,45f,58f,75f))for(scale in listOf(1.0,3.0)){
   val pose=CameraPose(bearing=bearing,pitch=pitch)
   val width=(320*scale).toInt();val height=(640*scale).toInt()
   val anchor=CameraMath.anchor(pose,width,height,scale,150*scale,350*scale,pose.elevation+200.0)!!
   val moved=CameraMath.anchored(pose,anchor,width,height,scale,195*scale,400*scale)!!
   val after=CameraMath.anchor(moved,width,height,scale,195*scale,400*scale,anchor.elevation)!!
   assertEquals(anchor.mx,after.mx,1e-11);assertEquals(anchor.my,after.my,1e-11)
   if(bearing==0f){assertTrue(moved.longitude<pose.longitude);assertTrue(moved.latitude>pose.latitude)}
   val pinch=moved.copy(zoom=moved.zoom+.7,bearing=bearing+12,pitch=pitch.coerceAtMost(65f))
   val zoomed=CameraMath.anchored(pinch,anchor,width,height,scale,180*scale,370*scale)!!
   val projected=CameraMath.anchor(zoomed,width,height,scale,180*scale,370*scale,anchor.elevation)!!
   assertEquals(anchor.mx,projected.mx,1e-11);assertEquals(anchor.my,projected.my,1e-11)
  }
 }
 @Test fun changingGroundPivotRetainsPhysicalEyeAndPitch(){
  for(pitch in listOf(0f,45f,58f,80f)){
   val pose=CameraPose(zoom=15.0,pitch=pitch,elevation=3000f)
   val before=CameraMath.eye(pose,1280,2.0)
   val afterPose=CameraMath.recenter(pose,1280,2.0,2900.0)!!
   val after=CameraMath.eye(afterPose,1280,2.0)
   assertEquals(before.mx,after.mx,1e-10);assertEquals(before.my,after.my,1e-10)
   assertEquals(before.altitude,after.altitude,.001);assertEquals(pose.pitch,afterPose.pitch,0f)
  }
 }
 @Test fun tiltAboutMapCenterDoesNotPanWithFingerCentroid(){
  val pose=CameraPose();val anchor=CameraMath.anchor(pose,320,640,1.0,160.0,320.0)!!
  val tilted=CameraMath.anchored(pose.copy(pitch=70f),anchor,320,640,1.0,160.0,320.0)!!
  assertEquals(pose.longitude,tilted.longitude,1e-10);assertEquals(pose.latitude,tilted.latitude,1e-10)
 }
    @Test fun aRaisedCentreOfPerspectiveMovesThePictureUpOnly(){
        try{
            val plain=CameraMath.offset(400,800,20f,50f,130.0,500.0)!!
            CameraMath.shift=.5
            // The camera's centre now appears a quarter of the height higher.
            val centre=CameraMath.offset(400,800,20f,50f,200.0,200.0)!!
            assertEquals(0.0,centre.first,1e-9);assertEquals(0.0,centre.second,1e-9)
            // Any point: the ground under it is what was 200 px lower before.
            val moved=CameraMath.offset(400,800,20f,50f,130.0,300.0)!!
            assertEquals(plain.first,moved.first,1e-9);assertEquals(plain.second,moved.second,1e-9)
        }finally{CameraMath.shift=0.0}
    }
    @Test fun aPlaceTheMapWasSentToStaysInTheMiddleAsItsGroundLoads(){
        val hut=CameraPose(longitude=170.0,latitude=-43.7,zoom=15.0,pitch=45f,elevation=0f)
        val held=CameraMath.settled(hut,170.0,-43.7,1811f)!!
        assertEquals(hut.copy(elevation=1811f),held)
        assertSame(held,CameraMath.settled(held,170.0,-43.7,1811f))
        // Moved since, or no ground yet: left alone.
        assertNull(CameraMath.settled(hut.copy(longitude=170.001),170.0,-43.7,1811f))
        assertNull(CameraMath.settled(hut,170.0,-43.7,Float.NaN))
    }
    @Test fun howFarATappedHutIsFromTheMiddle(){
        val pose=CameraPose(longitude=170.0,latitude=-43.7,zoom=14.0,pitch=45f,elevation=900f)
        assertEquals(0.0,CameraMath.apart(pose,170.0,-43.7),1e-9)
        // 100 dp east, then 100 dp north, at this zoom.
        val world=512*Math.pow(2.0,14.0)
        assertEquals(100.0,CameraMath.apart(pose,170.0+100/world*360,-43.7),1e-6)
        assertEquals(100.0,CameraMath.apart(pose,170.0,CameraMath.latitude(CameraMath.mercatorY(-43.7)-100/world)),1e-6)
        assertTrue(CameraMath.apart(pose,170.0+8/world*360,-43.7)<CameraMath.CENTRED)
    }
}
