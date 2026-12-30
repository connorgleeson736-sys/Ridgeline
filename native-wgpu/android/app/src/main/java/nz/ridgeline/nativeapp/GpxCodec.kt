package nz.ridgeline.nativeapp

import java.io.ByteArrayInputStream
import java.nio.charset.StandardCharsets
import javax.xml.parsers.SAXParserFactory
import org.xml.sax.InputSource
import org.xml.sax.SAXParseException
import org.xml.sax.helpers.DefaultHandler

/** GPX files: tracks (every segment and track, joined in order), else routes, else waypoints.
 * A line of more than a route's 2,000 points is thinned to the points that shape it. */
object GpxCodec {
    data class Imported(val name:String,val points:List<Coordinate>)
    private const val MAX_BYTES=25*1024*1024
    private const val TOO_BIG="Choose a GPX file smaller than 25 MB."
    const val MAX_POINTS=250_000
    fun decode(stream:java.io.InputStream,fileName:String):Imported {
        val out=java.io.ByteArrayOutputStream();val buffer=ByteArray(65536)
        while(true){val count=stream.read(buffer);if(count<0)break;require(out.size()+count<=MAX_BYTES){TOO_BIG};out.write(buffer,0,count)}
        return decode(out.toByteArray(),fileName)
    }
    private class Invalid(message:String):org.xml.sax.SAXException(message)
    /** Reads the file as it goes past (a whole document tree of a long track would not fit in memory). */
    private class Reader:DefaultHandler(){
        val track=ArrayList<Coordinate>();val route=ArrayList<Coordinate>();val waypoints=ArrayList<Coordinate>()
        var name:String?=null;private var nameRank=0
        private val path=ArrayList<String>();private var text:StringBuilder?=null;private var rank=0
        private fun tag(local:String?,q:String?)=(local?.takeIf{it.isNotEmpty()}?:q.orEmpty()).substringAfterLast(':')
        override fun startElement(uri:String?,local:String?,q:String?,a:org.xml.sax.Attributes){
            val tag=tag(local,q);val parent=path.lastOrNull();path.add(tag)
            val list=when(tag){"trkpt"->track;"rtept"->route;"wpt"->waypoints
                // The track's own name first, then the file's; never a waypoint's.
                "name"->{rank=when(parent){"trk","rte"->2;"metadata","gpx"->1;else->0};if(rank>nameRank)text=StringBuilder();return}
                else->return}
            val lon=a.getValue("lon")?.trim()?.toDoubleOrNull();val lat=a.getValue("lat")?.trim()?.toDoubleOrNull()
            if(lon==null||lat==null||!lon.isFinite()||!lat.isFinite())throw Invalid("The GPX contains invalid coordinates.")
            if(list.size>=MAX_POINTS)throw Invalid("This GPX has more than 250,000 points.")
            list.add(Coordinate(lon,lat))
        }
        override fun characters(ch:CharArray,start:Int,length:Int){text?.let{if(it.length<500)it.appendRange(ch,start,start+length)}}
        override fun endElement(uri:String?,local:String?,q:String?){
            path.removeLastOrNull()
            if(tag(local,q)=="name"){text?.toString()?.trim()?.takeIf{it.isNotEmpty()}?.let{name=it;nameRank=rank};text=null}
        }
        override fun resolveEntity(publicId:String?,systemId:String?)=InputSource(java.io.StringReader(""))
        override fun error(e:SAXParseException){throw e}
        override fun fatalError(e:SAXParseException){throw e}
    }
    fun decode(bytes:ByteArray,fileName:String):Imported {
        require(bytes.size<=MAX_BYTES){TOO_BIG}
        // GPX does not require DTDs/entities; block declarations before parsing,
        // including UTF16 input, and forbid external resolution on every platform.
        val declarationProbe=bytes.copyOf(minOf(bytes.size,65536)).toString(StandardCharsets.ISO_8859_1).replace("\u0000","")
        require(!declarationProbe.contains("<!DOCTYPE")&&!declarationProbe.contains("<!ENTITY")){"GPX document declarations are not supported."}
        val factory=SAXParserFactory.newInstance().apply{
            isNamespaceAware=true
            runCatching{setFeature(javax.xml.XMLConstants.FEATURE_SECURE_PROCESSING,true)}
        }
        val reader=Reader()
        try{factory.newSAXParser().parse(ByteArrayInputStream(bytes),reader)}
        catch(e:Invalid){throw IllegalArgumentException(e.message)}catch(_:Exception){throw IllegalArgumentException("This GPX file could not be read.")}
        val all=reader.track.ifEmpty{reader.route.ifEmpty{reader.waypoints}}
        require(all.size>=2){"The GPX needs at least two points."}
        val points=all.filter{it.inNewZealand()}
        require(points.size>=2){"Choose a route on New Zealand’s main islands."}
        return Imported((reader.name?:fileName.replace(Regex("\\.gpx$",RegexOption.IGNORE_CASE),"")).take(80),DocTracks.simplify(points))
    }
    internal fun escape(value:String)=buildString{for(c in value)append(when(c){'<'->"&lt;";'>'->"&gt;";'&'->"&amp;";'"'->"&quot;";'\''->"&apos;";else->c.toString()})}
    fun encode(name:String,points:List<Coordinate>):ByteArray {
        require(points.size in 2..2000)
        val title=escape(name.trim().ifEmpty{"Mountain route"})
        return buildString {
            append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>")
            append(title);append("</name><desc>Planned route.</desc></metadata><trk><name>");append(title);append("</name><trkseg>")
            for(p in points)append("<trkpt lat=\"${p.latitude}\" lon=\"${p.longitude}\"/>")
            append("</trkseg></trk></gpx>")
        }.toByteArray(StandardCharsets.UTF_8)
    }
    fun exportName(name:String)=(name.trim().ifEmpty{"Mountain route"}.replace(Regex("[^a-zA-Z0-9_-]+"),"-").take(60).ifEmpty{"route"})+".gpx"
}
