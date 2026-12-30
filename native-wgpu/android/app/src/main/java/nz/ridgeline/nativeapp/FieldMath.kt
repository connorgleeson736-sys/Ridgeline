package nz.ridgeline.nativeapp

import kotlin.math.*

/** NZTM2000 (EPSG:2193: GRS80, central meridian 173°, scale 0.9996, false origin
 * 1,600,000 E / 10,000,000 N) and Topo50 sheet references ("BX15 693 691"). */
internal object NzGrid {
    data class Grid(val easting:Double,val northing:Double)
    private const val A=6378137.0
    private const val F=1/298.257222101
    private const val K0=0.9996
    private const val FALSE_EASTING=1_600_000.0
    private const val FALSE_NORTHING=10_000_000.0
    private val LON0=Math.toRadians(173.0)
    /** Topo50 sheets: 24 km wide, 36 km tall; column 01 starts at 1,012,000 E and row AS at 6,234,000 N. */
    const val SHEET_WEST=1_012_000.0
    const val SHEET_NORTH=6_234_000.0
    const val SHEET_WIDTH=24_000.0
    const val SHEET_HEIGHT=36_000.0
    /** Row letters: pairs of A–Z without I and O, from AS to CK. */
    val ROWS:List<String> by lazy{
        val letters="ABCDEFGHJKLMNPQRSTUVWXYZ"
        val all=letters.flatMap{a->letters.map{b->"$a$b"}}
        all.subList(all.indexOf("AS"),all.indexOf("CK")+1)
    }
    /** Transverse Mercator forward (Snyder's series, well under a millimetre across New Zealand). */
    fun nztm(latitude:Double,longitude:Double):Grid{
        val phi=Math.toRadians(latitude);val lam=Math.toRadians(longitude)
        val e2=2*F-F*F;val ep2=e2/(1-e2)
        val s=sin(phi);val c=cos(phi);val t=tan(phi)
        val n=A/sqrt(1-e2*s*s);val tt=t*t;val cc=ep2*c*c;val a=(lam-LON0)*c
        val m=A*((1-e2/4-3*e2*e2/64-5*e2*e2*e2/256)*phi-(3*e2/8+3*e2*e2/32+45*e2*e2*e2/1024)*sin(2*phi)
            +(15*e2*e2/256+45*e2*e2*e2/1024)*sin(4*phi)-(35*e2*e2*e2/3072)*sin(6*phi))
        val x=K0*n*(a+(1-tt+cc)*a.pow(3)/6+(5-18*tt+tt*tt+72*cc-58*ep2)*a.pow(5)/120)
        val y=K0*(m+n*t*(a*a/2+(5-tt+9*cc+4*cc*cc)*a.pow(4)/24+(61-58*tt+tt*tt+600*cc-330*ep2)*a.pow(6)/720))
        return Grid(FALSE_EASTING+x,FALSE_NORTHING+y)
    }
    fun nztm(point:Coordinate)=nztm(point.latitude,point.longitude)
    /** The Topo50 sheet ("BX15") a grid position is on, or null outside the series. */
    fun sheet(g:Grid):String?{
        val column=floor((g.easting-SHEET_WEST)/SHEET_WIDTH).toInt()+1
        val row=floor((SHEET_NORTH-g.northing)/SHEET_HEIGHT).toInt()
        if(column !in 1..99||row !in ROWS.indices)return null
        return ROWS[row]+column.toString().padStart(2,'0')
    }
    /** A Topo50 grid reference to 100 m: sheet, then three easting and three northing figures. */
    fun topo50(g:Grid):String?{
        val sheet=sheet(g)?:return null
        fun figures(v:Double)=(floor(v).toLong()%100_000/100).toString().padStart(3,'0')
        return "$sheet ${figures(g.easting)} ${figures(g.northing)}"
    }
    fun topo50(point:Coordinate)=topo50(nztm(point))
    /** "1369 289 E  5169 138 N": metres, the last three figures apart. */
    fun nztmText(g:Grid):String{
        fun split(v:Double)=floor(v).toLong().toString().let{"${it.dropLast(3)} ${it.takeLast(3)}"}
        return "${split(g.easting)} E  ${split(g.northing)} N"
    }
    fun latLonText(p:Coordinate)=String.format(java.util.Locale.ROOT,"%.5f, %.5f",p.latitude,p.longitude)
}

