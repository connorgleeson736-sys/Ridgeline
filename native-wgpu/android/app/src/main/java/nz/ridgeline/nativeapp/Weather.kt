package nz.ridgeline.nativeapp

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.roundToInt

/** A walk's weather, as on the website (src/js/map/weather.js): MetService's watches and
 * warnings where its line runs (red, first in its alerts box), and a day-by-day forecast at
 * its heights (a folded Weather section). Both come through the site's relays
 * (/api/metservice: MetService's CAP feed, CC BY 4.0; /api/weather: MET Norway, CC BY 4.0). */
object Weather {
    const val SITE="https://razorbackmaps.co.nz"
    private val io=Executors.newFixedThreadPool(2){r->Thread(r,"ridgeline-weather").apply{isDaemon=true}}
    private val main=android.os.Handler(android.os.Looper.getMainLooper())

    // ---- MetService's watches and warnings (CAP) ----
    class Warning(val event:String,val headline:String,val onset:Long,val expires:Long,val description:String,val instruction:String,val web:String,val polygons:List<List<Coordinate>>)
    private fun decode(s:String?):String=(s?:"").replace(Regex("<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>"),"$1")
        .replace("&lt;","<").replace("&gt;",">").replace("&quot;","\"").replace("&apos;","'").replace("&#39;","'")
        .replace(Regex("&#(\\d+);")){m->String(Character.toChars(m.groupValues[1].toInt()))}.replace("&amp;","&").trim()
    private fun pattern(name:String)=Regex("<(?:[\\w-]+:)?$name\\b[^>]*>([\\s\\S]*?)</(?:[\\w-]+:)?$name>")
    private fun tag(xml:String,name:String)=decode(pattern(name).find(xml)?.groupValues?.get(1))
    private fun tags(xml:String,name:String)=pattern(name).findAll(xml).map{it.groupValues[1]}.toList()
    private fun time(s:String):Long=runCatching{java.time.OffsetDateTime.parse(s).toInstant().toEpochMilli()}.getOrDefault(0L)
    /** A CAP alert; null when not current (cancelled, a test) or without an area. */
    fun parseCap(xml:String):Warning?{
        if(!Regex("<(?:[\\w-]+:)?alert\\b").containsMatchIn(xml))return null
        if(Regex("^(Test|Exercise|Draft)$",RegexOption.IGNORE_CASE).matches(tag(xml,"status"))||tag(xml,"msgType").equals("Cancel",true))return null
        val infos=tags(xml,"info")
        val info=infos.firstOrNull{tag(it,"language").ifEmpty{"en"}.startsWith("en",true)}?:infos.firstOrNull()?:return null
        val polygons=ArrayList<List<Coordinate>>()
        for(a in tags(info,"area"))for(poly in tags(a,"polygon")){
            val ring=decode(poly).split(Regex("\\s+")).mapNotNull{pair->val v=pair.split(",").mapNotNull{it.toDoubleOrNull()};if(v.size==2&&v.all{it.isFinite()})Coordinate(v[1],v[0])else null}
            if(ring.size>=3)polygons.add(ring)}
        if(polygons.isEmpty())return null
        return Warning(tag(info,"event"),tag(info,"headline"),time(tag(info,"onset").ifEmpty{tag(info,"effective")}),time(tag(info,"expires")),
            tag(info,"description"),tag(info,"instruction"),tag(info,"web"),polygons)
    }
    private fun inRing(ring:List<Coordinate>,p:Coordinate):Boolean{
        var inside=false;var j=ring.size-1
        for(i in ring.indices){val a=ring[i];val b=ring[j]
            if((a.latitude>p.latitude)!=(b.latitude>p.latitude)&&p.longitude<(b.longitude-a.longitude)*(p.latitude-a.latitude)/(b.latitude-a.latitude)+a.longitude)inside=!inside
            j=i}
        return inside
    }
    /** The current warnings whose areas [line] enters, soonest first. */
    fun alertsOn(all:List<Warning>,line:List<Coordinate>,now:Long=System.currentTimeMillis()):List<Warning>{
        if(line.isEmpty())return emptyList()
        val step=maxOf(1,line.size/300)
        val pts=line.filterIndexed{i,_->i%step==0||i==line.lastIndex}
        return all.filter{w->(w.expires==0L||w.expires>now)&&w.polygons.any{r->pts.any{inRing(r,it)}}}.sortedBy{it.onset}
    }
    private var feed:List<Warning>?=null;private var feedAt=0L
    /** MetService's current warnings (read at most every 10 minutes); null when unreadable. */
    fun warnings(callback:(List<Warning>?)->Unit){
        val now=System.currentTimeMillis()
        feed?.takeIf{now-feedAt<600_000L}?.let{callback(it);return}
        io.execute{
            val list=get("$SITE/api/metservice")?.let{body->runCatching{val a=JSONObject(body).getJSONArray("alerts");(0 until a.length()).mapNotNull{parseCap(a.getString(it))}}.getOrNull()}
            main.post{if(list!=null){feed=list;feedAt=System.currentTimeMillis()};callback(list)}}
    }
    private val nz=TimeZone.getTimeZone("Pacific/Auckland")
    private fun clock(t:Long):String{
        val f=java.text.SimpleDateFormat("EEE h:mm a",java.util.Locale.ENGLISH).apply{timeZone=nz}
        return f.format(java.util.Date(t)).replace(":00","").replace("AM","am").replace("PM","pm")
    }
    /** "Thu 3 pm – Fri 9 am" (New Zealand time), or "Until …". */
    fun span(w:Warning)=if(w.onset>0&&w.expires>0)"${clock(w.onset)} – ${clock(w.expires)}" else if(w.expires>0)"Until ${clock(w.expires)}" else ""
    fun title(w:Warning)=w.event.takeIf{it.isNotBlank()}?.let{it.substring(0,1).uppercase()+it.substring(1).lowercase()}?:"Weather warning"
    fun link(w:Warning)=w.web.takeIf{it.startsWith("https://")}?:"https://www.metservice.com/warnings/home"

