package nz.ridgeline.nativeapp
import org.junit.Test
import org.junit.Assert.*
import kotlin.math.*

class CaptureFlightTest {
 private val keys=CaptureFlight.parse("170.10,-43.60,13.0,350,70,2000;170.12,-43.58,13.5,10,74,3000;170.16,-43.55,13.2,40,68,3400")
 private val flight=CaptureFlight(keys,10.0)
 @Test fun startsAndEndsOnItsKeyframes(){
  val a=flight.at(0.0);val b=flight.at(10_000.0)
  assertEquals(170.10,a.longitude,1e-9);assertEquals(-43.60,a.latitude,1e-9);assertEquals(350f-360f,a.bearing,1e-3f)
  assertEquals(170.16,b.longitude,1e-9);assertEquals(-43.55,b.latitude,1e-9);assertEquals(40f,b.bearing,1e-3f)
  // Held outside the flight.
  assertEquals(b,flight.at(20_000.0))
 }
 @Test fun passesThroughTheMiddleKeyframeHalfwayThrough(){
  val m=flight.at(5_000.0)
  assertEquals(170.12,m.longitude,1e-9);assertEquals(-43.58,m.latitude,1e-9);assertEquals(13.5,m.zoom,1e-9);assertEquals(3000f,m.elevation,1e-3f)
 }
 @Test fun easesInAndOutWithoutJumps(){
  // Progress: monotonic, continuous, slow at both ends, constant in the middle.
  var last=0.0
  for(i in 1..1000){val p=flight.progress(i/1000.0);assertTrue(p>=last);assertTrue(p-last<.0021);last=p}
  assertEquals(1.0,last,1e-12)
  assertTrue(flight.progress(.01)<.001)
  assertEquals(flight.progress(.5)-flight.progress(.4),flight.progress(.6)-flight.progress(.5),1e-12)
  // Frame to frame at 60 fps, the camera never jumps: no step is much larger than the step before.
  var prev=flight.at(0.0);var lastStep=0.0
  for(i in 1..600){val p=flight.at(i*1000.0/60);val step=hypot(p.longitude-prev.longitude,p.latitude-prev.latitude)
   if(lastStep>1e-7)assertTrue("frame $i",step<lastStep*1.2+1e-6);lastStep=step;prev=p}
 }
 @Test fun turnsTheShortWayRound(){
  // 350° to 10° turns through north (20°), never back through south.
  for(i in 0..100){val b=flight.at(i*50.0).bearing;assertTrue("$b",b>=-15f&&b<=45f)}
 }
 @Test fun theSameTimeGivesTheSamePose(){
  assertEquals(flight.at(3333.0),CaptureFlight(keys,10.0).at(3333.0))
 }
 @Test fun keyframesRoundTripAndBadOnesAreRefused(){
  val p=CameraPose(170.141800,-43.595000,13.9,24f,76f,3700f)
  assertEquals(p,CaptureFlight.parse(CaptureFlight.describe(p)).single())
  assertThrows(IllegalArgumentException::class.java){CaptureFlight.parse("151.2,-33.9,12,0,60,0")}
  assertThrows(IllegalArgumentException::class.java){CaptureFlight.parse("170.1,-43.6,12,0,60")}
  assertThrows(IllegalArgumentException::class.java){CaptureFlight(keys.take(1),10.0)}
 }
 @Test fun everyPresetParses(){
  for((name,preset) in CaptureFlight.PRESETS){val f=CaptureFlight(CaptureFlight.parse(preset.first),preset.second)
   assertTrue(name,f.keys.size>=2);for(i in 0..100){val p=f.at(i*f.millis/100.0);assertTrue(name,p.pitch in 0f..85f&&p.zoom in 4.0..19.0)}}
 }
}
