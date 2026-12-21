package nz.ridgeline.nativeapp
import org.junit.Assert.*
import org.junit.Test
class GpxCodecTest {
 private val points=listOf(Coordinate(170.14219572,-43.5955671),Coordinate(170.15,-43.59))
 @Test fun fullPrecisionUnicodeNameRoundTrip(){val name="Aoraki & <Tititea> ‘route’";val result=GpxCodec.decode(GpxCodec.encode(name,points),"ignored.gpx");assertEquals(name,result.name);assertEquals(points,result.points)}
 @Test fun rejectsOversizeInvalidAndForeignCoordinates(){
  fun reject(body:String)=assertThrows(IllegalArgumentException::class.java){GpxCodec.decode(body.toByteArray(),"route.gpx")}
  reject("<gpx><trk><trkseg/><trkseg/></trk></gpx>");reject("<gpx><rte/><rte/></gpx>")
  reject("<gpx><trkpt lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
  reject("<gpx><trkpt lon='NaN' lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
  reject("<gpx><trkpt lon='160' lat='-43'/><trkpt lon='170' lat='-43'/></gpx>")
  reject("<!DOCTYPE gpx [<!ENTITY e SYSTEM 'file:///nonexistent'>]><gpx>&e;</gpx>")
  assertThrows(IllegalArgumentException::class.java){GpxCodec.decode(ByteArray(25*1024*1024+1),"big.gpx")}
 }
 @Test fun joinsSegmentsAndTracksInOrder(){
  fun p(i:Int)="<trkpt lon='${170.0+i*.01}' lat='-43'><ele>5</ele></trkpt>"
  val xml="<gpx><metadata><name>File</name></metadata><wpt lon='171' lat='-43'><name>Hut</name></wpt><trk><name>Walk</name><trkseg>${p(0)}${p(1)}</trkseg><trkseg>${p(2)}</trkseg></trk><trk><trkseg>${p(3)}</trkseg></trk></gpx>"
  val result=GpxCodec.decode(xml.toByteArray(),"x.gpx");assertEquals("Walk",result.name);assertEquals(4,result.points.size);assertEquals(170.03,result.points.last().longitude,1e-9)
 }
 @Test fun aLongTrackIsThinnedToARoute(){
  val xml=buildString{append("<gpx><trk><trkseg>");for(i in 0 until 30_000)append("<trkpt lon=\"${170.0+i*1e-5}\" lat=\"${-43.5+.002*Math.sin(i/200.0)}\"/>");append("</trkseg></trk></gpx>")}
  val points=GpxCodec.decode(xml.toByteArray(),"long.gpx").points;assertTrue(points.size in 500..2000);assertEquals(170.0,points.first().longitude,1e-9);assertEquals(170.29999,points.last().longitude,1e-9)
 }
 @Test fun routeAndWaypointFallbackNamespaces(){
  for(tag in listOf("rtept","wpt")){
   val xml="<g:gpx xmlns:g='http://www.topografix.com/GPX/1/1'><g:$tag lon='170.14219572' lat='-43.5955671'/><g:$tag lon='170.15' lat='-43.59'/></g:gpx>"
   val result=GpxCodec.decode(xml.toByteArray(),"Trail.GPX");assertEquals("Trail",result.name);assertEquals(points,result.points)
  }
 }
}
