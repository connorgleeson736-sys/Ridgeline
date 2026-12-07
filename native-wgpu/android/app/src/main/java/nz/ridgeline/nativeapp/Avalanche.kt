package nz.ridgeline.nativeapp

import org.json.JSONArray
import org.json.JSONObject

/** The NZ Avalanche Advisory's regions and today's forecasts (avalanche.net.nz, © NZ
 * Mountain Safety Council; the same JSON its own website reads). Parsing only: the app
 * fetches, caches and shows them (AvalancheUi). */
internal object Avalanche {
    const val REGIONS_URL="https://www.avalanche.net.nz/api/region"
    const val FORECASTS_URL="https://www.avalanche.net.nz/api/forecast"
    const val SITE="https://www.avalanche.net.nz"
    /** A forecast older than this is not today's: the region shows no rating. */
    const val CURRENT_MILLIS=36L*60*60*1000
    class Region(val id:Int,val title:String,val slug:String,val area:HuntingAreas.Area){
        fun contains(p:Coordinate)=area.contains((p.longitude+180)/360,CameraMath.mercatorY(p.latitude))
        val page get()="$SITE/region/$slug"
    }
    /** One altitude band: its rating (1 Low to 5 Extreme; 0 none), and where it applies. */
    class Band(val rating:Int,val from:Int?,val to:Int?,val description:String){
        /** "Above 2,000 m", "1,500–2,000 m", "Below 1,500 m". */
        fun label(index:Int):String{
            fun m(v:Int)=String.format(java.util.Locale.ROOT,"%,d m",v)
            return when{
                index==0&&from!=null->"Above ${m(from)}"
                from!=null&&to!=null->String.format(java.util.Locale.ROOT,"%,d–%,d m",from,to)
                from!=null->"Below ${m(from)}"
                else->"All heights"
            }
        }
    }
    class Forecast(val regionId:Int,val edited:Long,val bands:List<Band>,val dangers:List<String>,val note:String){
        fun current(now:Long=System.currentTimeMillis())=edited>0&&now-edited<CURRENT_MILLIS
        /** The highest band rating (0: none). */
        val rating get()=bands.maxOfOrNull{it.rating}?:0
    }
    val NAMES=listOf("No rating","Low","Moderate","Considerable","High","Extreme")
    /** The international danger scale's colours: green, yellow, orange, red, black. */
    val COLOURS=intArrayOf(0xff9aa0a8.toInt(),0xff50b848.toInt(),0xfffff200.toInt(),0xfff7941e.toInt(),0xffed1c24.toInt(),0xff231f20.toInt())
    fun name(rating:Int)=NAMES[rating.coerceIn(0,5)]
    fun colour(rating:Int)=COLOURS[rating.coerceIn(0,5)]

    fun regions(json:String):List<Region>{
        val out=ArrayList<Region>()
        val list=JSONObject(json).getJSONArray("regions")
        for(i in 0 until list.length()){val r=list.getJSONObject(i)
            val geometry=r.optString("geometry","").takeIf{it.isNotBlank()&&it!="null"}?:continue
            val rings=ArrayList<List<VectorTile.Point>>()
            runCatching{
                val layers=JSONObject(geometry).optJSONArray("layers")?:JSONArray()
                for(j in 0 until layers.length()){
                    val g=layers.getJSONObject(j).optJSONObject("geometry")?:continue
                    val coords=g.getJSONArray("coordinates")
                    when(g.optString("type")){
                        "Polygon"->for(k in 0 until coords.length())rings.add(ring(coords.getJSONArray(k)))
                        "MultiPolygon"->for(k in 0 until coords.length()){val poly=coords.getJSONArray(k);for(m in 0 until poly.length())rings.add(ring(poly.getJSONArray(m)))}
                    }
                }
            }
            if(rings.isEmpty())continue
            val id=r.getInt("id")
            out.add(Region(id,r.optString("title"),r.optString("urlSegment"),HuntingAreas.Area(id.toLong(),r.optString("title"),"","","",0.0,rings)))
        }
        return out
    }
    private fun ring(a:JSONArray)=List(a.length()){k->val p=a.getJSONArray(k);VectorTile.Point((p.getDouble(0)+180)/360,CameraMath.mercatorY(p.getDouble(1)))}
    /** The latest forecast for each region. */
    fun forecasts(json:String):Map<Int,Forecast>{
        val out=HashMap<Int,Forecast>()
        val list=JSONObject(json).getJSONArray("forecasts")
        val format=java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss",java.util.Locale.ROOT).apply{timeZone=java.util.TimeZone.getTimeZone("Pacific/Auckland")}
        for(i in 0 until list.length()){val f=list.getJSONObject(i)
            val region=f.optInt("regionId",-1);if(region<0)continue
            val edited=runCatching{format.parse(f.optString("lastEdited"))!!.time}.getOrDefault(0L)
            if((out[region]?.edited?:-1L)>=edited)continue
            val bands=ArrayList<Band>();val a=f.optJSONArray("altitudeDanger")?:JSONArray()
            for(j in 0 until a.length()){val b=a.getJSONObject(j)
                bands.add(Band(b.optInt("rating",0).let{if(it in 1..5)it else 0},if(b.has("altitudeFrom")&&!b.isNull("altitudeFrom"))b.optInt("altitudeFrom") else null,
                    if(b.has("altitudeTo")&&!b.isNull("altitudeTo"))b.optInt("altitudeTo") else null,b.optString("description")))}
            val dangers=ArrayList<String>();val d=f.optJSONArray("avalancheDangers")?:JSONArray()
            for(j in 0 until d.length())plain(d.getJSONObject(j).optString("description")).takeIf{it.isNotBlank()}?.let{dangers.add(it)}
            out[region]=Forecast(region,edited,bands,dangers,plain(f.optString("importantInformation")))
        }
        return out
    }
    /** HTML from the advisory as plain text. */
    fun plain(html:String)=html.replace(Regex("<br\\s*/?>|</p>",RegexOption.IGNORE_CASE),"\n").replace(Regex("<[^>]+>"),"")
        .replace("&nbsp;"," ").replace("&amp;","&").replace("&lt;","<").replace("&gt;",">").replace("&quot;","\"").replace("&#39;","'").replace("&rsquo;","’")
        .lines().map{it.trim()}.filter{it.isNotEmpty()}.joinToString("\n").trim()
    /** The band a height falls in (index into [Forecast.bands]: 0 top, 1 middle, 2 bottom). */
    fun bandAt(f:Forecast,height:Double):Int?{
        if(f.bands.size<3)return null
        val top=f.bands[0].from?:return null;val bottom=f.bands[2].from?:return null
        return when{height>=top->0;height>=bottom->1;else->2}
    }
}
