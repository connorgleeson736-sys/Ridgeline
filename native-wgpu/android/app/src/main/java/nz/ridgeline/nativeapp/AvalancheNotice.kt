package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper

/** The track summary's avalanche notice (no map layer): the advisory's regions and forecasts, fetched at most every 30 minutes and kept on the
 * phone for the next start (and to show offline, marked with their issue time). */
internal object AvalancheFeed {
    class Data(val regions:List<Avalanche.Region>,val forecasts:Map<Int,Avalanche.Forecast>,val fetched:Long){
        fun regionAt(p:Coordinate)=regions.firstOrNull{it.contains(p)}
        fun forecast(r:Avalanche.Region)=forecasts[r.id]
        /** Today's rating for a region (0 when none is current). */
        fun rating(r:Avalanche.Region)=forecasts[r.id]?.takeIf{it.current()}?.rating?:0
    }
    @Volatile var data:Data?=null;private set
    private val listeners=ArrayList<()->Unit>()
    private val main=Handler(Looper.getMainLooper())
    @Volatile private var loading=false
    private const val REFRESH_MILLIS=30L*60*1000
    fun listen(l:()->Unit){listeners.add(l)}
    /** Loads the cached copy, then fetches when it is older than 30 minutes. */
    fun want(context:Context){
        val app=context.applicationContext
        if(loading)return
        val now=System.currentTimeMillis()
        if(data!=null&&now-data!!.fetched<REFRESH_MILLIS)return
        loading=true
        Thread({
            try{
                val dir=java.io.File(app.filesDir,"avalanche").apply{mkdirs()}
                val regionsFile=java.io.File(dir,"regions.json");val forecastsFile=java.io.File(dir,"forecasts.json")
                if(data==null&&regionsFile.exists()&&forecastsFile.exists())runCatching{
                    publish(Data(Avalanche.regions(regionsFile.readText()),Avalanche.forecasts(forecastsFile.readText()),forecastsFile.lastModified()))}
                if(data==null||now-data!!.fetched>=REFRESH_MILLIS){
                    val regions=if(regionsFile.exists()&&now-regionsFile.lastModified()<7L*86_400_000)regionsFile.readText()else fetch(Avalanche.REGIONS_URL).also{regionsFile.writeText(it)}
                    val forecasts=fetch(Avalanche.FORECASTS_URL).also{forecastsFile.writeText(it)}
                    publish(Data(Avalanche.regions(regions),Avalanche.forecasts(forecasts),System.currentTimeMillis()))
                }
            }catch(_:Exception){}finally{loading=false}
        },"ridgeline-avalanche").apply{isDaemon=true}.start()
    }
    private fun publish(d:Data){data=d;main.post{for(l in listeners.toList())l()}}
    private fun fetch(url:String):String{
        val c=java.net.URL(url).openConnection() as java.net.HttpURLConnection
        c.connectTimeout=15_000;c.readTimeout=20_000;c.setRequestProperty("Accept","application/json")
        try{require(c.responseCode==200){"HTTP ${c.responseCode}"};val bytes=c.inputStream.use{it.readBytes()};require(bytes.size<4*1024*1024);return String(bytes,Charsets.UTF_8)}finally{c.disconnect()}
    }
    fun issued(f:Avalanche.Forecast)="Issued "+java.text.SimpleDateFormat("d MMM HH:mm",java.util.Locale.getDefault()).format(java.util.Date(f.edited))
    fun open(context:Context,url:String){runCatching{context.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(url)))}}
}

/** On a track's or route's summary: today's danger where the line enters a rated region and
 * climbs to within [NEAR] metres of a rated elevation band (a valley walk under a rated alpine
 * band shows nothing). Shown by the track sheet as one folded row of its alerts box. */
internal class AvalancheNotice(private val activity:Activity){
    /** What the row shows: its title and small type, then (opened) the text and the advisory. */
    class Info(val title:String,val meta:String,val body:String,val danger:String?,val issued:String,val page:String)
    private var line:List<Coordinate> = emptyList();private var highest:Double?=null
    var info:Info?=null;private set
    /** Whether a warning is showing; [onChange] when that or its text changes. */
    val shown get()=info!=null
    /** Today's danger rating shown (0: none); 3 and up is a major alert (red, as on the website). */
    var rating=0;private set
    var onChange:()->Unit={}
    init{AvalancheFeed.listen{show()}}
    fun update(points:List<Coordinate>,high:Double?){
        line=points;highest=high
        if(points.size>=2)AvalancheFeed.want(activity)
        show()
    }
    private fun set(next:Info?,r:Int){
        val same=next?.let{listOf(it.title,it.meta,it.body,it.danger,it.issued)}==info?.let{listOf(it.title,it.meta,it.body,it.danger,it.issued)}
        info=next;rating=r;if(!same)onChange()
    }
    private fun show(){
        val data=AvalancheFeed.data;val high=highest
        // The route's height is needed to judge the bands: nothing until its profile is in.
        if(data==null||line.size<2||high==null){set(null,0);return}
        val step=maxOf(1,line.size/400)
        val hits=line.filterIndexed{i,_->i%step==0||i==line.lastIndex}.mapNotNull{data.regionAt(it)}.distinctBy{it.id}
        // Per region: the highest rating among the bands the route comes near (band 0 is the
        // highest; the route is near every band from the one at its top plus NEAR down).
        val best=hits.mapNotNull{r->val f=data.forecast(r)?.takeIf{it.current()&&it.rating>0}?:return@mapNotNull null
            val from=Avalanche.bandAt(f,high+NEAR)
            val bands=f.bands.withIndex().filter{from==null||it.index>=from}
            val top=bands.filter{it.value.rating>0}.maxByOrNull{it.value.rating}?:return@mapNotNull null
            Triple(r,f,top)}.maxByOrNull{it.third.value.rating}
        if(best==null){set(null,0);return}
        val (region,f,band)=best;val r=band.value.rating
        val inside=Avalanche.bandAt(f,high)?.let{it<=band.index}?:true
        val body="This route reaches ${FieldGeo.height(high)}"+if(inside)", in the rated band." else ", close to the rated band."
        set(Info("Avalanche danger: $r ${Avalanche.name(r)}","${region.title} · ${band.value.label(band.index)}",body,
            f.dangers.firstOrNull()?.lineSequence()?.first(),AvalancheFeed.issued(f),region.page),r)
    }
    companion object{
        /** Metres below a rated band that still count as close to it. */
        const val NEAR=150.0
    }
}