    /** DOC or trail alerts that stop or endanger a walk: red, as MetService's warnings. */
    val MAJOR=Regex("\\b(clos(ed|ure|ing)|inaccessible|impassable|evacuat|unsafe|danger|do not (walk|cross|enter|attempt)|washed out|swept away|missing bridge|bridge (is )?out)\\b",RegexOption.IGNORE_CASE)

    // ---- The forecast ----
    class Day(val t:Long,val lo:Int,val hi:Int,val rain:Int,val wind:Int,val from:String,val look:String)
    private val COMPASS=arrayOf("N","NE","E","SE","S","SW","W","NW")
    private class Acc(val t:Long){var lo=Double.POSITIVE_INFINITY;var hi=Double.NEGATIVE_INFINITY;var rain=0.0;var wind=0.0;var from:Double?=null;val symbols=ArrayList<String>();var night:String?=null;var n=0}
    /** The relayed rows ([time, °C, wind m/s, from °, rain mm, hours, symbol]) as New Zealand days. */
    fun days(rows:JSONArray,now:Long=System.currentTimeMillis()):List<Day>{
        val out=LinkedHashMap<String,Acc>()
        val cal=Calendar.getInstance(nz)
        for(i in 0 until rows.length()){
            val r=rows.optJSONArray(i)?:continue
            val t=time(r.optString(0));if(t==0L||t<now-3_600_000L)continue
            cal.timeInMillis=t
            val key="${cal.get(Calendar.YEAR)}-${cal.get(Calendar.DAY_OF_YEAR)}";val h=cal.get(Calendar.HOUR_OF_DAY)
            val d=out.getOrPut(key){Acc(t)};d.n++
            fun num(k:Int)=if(r.isNull(k))null else r.optDouble(k).takeIf{it.isFinite()}
            num(1)?.let{d.lo=minOf(d.lo,it);d.hi=maxOf(d.hi,it)}
            num(4)?.let{d.rain+=it}
            num(2)?.let{w->if(w*3.6>=d.wind){d.wind=w*3.6;d.from=num(3)}}
            val symbol=r.optString(6)
            if(symbol.isNotEmpty()&&h in 6..18)d.symbols.add(symbol) else if(symbol.isNotEmpty()&&d.symbols.isEmpty())d.night=symbol
        }
        return out.values.filter{it.n>=3&&it.hi.isFinite()}.map{d->
            val all=if(d.symbols.isNotEmpty())d.symbols else listOf(d.night?:"")
            fun has(re:Regex)=all.any{re.containsMatchIn(it)}
            val look=when{has(Regex("thunder"))->"storm";d.rain>=1&&has(Regex("snow|sleet"))->"snow";d.rain>=1->"rain"
                all.count{Regex("cloudy|fog").containsMatchIn(it)&&!it.contains("partly")}>all.size/2.0->"cloud"
                has(Regex("partly|cloudy|fog"))->"part";else->"sun"}
            Day(d.t,d.lo.roundToInt(),d.hi.roundToInt(),d.rain.roundToInt(),(d.wind/5).roundToInt()*5,d.from?.let{COMPASS[(it/45).roundToInt()%8]}?:"",look)}
    }
    private val forecasts=HashMap<String,Pair<Long,List<Day>>>()
    /** The forecast at [p] and height [alt] (m) as days; null when unreadable. */
    fun forecast(p:Coordinate,alt:Double,callback:(List<Day>?)->Unit){
        val lat=String.format(java.util.Locale.ROOT,"%.3f",p.latitude);val lon=String.format(java.util.Locale.ROOT,"%.3f",p.longitude)
        val key="$lat,$lon,${(alt/10).roundToInt()*10}"
        forecasts[key]?.takeIf{System.currentTimeMillis()-it.first<1_800_000L}?.let{callback(it.second);return}
        io.execute{
            val list=get("$SITE/api/weather?lat=$lat&lon=$lon&alt=${alt.roundToInt()}")?.let{runCatching{days(JSONObject(it).getJSONArray("rows"))}.getOrNull()}
            main.post{if(list!=null)forecasts[key]=System.currentTimeMillis() to list;callback(list)}}
    }
    class Height(val name:String,val h:Double,val p:Coordinate)
    /** The heights to offer: the highest point, and the lowest (and a middle) when the walk climbs far. */
    fun heights(samples:List<NativeGeo.ProfilePoint>):List<Height>{
        val known=samples.filter{it.height!=null}
        if(known.isEmpty())return emptyList()
        val hi=known.maxBy{it.height!!};val lo=known.minBy{it.height!!}
        if(hi.height!!-lo.height!!<400)return listOf(Height("Highest",hi.height,hi.point))
        val out=arrayListOf(Height("Low",lo.height,lo.point))
        if(hi.height-lo.height>=900){val mid=(hi.height+lo.height)/2;val m=known.minBy{abs(it.height!!-mid)};out.add(Height("Middle",m.height!!,m.point))}
        out.add(Height("High",hi.height,hi.point))
        return out
    }
    val LOOK=mapOf("sun" to "Sunny","part" to "Partly cloudy","cloud" to "Cloudy","rain" to "Rain","snow" to "Snow","storm" to "Thunderstorms")
    val ICON=mapOf("sun" to "☀️","part" to "⛅","cloud" to "☁️","rain" to "🌧️","snow" to "🌨️","storm" to "⛈️")
    /** "Today" for today's first row, else the weekday. */
    fun dayName(t:Long,i:Int):String{
        val c=Calendar.getInstance(nz).apply{timeInMillis=t};val today=Calendar.getInstance(nz)
        if(i==0&&c.get(Calendar.YEAR)==today.get(Calendar.YEAR)&&c.get(Calendar.DAY_OF_YEAR)==today.get(Calendar.DAY_OF_YEAR))return "Today"
        return java.text.SimpleDateFormat("EEEE",java.util.Locale.ENGLISH).apply{timeZone=nz}.format(java.util.Date(t))
    }

    private fun get(url:String):String?=runCatching{
        val c=URL(url).openConnection() as HttpURLConnection
        c.connectTimeout=10_000;c.readTimeout=15_000;c.setRequestProperty("Accept","application/json")
        try{if(c.responseCode in 200..299)c.inputStream.use{String(it.readBytes(),Charsets.UTF_8)}else null}finally{c.disconnect()}
    }.getOrNull()
}
