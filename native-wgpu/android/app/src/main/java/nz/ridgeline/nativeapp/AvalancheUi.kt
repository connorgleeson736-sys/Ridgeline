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

/** The advisory's regions and forecasts, fetched at most every 30 minutes and kept on the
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

/** Avalanche layer on the map: the regions tinted by today's danger (MapLayers), a chip for
 * the region at the map's centre, and its altitude bands when the chip is tapped. */
internal class AvalancheUi(private val activity:Activity,private val mapHost:FrameLayout,private val terrain:TerrainView,private val loader:TileLoader,private val layers:MapLayers){
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    private val dot=View(activity)
    private val label=TextView(activity).apply{textSize=12.5f;setTextColor(NativeUi.ink);setTypeface(null,Typeface.BOLD);maxLines=1;ellipsize=TextUtils.TruncateAt.END}
    private val chip=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(10),dp(6),dp(12),dp(6));background=NativeUi.pressable(activity,NativeUi.background(activity,NativeUi.glass,16));elevation=dp(3).toFloat()
        isClickable=true;visibility=View.GONE
        addView(dot,LinearLayout.LayoutParams(dp(10),dp(10)).apply{marginEnd=dp(7)});addView(label,LinearLayout.LayoutParams(-2,-2))}
    private val card=NativeUi.column(activity).apply{setPadding(dp(14),dp(10),dp(14),dp(12));background=NativeUi.background(activity,NativeUi.paper,14,true);elevation=dp(6).toFloat();visibility=View.GONE;isClickable=true}
    private val holder=NativeUi.column(activity).apply{gravity=Gravity.CENTER_HORIZONTAL
        addView(chip,LinearLayout.LayoutParams(-2,-2))
        addView(card,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})}
    private var region:Avalanche.Region?=null
    private var shownRatings:List<Pair<Int,Int>>?=null
    /** While another bar is open the chip stays out of the way. */
    var suppressed=false;set(v){field=v;refresh()}
    /** One row lower while the recording chip is under Locate. */
    var lowered=false;set(v){if(field!=v){field=v;(holder.layoutParams as? FrameLayout.LayoutParams)?.let{it.topMargin=dp(if(v)162 else 112);holder.layoutParams=it}}}
    init{
        mapHost.addView(holder,FrameLayout.LayoutParams(-1,-2,Gravity.TOP).apply{topMargin=dp(112);marginStart=dp(64);marginEnd=dp(54)})
        chip.setOnClickListener{if(card.visibility==View.VISIBLE)card.visibility=View.GONE else{fillCard();card.visibility=View.VISIBLE}}
        AvalancheFeed.listen{refresh()}
        refresh()
    }
    fun refresh(){
        val on=loader.mapSettings.state.avalanche
        if(on)AvalancheFeed.want(activity)
        val data=AvalancheFeed.data
        val ratings=if(on&&data!=null)data.regions.map{it.id to data.rating(it)}else emptyList()
        if(ratings!=shownRatings){shownRatings=ratings
            layers.avalancheRegions=if(on&&data!=null)data.regions.map{it.area to Avalanche.colour(data.rating(it))}else emptyList()}
        val centre=Coordinate(terrain.longitude,terrain.latitude)
        val r=if(on&&!suppressed)data?.regionAt(centre)else null
        if(r==null){chip.visibility=View.GONE;card.visibility=View.GONE;region=null;return}
        val rating=data!!.rating(r)
        if(region?.id!=r.id)card.visibility=View.GONE
        region=r
        dot.background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(Avalanche.colour(rating));setStroke(dp(1),Color.argb(90,0,0,0))}
        val text="${r.title} · ${if(rating>0)Avalanche.name(rating)else "No current forecast"}"
        if(label.text.toString()!=text){label.text=text;chip.contentDescription="Avalanche advisory: $text. Tap for altitude bands."}
        chip.visibility=View.VISIBLE
        if(card.visibility==View.VISIBLE)fillCard()
    }
    private fun fillCard(){
        val r=region?:return;val f=AvalancheFeed.data?.forecast(r)
        card.removeAllViews()
        card.addView(TextView(activity).apply{text="AVALANCHE ADVISORY · ${r.title.uppercase()}";textSize=10.5f;setTextColor(NativeUi.muted);letterSpacing=.04f})
        if(f==null||!f.current()){
            card.addView(NativeUi.text(activity,"No forecast is current for this region. Forecasts are issued in the snow season.",13f).apply{setPadding(0,dp(6),0,dp(2))})
        }else for((i,b) in f.bands.withIndex()){
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(5),0,dp(1))}
            row.addView(NativeUi.text(activity,b.label(i),13.5f),LinearLayout.LayoutParams(0,-2,1f))
            if(b.rating>0)row.addView(View(activity).apply{background=android.graphics.drawable.GradientDrawable().apply{shape=android.graphics.drawable.GradientDrawable.OVAL;setColor(Avalanche.colour(b.rating));setStroke(dp(1),Color.argb(90,0,0,0))}},LinearLayout.LayoutParams(dp(11),dp(11)).apply{marginEnd=dp(6)})
            row.addView(NativeUi.text(activity,if(b.rating>0)"${b.rating} ${Avalanche.name(b.rating)}" else if(b.description.contains("snow",true))"No snow" else "No rating",13.5f).apply{if(b.rating==0)setTextColor(NativeUi.muted)},LinearLayout.LayoutParams(dp(128),-2))
            card.addView(row)
        }
        f?.dangers?.firstOrNull()?.takeIf{f.current()}?.let{d->card.addView(NativeUi.text(activity,d.lineSequence().first(),12.5f).apply{setTextColor(NativeUi.muted);maxLines=3;ellipsize=TextUtils.TruncateAt.END;setPadding(0,dp(6),0,0)})}
        card.addView(TextView(activity).apply{text=(f?.let{AvalancheFeed.issued(it)+" · "}?:"")+"avalanche.net.nz ›";textSize=12f;setTextColor(NativeUi.link);setPadding(0,dp(8),0,0)
            isClickable=true;setOnClickListener{AvalancheFeed.open(activity,r.page)}})
    }
}

/** On a track's or route's summary: today's danger where the line enters a rated region,
 * and whether it reaches the band rated. Hidden when no region on the line is rated. */
internal class AvalancheNotice(private val activity:Activity){
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    val view=NativeUi.column(activity).apply{setPadding(dp(12),dp(10),dp(12),dp(10));visibility=View.GONE}
    private var line:List<Coordinate> = emptyList();private var highest:Double?=null
    /** Whether a warning is showing; [onChange] when that or its text changes. */
    var shown=false;private set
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
        if(rated==null){view.visibility=View.GONE;if(shown){shown=false;onChange()};return}
        val (region,f)=rated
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
