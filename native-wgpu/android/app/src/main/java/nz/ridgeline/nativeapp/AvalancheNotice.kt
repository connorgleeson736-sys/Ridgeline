package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.*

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

/** On a track's or route's summary: today's danger where the line enters a rated region,
 * and whether it reaches the band rated. Hidden when no region on the line is rated. */
internal class AvalancheNotice(private val activity:Activity){
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    val view=NativeUi.column(activity).apply{setPadding(dp(12),dp(10),dp(12),dp(10));visibility=View.GONE}
    private var line:List<Coordinate> = emptyList();private var highest:Double?=null
    /** Whether a warning is showing; [onChange] when that or its text changes. */
    var shown=false;private set
    /** Today's danger rating shown (0: none); 3 and up is a major alert (red, as on the website). */
    var rating=0;private set
    var onChange:()->Unit={}
    init{AvalancheFeed.listen{show()}}
    fun update(points:List<Coordinate>,high:Double?){
        line=points;highest=high
        if(points.size>=2)AvalancheFeed.want(activity)
        show()
    }
    private fun show(){
        val data=AvalancheFeed.data
        val step=maxOf(1,line.size/400)
        val hits=if(data==null)emptyList()else line.filterIndexed{i,_->i%step==0||i==line.lastIndex}.mapNotNull{data.regionAt(it)}.distinctBy{it.id}
        val rated=hits.mapNotNull{r->data!!.forecast(r)?.takeIf{it.current()&&it.rating>0}?.let{r to it}}.maxByOrNull{it.second.rating}
        if(rated==null){view.visibility=View.GONE;rating=0;if(shown){shown=false;onChange()};return}
        val (region,f)=rated;rating=f.rating
        view.removeAllViews()
        val tint=Avalanche.colour(f.rating)
        view.background=NativeUi.background(activity,(tint and 0x00ffffff) or (0x26 shl 24),12)
        val head=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        head.addView(View(activity).apply{background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(tint);setStroke(dp(1),Color.argb(90,0,0,0))}},LinearLayout.LayoutParams(dp(12),dp(12)).apply{marginEnd=dp(8)})
        head.addView(NativeUi.text(activity,"Avalanche danger: ${f.rating} ${Avalanche.name(f.rating)}",14f).apply{setTypeface(null,Typeface.BOLD)})
        view.addView(head)
        val top=f.bands.indexOfFirst{it.rating==f.rating}.takeIf{it>=0}
        val where=top?.let{f.bands[it].label(it)}
        val reach=highest?.let{" This route reaches ${FieldGeo.height(it)}."}.orEmpty()
        val band=highest?.let{Avalanche.bandAt(f,it)}
        val within=if(band!=null&&top!=null&&band<=top)" It enters the rated band." else ""
        view.addView(NativeUi.text(activity,"${region.title}${where?.let{" · $it"}.orEmpty()}.$reach$within",13f).apply{setPadding(0,dp(6),0,0)})
        f.dangers.firstOrNull()?.let{d->view.addView(NativeUi.text(activity,d.lineSequence().first(),12.5f).apply{setTextColor(NativeUi.muted);maxLines=2;ellipsize=TextUtils.TruncateAt.END;setPadding(0,dp(3),0,0)})}
        view.addView(TextView(activity).apply{text="${AvalancheFeed.issued(f)} · Full advisory ›";textSize=12.5f;setTextColor(NativeUi.link);setPadding(0,dp(6),0,0)
            isClickable=true;setOnClickListener{AvalancheFeed.open(activity,region.page)}})
        view.visibility=View.VISIBLE;shown=true;onChange()
    }
}
