package nz.ridgeline.nativeapp

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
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
    /** When the warnings shown came from the copy saved on the phone (no signal): when that
     * copy was read from MetService; null when they are live. */
    var warningsSaved:Long?=null;private set
    private fun parseFeed(body:String)=runCatching{val a=JSONObject(body).getJSONArray("alerts");(0 until a.length()).mapNotNull{parseCap(a.getString(it))}}.getOrNull()
    /** MetService's current warnings (read at most every 10 minutes); with no signal, the copy
     * saved on the phone (a week at most, [warningsSaved] set); null when neither is there. */
    fun warnings(callback:(List<Warning>?)->Unit){
        val now=System.currentTimeMillis()
        feed?.takeIf{now-feedAt<600_000L}?.let{callback(it);return}
        io.execute{
            val body=get("$SITE/api/metservice");val live=body?.let(::parseFeed)
            val file=dir?.let{File(it,"warnings.json")}
            if(live!=null&&file!=null)runCatching{write(file,body)}
            val saved=if(live==null&&file!=null&&file.exists()&&System.currentTimeMillis()-file.lastModified()<7*86_400_000L)runCatching{parseFeed(file.readText())}.getOrNull() else null
            main.post{if(live!=null){feed=live;feedAt=System.currentTimeMillis();warningsSaved=null}else if(saved!=null)warningsSaved=file!!.lastModified()
                callback(live?:saved)}}
    }
    private val nz=TimeZone.getTimeZone("Pacific/Auckland")
    fun clock(t:Long):String{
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
    /** A forecast's days; [issued]: when MET Norway made it (0 if not given); [checked]: when
     * the phone read it; [offline]: the copy saved on the phone, shown with no signal. */
    class Forecast(val days:List<Day>,val issued:Long,val checked:Long,val offline:Boolean)
    private val forecasts=HashMap<String,Forecast>()
    private fun f3(v:Double)=String.format(java.util.Locale.ROOT,"%.3f",v)
    private fun keyOf(lat:Double,lon:Double,alt:Double)="${f3(lat)}_${f3(lon)}_${(alt/10).roundToInt()*10}"
    /** The forecast at [p] and height [alt] (m) as days; with no signal, the nearest copy saved
     * on the phone (within 1.5 km and 150 m of height); null when neither is there. */
    fun forecast(p:Coordinate,alt:Double,callback:(Forecast?)->Unit){
        val key=keyOf(p.latitude,p.longitude,alt)
        forecasts[key]?.takeIf{System.currentTimeMillis()-it.checked<1_800_000L}?.let{callback(it);return}
        io.execute{
            val live=fetch(p.latitude,p.longitude,alt);val out=live?:saved(p.latitude,p.longitude,alt)
            main.post{if(live!=null)forecasts[key]=live;callback(out)}}
    }
    /** Reads (and saves on the phone) the forecast at a point; null when unreadable. Blocking. */
    private fun fetch(lat:Double,lon:Double,alt:Double):Forecast?{
        val body=get("$SITE/api/weather?lat=${f3(lat)}&lon=${f3(lon)}&alt=${alt.roundToInt()}")?:return null
        val o=runCatching{JSONObject(body)}.getOrNull()?:return null
        val rows=o.optJSONArray("rows")?:return null
        val issued=time(o.optString("updated"));val now=System.currentTimeMillis()
        dir?.let{d->runCatching{write(File(d,"f_${keyOf(lat,lon,alt)}.json"),JSONObject().put("lat",lat).put("lon",lon).put("alt",alt).put("issued",issued).put("rows",rows).toString())}}
        return Forecast(days(rows),issued,now,false)
    }
    /** The nearest saved copy with days still to come; null when none is close enough. */
    private fun saved(lat:Double,lon:Double,alt:Double):Forecast?{
        val files=dir?.listFiles{f->f.name.startsWith("f_")&&f.name.endsWith(".json")}?:return null
        val near=files.mapNotNull{f->val parts=f.name.removePrefix("f_").removeSuffix(".json").split("_")
            val a=parts.getOrNull(0)?.toDoubleOrNull();val b=parts.getOrNull(1)?.toDoubleOrNull();val h=parts.getOrNull(2)?.toDoubleOrNull()
            if(a==null||b==null||h==null)return@mapNotNull null
            val d=DocTracks.meters(Coordinate(b,a),Coordinate(lon,lat));val dh=abs(h-alt)
            if(d>1500||dh>150)null else Triple(f,d+5*dh,f.lastModified())}
            .sortedWith(compareBy<Triple<File,Double,Long>>{it.second}.thenByDescending{it.third})
        for((f,_,checked) in near){
            val o=runCatching{JSONObject(f.readText())}.getOrNull()?:continue
            val days=runCatching{days(o.getJSONArray("rows"))}.getOrNull().orEmpty()
            if(days.isNotEmpty())return Forecast(days,o.optLong("issued"),checked,true)
        }
        return null
    }

    /** "Issued Sat 2 pm · checked 5 min ago", or with no signal "Offline copy · issued Sat 2 pm (yesterday)". */
    fun issuedNote(f:Forecast?):String{
        f?:return ""
        val issued=if(f.issued>0)"issued ${clock(f.issued)}" else "saved ${clock(f.checked)}"
        return if(f.offline)"Offline copy · $issued (${NativeUi.ago(if(f.issued>0)f.issued else f.checked)})" else "${issued.replaceFirstChar{it.uppercase()}} · checked ${NativeUi.ago(f.checked)}"
    }
    // ---- Weather saved with offline downloads ----
    private var dir:File?=null
    /** Where saved copies live (the app's files); old copies (over 10 days) are deleted. */
    fun init(context:android.content.Context){
        if(dir!=null)return
        val d=File(context.filesDir,"weather").apply{mkdirs()};File(d,"regions").mkdirs();dir=d
        io.execute{val old=System.currentTimeMillis()-10*86_400_000L;d.listFiles{f->f.isFile&&f.lastModified()<old}?.forEach{it.delete()}}
    }
    private fun write(file:File,text:String){val tmp=File(file.parentFile,file.name+".tmp");tmp.writeText(text);if(!tmp.renameTo(file)){file.delete();tmp.renameTo(file)}}
    /** A download's saved weather: how many walks, and when it was last brought up to date. */
    class RegionWeather(val walks:Int,val updated:Long)
    private val regionInfo=HashMap<String,RegionWeather?>()
    private fun regionFile(id:String)=dir?.let{File(it,"regions/${id.replace(Regex("[^A-Za-z0-9_-]"),"_")}.json")}
    /** The saved weather for the download [id], or null (none saved yet). */
    fun region(id:String):RegionWeather?=regionInfo.getOrPut(id){
        regionFile(id)?.takeIf{it.exists()}?.let{f->runCatching{val o=JSONObject(f.readText());RegionWeather(o.optInt("walks"),o.optLong("updated"))}.getOrNull()}}
    /** "Weather for 38 walks · updated 2 h ago", or null. */
    fun regionLine(id:String)=region(id)?.takeIf{it.walks>0}?.let{"Weather for ${it.walks} walk${if(it.walks==1)"" else "s"} · updated ${NativeUi.ago(it.updated)}"}
    private val regionJobs=Executors.newSingleThreadExecutor{r->Thread(r,"ridgeline-weather-regions").apply{isDaemon=true;priority=Thread.MIN_PRIORITY}}
    /** The DOC walks inside a download (painted cells, else its rectangle). Blocking. */
    private fun walksIn(context:android.content.Context,meta:OfflineStore.Metadata):List<List<Coordinate>>{
        val b=meta.bounds;val cells=meta.cells?.let{PaintedArea.decode(it)}
        fun inside(c:Coordinate):Boolean{
            if(c.longitude<b.west||c.longitude>b.east||c.latitude<b.south||c.latitude>b.north)return false
            if(cells==null)return true
            val x=((c.longitude+180)/360*PaintedArea.GRID).toInt();val y=(CameraMath.mercatorY(c.latitude)*PaintedArea.GRID).toInt()
            return cells.containsKey(PaintedArea.key(x,y))
        }
        return WalkLines.crossing(context.assets,doubleArrayOf(b.west,b.south,b.east,b.north),emptySet()).mapNotNull{w->
            val pieces=w.paths.map{p->p.filter(::inside)}.filter{it.size>=2}
            if(pieces.isEmpty())null else DocTracks.chain(pieces,pieces.maxBy{it.size}.first())}
    }
    /** Saves the forecast for each DOC walk inside the download [id], at the heights its
     * Weather section offers (worked out from the downloaded terrain); its points are kept,
     * so later updates need no terrain. Off the main thread; [done] on the main thread. */
    fun saveRegion(context:android.content.Context,loader:TileLoader,id:String,meta:OfflineStore.Metadata,done:()->Unit={}){
        val file=regionFile(id)?:return
        regionJobs.execute{
            val points=JSONArray();var walks=0;var fetched=0;var failed=0
            for(line in runCatching{walksIn(context,meta)}.getOrDefault(emptyList())){
                if(failed>=3&&fetched==0)break // no signal: try again later
                val samples=loader.profileNow(line)?:continue
                val heights=heights(samples);if(heights.isEmpty())continue
                walks++
                for(h in heights){points.put(JSONArray().put(h.p.latitude).put(h.p.longitude).put(h.h))
                    if(fetch(h.p.latitude,h.p.longitude,h.h)!=null)fetched++ else failed++}
            }
            if(fetched==0&&walks>0)return@execute
            val now=System.currentTimeMillis()
            runCatching{write(file,JSONObject().put("walks",walks).put("updated",now).put("points",points).toString())}
            main.post{regionInfo[id]=RegionWeather(walks,now);done()}
        }
    }
    /** Brings each finished download's weather up to date (older than 3 hours), and saves it
     * for downloads that have none yet. Needs signal; quietly does nothing without. */
    fun refreshRegions(context:android.content.Context,loader:TileLoader,done:()->Unit={}){
        loader.regions{rows->
            val ready=rows.filter{it.status=="Ready"&&it.metadata!=null}
            regionJobs.execute{
                val now=System.currentTimeMillis()
                for(r in ready){val f=regionFile(r.id)?:continue
                    if(!f.exists()){main.post{saveRegion(context,loader,r.id,r.metadata!!,done)};continue}
                    val o=runCatching{JSONObject(f.readText())}.getOrNull()?:continue
                    if(now-o.optLong("updated")<3*3_600_000L)continue
                    val pts=o.optJSONArray("points")?:continue;var ok=0
                    for(i in 0 until pts.length()){val a=pts.optJSONArray(i)?:continue
                        if(fetch(a.optDouble(0),a.optDouble(1),a.optDouble(2))!=null)ok++ else if(ok==0&&i>=2)break}
                    if(ok==0)return@execute
                    o.put("updated",System.currentTimeMillis());runCatching{write(f,o.toString())}
                    val info=RegionWeather(o.optInt("walks"),o.optLong("updated"))
                    main.post{regionInfo[r.id]=info;done()}
                }
                // Deleted downloads' records go.
                val ids=rows.map{regionFile(it.id)?.name}.toSet()
                dir?.let{File(it,"regions")}?.listFiles()?.forEach{if(it.name !in ids)it.delete()}
            }
        }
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