/** Distances, bearings and their text for the ruler, waypoints and recording. */
internal object FieldGeo {
    private const val R=6371008.8
    fun meters(a:Coordinate,b:Coordinate):Double{
        val p1=Math.toRadians(a.latitude);val p2=Math.toRadians(b.latitude)
        val dp=p2-p1;val dl=Math.toRadians(b.longitude-a.longitude)
        val h=sin(dp/2).pow(2)+cos(p1)*cos(p2)*sin(dl/2).pow(2)
        return 2*R*asin(min(1.0,sqrt(h)))
    }
    /** Initial great-circle bearing from [a] to [b], degrees true (0–360). */
    fun bearing(a:Coordinate,b:Coordinate):Double{
        val p1=Math.toRadians(a.latitude);val p2=Math.toRadians(b.latitude);val dl=Math.toRadians(b.longitude-a.longitude)
        val y=sin(dl)*cos(p2);val x=cos(p1)*sin(p2)-sin(p1)*cos(p2)*cos(dl)
        return (Math.toDegrees(atan2(y,x))+360)%360
    }
    fun length(points:List<Coordinate>)=(1 until points.size).sumOf{meters(points[it-1],points[it])}
    fun distance(m:Double)=when{
        m<1000->"${m.roundToInt()} m"
        m<10_000->String.format(java.util.Locale.ROOT,"%.2f km",m/1000)
        else->String.format(java.util.Locale.ROOT,"%.1f km",m/1000)
    }
    fun degrees(d:Double)="${((d%360+360)%360).roundToInt()%360}°"
    fun height(m:Double)=String.format(java.util.Locale.ROOT,"%,d m",m.roundToInt())
    /** "+640 m" / "−640 m" (a true minus sign). */
    fun signedHeight(m:Double)=(if(m<0)"−" else "+")+height(abs(m))
    /** "1:24:05" / "24:05". */
    fun duration(millis:Long):String{val s=millis/1000;val h=s/3600;val m=s/60%60;val sec=s%60
        return if(h>0)String.format(java.util.Locale.ROOT,"%d:%02d:%02d",h,m,sec)else String.format(java.util.Locale.ROOT,"%d:%02d",m,sec)}
    fun speed(metresPerSecond:Double)=String.format(java.util.Locale.ROOT,"%.1f km/h",metresPerSecond*3.6)
}

/** A place the user marked: a name, one of [Waypoint.KINDS], a note and where it is. */
internal data class Waypoint(val id:String,val name:String,val kind:Int,val note:String,val point:Coordinate,val height:Double?,val created:Long){
    companion object{
        val KINDS=listOf("Camp","Water","Hazard","Photo","Flag")
        /** Pin colours: green, blue, red, purple, orange. */
        val COLOURS=intArrayOf(0xff2e7d46.toInt(),0xff2478d6.toInt(),0xffd8342b.toInt(),0xff8a49b8.toInt(),0xffe8831f.toInt())
        /** GPX symbol names (Garmin's, as most apps read them). */
        val SYMBOLS=listOf("Campground","Drinking Water","Danger Area","Scenic Area","Flag, Blue")
    }
    fun toJson()=org.json.JSONObject().put("id",id).put("name",name).put("kind",kind).put("note",note)
        .put("lon",point.longitude).put("lat",point.latitude).put("height",height?:org.json.JSONObject.NULL).put("created",created)
}

/** Waypoints, kept on the phone (a small JSON list in preferences). */
internal class WaypointStore(context:android.content.Context){
    private val prefs=context.getSharedPreferences("waypoints",0)
    var all:List<Waypoint> = read();private set
    var onChange:()->Unit={}
    private fun read():List<Waypoint> = runCatching{
        val a=org.json.JSONArray(prefs.getString("list","[]"))
        List(a.length()){i->val o=a.getJSONObject(i)
            Waypoint(o.getString("id"),o.optString("name"),o.optInt("kind").coerceIn(0,Waypoint.KINDS.lastIndex),o.optString("note"),
                Coordinate(o.getDouble("lon"),o.getDouble("lat")),if(o.isNull("height"))null else o.optDouble("height"),o.optLong("created"))}
    }.getOrDefault(emptyList())
    private fun write(list:List<Waypoint>){all=list;prefs.edit().putString("list",org.json.JSONArray().apply{for(w in list)put(w.toJson())}.toString()).apply();onChange()}
    fun save(w:Waypoint){write(if(all.any{it.id==w.id})all.map{if(it.id==w.id)w else it}else all+w)}
    fun delete(id:String){write(all.filter{it.id!=id})}
    fun byId(id:String)=all.firstOrNull{it.id==id}
    companion object{
        /** GPX 1.1 with one <wpt> each (name, kind as symbol and type, note, height). */
        fun gpx(list:List<Waypoint>):ByteArray{
            fun esc(v:String)=buildString{for(c in v)append(when(c){'<'->"&lt;";'>'->"&gt;";'&'->"&amp;";'"'->"&quot;";'\''->"&apos;";else->c.toString()})}
            return buildString{
                append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Razorback Maps\" xmlns=\"http://www.topografix.com/GPX/1/1\">")
                for(w in list){
                    append("<wpt lat=\"${w.point.latitude}\" lon=\"${w.point.longitude}\">")
                    w.height?.let{append("<ele>${String.format(java.util.Locale.ROOT,"%.1f",it)}</ele>")}
                    append("<name>${esc(w.name.ifBlank{Waypoint.KINDS[w.kind]})}</name>")
                    if(w.note.isNotBlank())append("<desc>${esc(w.note)}</desc>")
                    append("<sym>${esc(Waypoint.SYMBOLS[w.kind])}</sym><type>${esc(Waypoint.KINDS[w.kind])}</type></wpt>")
                }
                append("</gpx>")
            }.toByteArray(Charsets.UTF_8)
        }
    }
}
