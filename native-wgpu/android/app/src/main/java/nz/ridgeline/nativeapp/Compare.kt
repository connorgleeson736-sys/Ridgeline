package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.Context
import android.graphics.*
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.*

/** Compare (as the website's compare.js): the elevation profiles of walks, tracks, Te Araroa
 * sections and routes, or sections of them, on one distance and height scale, with their
 * figures side by side. What is compared is kept on the phone. */
internal object CompareStore {
    data class Item(val id:String,val name:String,val kind:String,val points:List<Coordinate>,val a:Double?,val b:Double?){
        val section get()=if(a!=null&&b!=null)a to b else null
    }
    const val MAX=6
    const val MIN_SECTION=60.0
    val COLOURS=intArrayOf(Color.rgb(192,97,47),Color.rgb(47,111,209),Color.rgb(46,154,91),Color.rgb(138,79,200),Color.rgb(196,62,120),Color.rgb(40,150,160))
    private val listeners=LinkedHashSet<()->Unit>()
    fun listen(l:()->Unit){listeners.add(l)}
    fun unlisten(l:()->Unit){listeners.remove(l)}
    private fun changed(){for(l in listeners.toList())l()}
    private fun prefs(c:Context)=c.getSharedPreferences("compare",0)
    fun items(c:Context):List<Item> = runCatching{
        val a=JSONArray(prefs(c).getString("items","[]"));(0 until a.length()).mapNotNull{i->val o=a.getJSONObject(i)
            val p=o.getJSONArray("points");val pts=(0 until p.length()).mapNotNull{k->val x=p.getJSONArray(k);runCatching{Coordinate(x.getDouble(0),x.getDouble(1))}.getOrNull()}
            if(pts.size<2)null else Item(o.getString("id"),o.optString("name","Track"),o.optString("kind","Track"),pts,
                if(o.has("a")&&!o.isNull("a"))o.getDouble("a")else null,if(o.has("b")&&!o.isNull("b"))o.getDouble("b")else null)}
    }.getOrDefault(emptyList())
    fun count(c:Context)=items(c).size
    fun save(c:Context,list:List<Item>){
        val a=JSONArray()
        for(it in list.take(MAX))a.put(JSONObject().apply{put("id",it.id);put("name",it.name);put("kind",it.kind)
            put("points",JSONArray().apply{for(p in it.points)put(JSONArray().put(p.longitude).put(p.latitude))})
            put("a",it.a?:JSONObject.NULL);put("b",it.b?:JSONObject.NULL)})
        prefs(c).edit().putString("items",a.toString()).apply();changed()
    }
    /** At most ~1500 points kept (a long Te Araroa section has many more). */
    fun thin(line:List<Coordinate>):List<Coordinate>{
        val step=max(1,ceil(line.size/1500.0).toInt())
        val out=line.filterIndexed{i,_->i%step==0}.toMutableList();if(out.last()!=line.last())out.add(line.last());return out
    }
    enum class Added{ADDED,ALREADY,FULL}
    fun add(c:Context,name:String,kind:String,line:List<Coordinate>,range:Pair<Double,Double>?):Added{
        val list=items(c).toMutableList()
        // A and B as dragged: B before A runs the section in reverse.
        val r=range?.let{(x,y)->if(abs(y-x)>=MIN_SECTION)x to y else null}
        val pts=thin(line)
        if(list.any{it.name==name&&it.points.size==pts.size&&it.points.first()==pts.first()&&it.a==r?.first&&it.b==r?.second})return Added.ALREADY
        if(list.size>=MAX)return Added.FULL
        list.add(Item(java.util.UUID.randomUUID().toString().take(8),name,kind,pts,r?.first,r?.second));save(c,list);return Added.ADDED
    }
    fun remove(c:Context,id:String)=save(c,items(c).filter{it.id!=id})
    fun setSection(c:Context,id:String,a:Double?,b:Double?)=save(c,items(c).map{if(it.id==id)it.copy(a=a?.roundToInt()?.toDouble(),b=b?.roundToInt()?.toDouble())else it})
    fun clear(c:Context)=save(c,emptyList())
    /** The samples of [range] of a line's profile, measured from A: with B before A, run in reverse. */
    fun part(samples:List<NativeGeo.ProfilePoint>,range:Pair<Double,Double>?):List<NativeGeo.ProfilePoint>{
        val (from,to)=range?:return samples
        if(samples.size<2)return samples
        val a=min(from,to);val b=max(from,to)
        val first=NativeGeo.profileAt(samples,a)?:return samples;val last=NativeGeo.profileAt(samples,b)?:return samples
        val forward=listOf(first)+samples.filter{it.distance>a&&it.distance<b}+last
        return (if(from>to)forward.asReversed()else forward).map{it.copy(distance=abs(it.distance-from))}
    }
}

/** Every compared profile on one scale: overlaid, with the same distance and height axes;
 * touch or drag to read each height (and grade) at the same distance; pinch to zoom,
 * double-tap to show all. */
internal class CompareChartView(context:Context):View(context){
    class Series(val name:String,val colour:Int,val samples:List<NativeGeo.ProfilePoint>)
    private var series=emptyList<Series>()
    var align=false;set(v){field=v;invalidate()}
    var onInspect:(Double?)->Unit={}
    private val density=resources.displayMetrics.density
    private val scaled=resources.displayMetrics.scaledDensity
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG);private val text=Paint(Paint.ANTI_ALIAS_FLAG)
    private var cursor:Double?=null
    private var v0=0.0;private var v1=0.0
    private var pinching=false;private var anchorA=0.0;private var anchorB=0.0;private var lastTapAt=0L;private var lastTapX=0f
    /** A drag is the graph's once it moves sideways; up or down it scrolls the bar (the parent takes it). */
    private var downX=0f;private var downY=0f;private var held=false
    private val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop
    private val left get()=44*density
    private val right get()=max(left+1,width-12*density)
    private val top get()=22*density
    private val bottom get()=max(top+1,height-30*density)
    val total get()=max(1.0,series.maxOfOrNull{it.samples.lastOrNull()?.distance?:0.0}?:1.0)
    private val zoomed get()=v1>v0
    private val lo get()=if(zoomed)v0 else 0.0
    private val hi get()=if(zoomed)v1 else total
    private fun distanceAt(px:Float)=lo+((px-left)/(right-left)).coerceIn(0f,1f)*(hi-lo)
    init{isFocusable=true;contentDescription="Elevation profiles on one scale. Touch to read each height at the same distance; pinch to zoom, double-tap to show all."}
    fun set(value:List<Series>){series=value;if(zoomed&&v1>total){v0=0.0;v1=0.0};invalidate()}
    private fun base(s:Series)=if(align)s.samples.firstOrNull{it.height!=null}?.height?:0.0 else 0.0
    private fun step(range:Double,n:Int)=Axis.step(range,n)
    private fun comma(v:Double)=String.format(java.util.Locale.ROOT,"%,d",v.roundToInt().let{if(it==0)0 else it})
    private fun heightAt(s:List<NativeGeo.ProfilePoint>,d:Double):Double?{if(s.isEmpty()||d<s.first().distance||d>s.last().distance)return null;return NativeGeo.profileAt(s,d)?.height}
    override fun onDraw(canvas:Canvas){
        canvas.drawColor(NativeUi.paper)
        text.textSize=10*scaled;text.color=NativeUi.muted;text.textAlign=Paint.Align.LEFT
        canvas.drawText(if(align)"Height gained (m)" else "Elevation (m)",left,13*density,text)
        val km=total>=1000
        text.textAlign=Paint.Align.CENTER;canvas.drawText(if(km)"Distance (km)" else "Distance (m)",(left+right)/2,height-3*density,text)
        val shown=series.filter{s->s.samples.any{it.height!=null}}
        if(shown.isEmpty()){text.textSize=12*scaled;canvas.drawText(if(series.isEmpty())"Nothing to compare yet" else "Getting the heights…",width/2f,height/2f,text);return}
        var min=Double.MAX_VALUE;var max=-Double.MAX_VALUE
        for(s in shown){val o=base(s);for(p in s.samples){val h=p.height?:continue;if(p.distance<lo||p.distance>hi)continue;min=min(min,h-o);max=max(max,h-o)}}
        if(min>max){min=0.0;max=1.0}
        val pad=max(15.0,(max-min)*.06);val low=min-pad;val high=max+pad;val hStep=step(high-low,4)
        fun x(d:Double)=(left+(d-lo)/max(1e-6,hi-lo)*(right-left)).toFloat()
        fun y(h:Double)=(bottom-(h-low)/(high-low)*(bottom-top)).toFloat()
        // Grid and axes.
        paint.style=Paint.Style.STROKE;paint.strokeWidth=.7f*density;paint.pathEffect=DashPathEffect(floatArrayOf(3*density,4*density),0f);paint.color=NativeUi.line
        text.textAlign=Paint.Align.RIGHT;text.textSize=10*scaled
        var h=ceil(low/hStep)*hStep
        while(h<=high+1e-6){val yy=y(h);canvas.drawLine(left,yy,right,yy,paint);canvas.drawText((if(align&&h>0.5)"+" else "")+comma(h),left-6*density,yy+3.5f*density,text);h+=hStep}
        paint.pathEffect=null
        val dStep=step(hi-lo,max(2,min(5,((right-left)/(70*density)).toInt())))
        text.textAlign=Paint.Align.CENTER
        var d=ceil(lo/dStep)*dStep
        while(d<=hi+1e-6){canvas.drawText(if(km)Axis.kilometres(d,dStep)else"${d.roundToInt()}",x(d),bottom+16*density,text);d+=dStep}
        paint.color=Color.rgb(167,178,168);canvas.drawLine(left,bottom,right,bottom,paint);canvas.drawLine(left,top,left,bottom,paint)
        canvas.save();canvas.clipRect(left,top-2*density,right+2*density,bottom)
        for(s in shown){val o=base(s);val path=Path();val fill=Path();var pen=false;var lastX=0f
            for(p in RouteProfile.chartSamples(s.samples)){val ph=p.height
                if(ph==null){if(pen){fill.lineTo(lastX,bottom);fill.close()};pen=false;continue}
                val px=x(p.distance);val py=y(ph-o)
                if(pen){path.lineTo(px,py);fill.lineTo(px,py)}else{path.moveTo(px,py);fill.moveTo(px,bottom);fill.lineTo(px,py)}
                lastX=px;pen=true}
            if(pen){fill.lineTo(lastX,bottom);fill.close()}
            if(shown.size==1){paint.style=Paint.Style.FILL;paint.color=(s.colour and 0xFFFFFF) or 0x26000000;canvas.drawPath(fill,paint)}
            paint.style=Paint.Style.STROKE;paint.strokeWidth=2*density;paint.strokeJoin=Paint.Join.ROUND;paint.color=s.colour;canvas.drawPath(path,paint)}
        canvas.restore()
        // The readout: the line and a dot on each; the figures go to the strip under the graph.
        val c=cursor?.takeIf{it in lo..hi};if(c==null){readout(null,emptyList());return}
        val px=x(c);paint.style=Paint.Style.STROKE;paint.strokeWidth=density;paint.color=NativeUi.ink;canvas.drawLine(px,top,px,bottom,paint)
        val rows=ArrayList<Readout>()
        for(s in shown){val ph=heightAt(s.samples,c);val o=base(s)
            if(ph!=null){paint.style=Paint.Style.FILL;paint.color=s.colour;canvas.drawCircle(px,y(ph-o),4.5f*density,paint);paint.style=Paint.Style.STROKE;paint.strokeWidth=1.5f*density;paint.color=NativeUi.paper;canvas.drawCircle(px,y(ph-o),4.5f*density,paint)}
            val g=if(ph==null)null else NativeGeo.grade(s.samples,c)
            rows.add(Readout(s.colour,s.name,if(ph==null)"ended" else (if(align)(if(ph-o>=0)"+" else "")+comma(ph-o) else comma(ph))+" m",g?.let{(if(it>0)"+" else if(it<0)"−" else "")+"${abs(it).roundToInt()}%"}?:""))}
        readout(if(km)String.format(java.util.Locale.ROOT,"%.1f km",c/1000)else"${c.roundToInt()} m",rows)
    }
    /** One line's figures at the cursor, for the strip under the graph. */
    data class Readout(val colour:Int,val name:String,val height:String,val grade:String)
    /** The figures at the cursor (null: none), to the strip under the graph; posted (not from inside a draw). */
    var onReadout:(String?,List<Readout>)->Unit={_,_->}
    private var lastReadout:Pair<String?,List<Readout>>?=null
    private fun readout(at:String?,rows:List<Readout>){val now=at to rows;if(now==lastReadout)return;lastReadout=now;post{onReadout(at,rows)}}
    private fun inspect(d:Double?){cursor=d;onInspect(d);invalidate()}
    override fun onTouchEvent(e:MotionEvent):Boolean{
        if(series.isEmpty()||width==0)return false
        when(e.actionMasked){
            MotionEvent.ACTION_DOWN->{downX=e.x;downY=e.y;held=false;pinching=false}
            MotionEvent.ACTION_POINTER_DOWN->if(e.pointerCount==2){held=true;parent.requestDisallowInterceptTouchEvent(true);pinching=true;if(!zoomed){v0=0.0;v1=total};anchorA=distanceAt(e.getX(0));anchorB=distanceAt(e.getX(1));inspect(null)}
            MotionEvent.ACTION_MOVE->{
                if(pinching){if(e.pointerCount<2)return true
                    val xa=e.getX(0);val xb=e.getX(1);if(abs(xb-xa)<8*density||anchorA==anchorB)return true
                    val span=((anchorB-anchorA)*(right-left)/(xb-xa)).takeIf{it>0}?:return true
                    val s=span.coerceIn(min(total,ElevationProfileView.MIN_SPAN),total)
                    if(s>=total*.999){v0=0.0;v1=0.0}else{v0=(anchorA-(xa-left)/(right-left)*s).coerceIn(0.0,total-s);v1=v0+s}
                    invalidate();return true}
                if(!held){val dx=abs(e.x-downX);val dy=abs(e.y-downY)
                    // Sideways first: the graph holds the drag. Up or down: left to the scroll.
                    if(dx>slop*.5f&&dx>dy*1.2f){held=true;parent.requestDisallowInterceptTouchEvent(true)}else return true}
                inspect(distanceAt(e.x))}
            MotionEvent.ACTION_UP->{parent.requestDisallowInterceptTouchEvent(false)
                if(pinching){pinching=false;return true}
                val now=android.os.SystemClock.uptimeMillis()
                if(zoomed&&now-lastTapAt<300&&abs(e.x-lastTapX)<30*density){lastTapAt=0;v0=0.0;v1=0.0;inspect(null);return true}
                // A tap (no drag) reads the graph where it was tapped.
                if(!held)inspect(distanceAt(e.x))
                held=false;lastTapAt=now;lastTapX=e.x;performClick()}
            MotionEvent.ACTION_CANCEL->{pinching=false;held=false;parent.requestDisallowInterceptTouchEvent(false)}
        };return true
    }
    override fun performClick():Boolean{super.performClick();return true}
}

/** A downward chevron (a compare row that opens; turned up while open). */
internal class DownChevron(context:Context,colour:Int):Drawable(){
    private val density=context.resources.displayMetrics.density
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeWidth=2f*density;strokeCap=Paint.Cap.ROUND;strokeJoin=Paint.Join.ROUND;color=colour}
    override fun getIntrinsicWidth()=(20*density).toInt();override fun getIntrinsicHeight()=(20*density).toInt()
    override fun draw(canvas:Canvas){val b=bounds;val cx=b.exactCenterX();val cy=b.exactCenterY();val w=6*density;val h=3.5f*density
        canvas.drawPath(Path().apply{moveTo(cx-w,cy-h);lineTo(cx,cy+h);lineTo(cx+w,cy-h)},paint)}
    override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:ColorFilter?){}
    @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
}

/** A small elevation-graph mark (the map's Compare button). */
internal class CompareIcon(private val context:Context):Drawable(){
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeJoin=Paint.Join.ROUND;strokeCap=Paint.Cap.ROUND}
    override fun getIntrinsicWidth()=NativeUi.dp(context,20);override fun getIntrinsicHeight()=NativeUi.dp(context,20)
    override fun draw(canvas:Canvas){
        val b=bounds;val u=b.width()/24f;val x=b.left.toFloat();val y=b.top.toFloat()
        paint.strokeWidth=1.8f*u
        fun path(vararg p:Float)=Path().apply{moveTo(x+p[0]*u,y+p[1]*u);var i=2;while(i<p.size){lineTo(x+p[i]*u,y+p[i+1]*u);i+=2}}
        paint.color=NativeUi.ink;canvas.drawPath(path(3f,19f,9f,9f,13f,14f,16f,10f,21f,19f),paint)
        paint.color=(NativeUi.ink and 0xFFFFFF) or 0x73000000;canvas.drawPath(path(3f,14f,8f,8f,13f,11f,21f,4f),paint)
    }
    override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:ColorFilter?){}
    @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
}

/** The compare bar: a bottom bar as the route's (NativeSheet: it slides between its stops,
 * a fling carries it on, the map stays live above it). Its compact stop shows the
 * chart, raised it shows each line's figures too. Back (top left) returns to the page Compare
 * was opened from; × closes it. */
internal class ComparePanel(private val activity:Activity,root:FrameLayout,private val mapHost:FrameLayout,private val loader:TileLoader,private val terrain:TerrainView){
    /** Saved routes for "+ Add route" (name, then its points, loaded on demand). */
    var savedRoutes:()->List<RouteSummary> ={emptyList()}
    var loadRoute:(String,(SavedRoute?)->Unit)->Unit={_,cb->cb(null)}
    /** The map's controls ride the bar's top edge; framing uses the map above it. */
    var onMapCover:(Int)->Unit={}
    var onMapInset:(Int)->Unit={}
    /** Closed by its × (not by Back, nor by another bar opening). */
    var onClosed:()->Unit={}
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    val sheet=NativeSheet(root,mapHost,"compare")
    var showing=false;private set
    private var editing:String?=null
    private var back:(()->Unit)?=null
    private var align=activity.getSharedPreferences("compare",0).getBoolean("align",false)
    private val profiles=HashMap<String,List<NativeGeo.ProfilePoint>>()
    private val pending=HashSet<String>()
    private val refresh:()->Unit={if(showing)render()}
    private val alignSwitch=Switch(activity).apply{text="Line up starts";textSize=13f;setTextColor(NativeUi.ink);isChecked=align;switchPadding=dp(8)
        setOnCheckedChangeListener{_,on->align=on;activity.getSharedPreferences("compare",0).edit().putBoolean("align",on).apply();chart.align=on}}
    private val chart=CompareChartView(activity).apply{this.align=this@ComparePanel.align;onInspect={d->showDots(d)};onReadout={at,rows->showReadout(at,rows)}}
    /** Under the graph: the distance, then each line's height and grade there (the graph stays clear). */
    private val strip=TextView(activity).apply{textSize=12.5f;setTextColor(NativeUi.muted);maxLines=2;setPadding(0,dp(6),0,dp(2));text="Touch the graph to read each height"}
    private fun showReadout(at:String?,rows:List<CompareChartView.Readout>){
        if(at==null){strip.text="Touch the graph to read each height";strip.contentDescription=null;return}
        val t=android.text.SpannableStringBuilder()
        fun add(text:String,vararg spans:Any){val start=t.length;t.append(text);for(sp in spans)t.setSpan(sp,start,t.length,android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)}
        add(at,android.text.style.ForegroundColorSpan(NativeUi.ink))
        for(r in rows){add("   ");add("● ",android.text.style.ForegroundColorSpan(r.colour))
            add(r.height,android.text.style.ForegroundColorSpan(NativeUi.ink),android.text.style.StyleSpan(Typeface.BOLD))
            if(r.grade.isNotEmpty())add(" "+r.grade)}
        strip.text=t;strip.contentDescription="$at from start. "+rows.joinToString(". "){"${it.name}: ${it.height}"+(if(it.grade.isNotEmpty())", ${it.grade}" else "")}
    }
    private val empty=NativeUi.text(activity,"Open a walk, track, Te Araroa section or route and tap Compare to add it here. To compare part of one, drag across its elevation graph first: the button becomes Compare section.",12.5f).apply{setTextColor(NativeUi.muted);setLineSpacing(0f,1.15f)}
    private val rows=NativeUi.column(activity)
    private val actions=LinearLayout(activity)
    private val clearButton=NativeUi.button(activity,"Clear"){CompareStore.clear(activity)}
    private var series=ArrayList<CompareChartView.Series>()
    private var lastAny:Boolean?=null
    /** A search result: [line] reads its line (null: its page opens instead, with [open]). */
    class Hit(val name:String,val detail:String,val kind:String,val line:((List<Coordinate>?)->Unit)->Unit,val open:()->Unit)
    /** Walks, Te Araroa sections and saved routes matching a query (run off the main thread). */
    var search:(String,Coordinate,List<RouteSummary>)->List<Hit> ={_,_,_->emptyList()}
    private val searchJobs=java.util.concurrent.Executors.newSingleThreadExecutor{Thread(it,"ridgeline-compare-search").apply{isDaemon=true}}
    private val main=android.os.Handler(android.os.Looper.getMainLooper())
    private var query="";private var hits=emptyList<Hit>();private val adding=HashSet<String>()
    private val searchRun=Runnable{runSearch()}
    /** The results float over the bar's content (the graph stays put), under the box. */
    private val results=NativeUi.column(activity).apply{visibility=View.GONE;elevation=NativeUi.dp(activity,8).toFloat();clipToOutline=true;isClickable=true
        background=GradientDrawable().apply{setColor(NativeUi.paper);cornerRadius=NativeUi.dp(activity,12).toFloat();setStroke(NativeUi.dp(activity,1),NativeUi.line)}}
    /** The bar's content, under the floating results. */
    private val body=NativeUi.column(activity)
    private val field=EditText(activity).apply{
        hint="Search walks, tracks and routes";textSize=14f;setSingleLine();imeOptions=android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH
        setTextColor(NativeUi.ink);setHintTextColor(NativeUi.hint);setPadding(dp(12),0,dp(12),0)
        background=NativeUi.background(activity,NativeUi.chip,10,true);contentDescription="Search walks, tracks and routes to compare"
        setOnEditorActionListener{_,_,_->hideKeyboard();true}
        setOnFocusChangeListener{_,on->if(on)away=false;showHits()}
        addTextChangedListener(object:android.text.TextWatcher{
            override fun beforeTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
            override fun onTextChanged(t:CharSequence?,a:Int,b:Int,c:Int){}
            override fun afterTextChanged(t:android.text.Editable?){query=t?.toString().orEmpty();away=false;main.removeCallbacks(searchRun);main.postDelayed(searchRun,150)}
        })
    }
    /** Closing the keyboard keeps the text and the results (to scroll and pick from); a tap
     * elsewhere in the bar puts them away, the text kept (back on a tap in the box). */
    private var away=false
    /** The keyboard's height over the bar while typing (the bar is raised and its content kept above it). */
    private var typing=0
    private fun hideKeyboard(){(activity.getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).hideSoftInputFromWindow(field.windowToken,0);field.clearFocus()}
    /** A search is under way (no "no match" until it has answered). */
    private var searching=false
    private fun runSearch(){
        val q=query.trim()
        if(q.isEmpty()){searching=false;hits=emptyList();showHits();return}
        val near=terrain.cameraPose.let{Coordinate(it.longitude,it.latitude)};val routes=savedRoutes()
        searching=true;if(hits.isEmpty())showHits()
        searchJobs.execute{val found=runCatching{search(q,near,routes)}.getOrDefault(emptyList());main.post{if(query.trim()==q&&showing){searching=false;hits=found;showHits()}}}
    }
    /** The results under the box: each with + Add (Adding… while its line is read, ✓ Added once in). */
    private fun showHits(){
        results.removeAllViews()
        // Shown while the box is in use, or while one is being added.
        if(query.isBlank()||(away&&adding.isEmpty())){results.visibility=View.GONE;placeField();return}
        results.visibility=View.VISIBLE;placeField()
        if(hits.isEmpty()){results.addView(NativeUi.text(activity,if(searching)"Searching…" else "No walks, Te Araroa sections or saved routes match",12.5f).apply{setTextColor(NativeUi.muted);setPadding(dp(12),dp(10),dp(12),dp(10))});return}
        val list=CompareStore.items(activity)
        val card=results
        for((k,h) in hits.take(fits()).withIndex()){
            if(k>0)card.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
            val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(dp(12),dp(7),dp(8),dp(7))}
            val text=NativeUi.column(activity)
            text.addView(NativeUi.text(activity,h.name,14f).apply{maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
            if(h.detail.isNotBlank())text.addView(NativeUi.text(activity,h.detail,11.5f).apply{setTextColor(NativeUi.detail);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END})
            row.addView(text,LinearLayout.LayoutParams(0,-2,1f))
            val inList=list.any{it.name==h.name};val busy=h.name in adding
            val b=NativeUi.button(activity,if(inList)"✓ Added" else if(busy)"Adding…" else "+ Add",primary=inList){add(h)}.apply{textSize=12f;isEnabled=!inList&&!busy;contentDescription=if(inList)"${h.name} added" else "Add ${h.name}"}
            row.addView(b,LinearLayout.LayoutParams(-2,dp(36)).apply{marginStart=dp(8)})
            card.addView(row,LinearLayout.LayoutParams(-1,-2))
        }
    }
    /** The box above the cards; while in use (typing, or its results up) at the top of the bar,
     * the graph moved under it (the box itself never leaves: it keeps the keyboard). */
    private fun placeField(){
        val up=field.hasFocus()||results.visibility==View.VISIBLE
        val above=listOf(chart,strip,empty)
        if(up==(body.indexOfChild(field)==0))return
        for(v in above)body.removeView(v)
        val at=if(up)1 else 0
        for((k,v) in above.withIndex())body.addView(v,at+k)
        if(up)sheet.scrollToTop()
    }
    /** Results that fit between the box and the keyboard (or the bar's foot): 8 at most, 2 at least. */
    private fun fits():Int{
        val room=sheet.panel.layoutParams.height.takeIf{it>0}?.let{it-sheet.panel.paddingBottom-dp(NativeSheet.GRIP_DP)-dp(60)}?:return 8
        return (room/dp(54)).coerceIn(2,8)
    }
    private fun add(h:Hit){
        adding.add(h.name);showHits();hideKeyboard()
        h.line{points->
            adding.remove(h.name)
            if(points==null||points.size<2){showHits();Popups.toast(activity,"Opening ${h.name}: tap Compare once its line shows.");h.open();return@line}
            // In: the box clears and the results close, the new line on the graph.
            hits=emptyList();field.setText("");added(CompareStore.add(activity,h.name,h.kind,points,null));if(showing)showHits()
        }
    }
    init{
        sheet.title("Compare")
        terrain.onDots={_,positions->placeDots(positions)}
        sheet.tallStop=true
        sheet.onClose={hide(true)}
        sheet.onCover={onMapCover(it)};sheet.onInset={onMapInset(it)}
        // The compact stop: the chart (or the hint, with nothing compared).
        sheet.compactContent={if(chart.visibility==View.VISIBLE)dp(CHART_DP)+dp(8)+max(strip.height,dp(28))+dp(16) else empty.height+dp(48)+actions.height+dp(16)}
        // Search at the top of the bar: walks, Te Araroa sections and saved routes to add.
        val layer=object:FrameLayout(activity){
            override fun onInterceptTouchEvent(e:MotionEvent):Boolean{
                // A touch outside the box and its results puts the results away (the text stays).
                if(e.actionMasked==MotionEvent.ACTION_DOWN&&results.visibility==View.VISIBLE&&!inside(results,e)&&!inside(field,e)){away=true;hideKeyboard();showHits()}
                return false}
            private fun inside(v:View,e:MotionEvent):Boolean{val r=android.graphics.Rect();v.getHitRect(r);var p=v.parent as? View
                while(p!=null&&p!==this){r.offset(p.left,p.top);p=p.parent as? View};return r.contains(e.x.toInt(),e.y.toInt())}
        }.apply{clipChildren=false;clipToPadding=false}
        layer.addView(body,FrameLayout.LayoutParams(-1,-2))
        layer.addView(results,FrameLayout.LayoutParams(-1,-2).apply{topMargin=dp(48)})
        sheet.content.addView(layer,LinearLayout.LayoutParams(-1,-2))
        // The results sit just under the box, wherever it is.
        body.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->val lp=results.layoutParams as FrameLayout.LayoutParams;val y=field.bottom+dp(6);if(lp.topMargin!=y){lp.topMargin=y;results.layoutParams=lp}}
        sheet.panel.setOnApplyWindowInsetsListener{v,insets->
            if(android.os.Build.VERSION.SDK_INT>=30){
                val lift=max(0,insets.getInsets(android.view.WindowInsets.Type.ime()).bottom-insets.getInsets(android.view.WindowInsets.Type.systemBars()).bottom)
                if(lift!=typing){typing=lift;v.setPadding(0,0,0,lift)
                    // Typing: up to full height, so the box and its results sit above the keyboard.
                    if(lift>0&&showing&&!sheet.tall()){sheet.settle(3)}
                    v.post{showHits()}}
            }
            insets}
        // "Line up starts" in the name row, the × above it by the handle (as on the track bar).
        sheet.aside(alignSwitch)
        body.addView(chart,LinearLayout.LayoutParams(-1,dp(CHART_DP)).apply{topMargin=dp(8)})
        // A little more graph at the top stop.
        sheet.onLevel={l->val h=dp(if(l>=3)CHART_TALL_DP else CHART_DP);val lp=chart.layoutParams;if(lp.height!=h){lp.height=h;chart.layoutParams=lp}}
        body.addView(strip,LinearLayout.LayoutParams(-1,-2))
        body.addView(empty,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(4)})
        // Search above the cards; while in use it moves to the top (placeField).
        body.addView(field,LinearLayout.LayoutParams(-1,dp(40)).apply{topMargin=dp(8)})
        body.addView(rows,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8)})
        val addButton=NativeUi.button(activity,"+ Add"){}
        addButton.setOnClickListener{addMenu(addButton)}
        actions.addView(addButton,LinearLayout.LayoutParams(-2,dp(40)))
        actions.addView(clearButton,LinearLayout.LayoutParams(-2,dp(40)).apply{marginStart=dp(8)})
        body.addView(actions,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(8);bottomMargin=dp(8)})
    }
    /** The compared lines to highlight on the map (empty when the bar closes). */
    var onLines:(List<List<Coordinate>>)->Unit={}
    /** Opens the bar (or brings it up to date); [back]: the page it was opened from. */
    fun show(back:(()->Unit)?){
        this.back=back
        if(back!=null)sheet.backTo("Back"){val b=this.back;this.back=null;hide(false);b?.invoke()}
        if(!showing){showing=true;CompareStore.listen(refresh);sheet.show(true)}
        render()
        val lines=CompareStore.items(activity).flatMap{it.points}
        if(lines.size>=2)terrain.post{terrain.focus(lines,animate=true)}
    }
    /** Closes the bar; [byUser]: its × (onClosed runs), not another bar taking its place. */
    fun hide(byUser:Boolean){
        if(!showing)return
        showing=false;commit=null;editing=null;back=null;CompareStore.unlisten(refresh);hideKeyboard();field.setText("");sheet.show(false)
        terrain.inspect(null);showDots(null);terrain.rangeMarkers(emptyList());onLines(emptyList())
        if(byUser)onClosed()
    }
    /** Android's Back: a raised bar comes down a stop, then Back (or ×) as its arrow does. */
    fun back():Boolean{
        if(!showing)return false
        if(sheet.lower())return true
        val b=back;if(b!=null){back=null;hide(false);b()}else hide(true)
        return true
    }
    /** The graph's cursor on the map: a dot on every line that reaches that distance, in its colour. */
    private var dotColours=emptyList<Int>()
    private val dotViews=ArrayList<View>()
    private fun showDots(d:Double?){
        val hits=if(d==null)emptyList() else series.filter{it.samples.size>=2&&d<=it.samples.last().distance}.mapNotNull{s->NativeGeo.profileAt(s.samples,d)?.point?.let{it to s.colour}}
        dotColours=hits.map{it.second};terrain.dots(hits.map{it.first})
    }
    private fun placeDots(positions:FloatArray){
        while(dotViews.size<dotColours.size)dotViews.add(View(activity).also{v->v.visibility=View.GONE;mapHost.addView(v,1,FrameLayout.LayoutParams(dp(14),dp(14)))})
        for((i,v) in dotViews.withIndex()){
            val shown=i<dotColours.size&&i*3+2<positions.size&&positions[i*3+2]>0f
            v.visibility=if(shown)View.VISIBLE else View.GONE
            if(shown){v.background=GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(dotColours[i]);setStroke(dp(2),Color.WHITE)};v.translationX=positions[i*3]-dp(7);v.translationY=positions[i*3+1]-dp(7)-terrain.topExtra}
        }
    }
    private fun profile(it:CompareStore.Item){
        if(profiles.containsKey(it.id)||!pending.add(it.id))return
        loader.compareProfile(it.points){values->pending.remove(it.id);if(values.isNotEmpty())profiles[it.id]=values;if(showing)render()}
    }
    private fun render(){
        val list=CompareStore.items(activity)
        val any=list.isNotEmpty()
        onLines(list.map{it.points})
        empty.visibility=if(any)View.GONE else View.VISIBLE
        for(v in listOf(chart,alignSwitch,strip,clearButton))v.visibility=if(any)View.VISIBLE else View.GONE
        if(editing!=null&&list.none{it.id==editing}){editing=null;commit=null}
        series=ArrayList(list.mapIndexed{i,it->CompareChartView.Series(it.name,CompareStore.COLOURS[i%CompareStore.COLOURS.size],profiles[it.id]?.let{p->CompareStore.part(p,it.section)}?:emptyList())})
        chart.set(series)
        rows.removeAllViews()
        for((i,it) in list.withIndex()){rows.addView(row(it,i),LinearLayout.LayoutParams(-1,-2).apply{if(i>0)topMargin=dp(6)});if(profiles[it.id]==null)profile(it)}
        showHits()
        // The compact stop holds the chart, or the hint: placed again when that changes.
        if(lastAny!=any){lastAny=any;sheet.content.post{if(showing)sheet.refresh()}}
    }
    private fun metres(v:Double)=String.format(java.util.Locale.ROOT,"%,d m",v.roundToInt())
    private fun distance(m:Double)=if(m>=1000)String.format(java.util.Locale.ROOT,if(m>=10_000)"%.1f km" else "%.2f km",m/1000)else"${m.roundToInt()} m"
    private fun stats(samples:List<NativeGeo.ProfilePoint>):List<String>{
        if(samples.size<2)return listOf("…","…","…","…")
        val t=NativeGeo.totals(samples.map{it.height});val measured=samples.count{it.height!=null}>=2
        return listOf(distance(samples.last().distance),if(measured&&t.complete)metres(t.ascent)else"–",if(measured&&t.complete)metres(t.descent)else"–",t.high?.let(::metres)?:"–")
    }
    private fun cellText(label:String,value:String):CharSequence{
        val s=android.text.SpannableString("$label\n$value");s.setSpan(android.text.style.RelativeSizeSpan(.8f),0,label.length,0);s.setSpan(android.text.style.ForegroundColorSpan(NativeUi.muted),0,label.length,0);s.setSpan(android.text.style.RelativeSizeSpan(1.1f),label.length+1,s.length,0);return s}
    private fun statCell(label:String,value:String)=TextView(activity).apply{gravity=Gravity.CENTER;textSize=13f;setTextColor(NativeUi.ink);text=cellText(label,value)}
    /** A compared line: colour, name, figures; tapped, it opens to choose its section. Drawn
     * on the bar's own colour, as its graphs are. */
    private fun row(it:CompareStore.Item,i:Int):View{
        val open=editing==it.id
        val card=NativeUi.column(activity).apply{background=GradientDrawable().apply{setColor(NativeUi.paper);cornerRadius=dp(10).toFloat();setStroke(dp(1),if(open)NativeUi.muted else NativeUi.line)}}
        val head=NativeUi.column(activity).apply{setPadding(dp(10),dp(4),dp(4),dp(6));isClickable=true;background=NativeUi.pressable(activity,null)
            contentDescription="${it.name}: choose the section to compare";setOnClickListener{_->toggle(it.id)}}
        val line=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        line.addView(View(activity).apply{background=GradientDrawable().apply{shape=GradientDrawable.OVAL;setColor(CompareStore.COLOURS[i%CompareStore.COLOURS.size])}},LinearLayout.LayoutParams(dp(12),dp(12)).apply{marginEnd=dp(8)})
        line.addView(NativeUi.text(activity,it.name,14f).apply{setTypeface(null,Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END},LinearLayout.LayoutParams(0,-2,1f))
        line.addView(ImageView(activity).apply{setImageDrawable(DownChevron(activity,NativeUi.muted));rotation=if(open)180f else 0f;scaleType=ImageView.ScaleType.CENTER;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO},LinearLayout.LayoutParams(dp(32),dp(32)))
        line.addView(TextView(activity).apply{text="✕";textSize=15f;gravity=Gravity.CENTER;setTextColor(NativeUi.muted);background=NativeUi.pressable(activity,null);isClickable=true;contentDescription="Remove ${it.name}"
            setOnClickListener{_->if(editing==it.id){editing=null;commit=null};CompareStore.remove(activity,it.id)}},LinearLayout.LayoutParams(dp(36),dp(36)))
        head.addView(line,LinearLayout.LayoutParams(-1,-2))
        val samples=profiles[it.id]?.let{p->CompareStore.part(p,it.section)}?:emptyList()
        val figures=LinearLayout(activity).apply{isBaselineAligned=false}
        val values=stats(samples)
        val cells=LABELS.mapIndexed{k,l->statCell(l,values[k])}
        for((k,c) in cells.withIndex())figures.addView(c,LinearLayout.LayoutParams(0,-2,1f).apply{if(k>0)marginStart=dp(6)})
        head.addView(figures,LinearLayout.LayoutParams(-1,-2))
        card.addView(head,LinearLayout.LayoutParams(-1,-2))
        if(open)card.addView(editor(it,i,cells),LinearLayout.LayoutParams(-1,-2))
        return card
    }
    private fun toggle(id:String){
        val save=commit;commit=null
        editing=if(editing==id)null else id
        save?.invoke()
        render()
    }
    /** Saves the open row's section (set as it is chosen). */
    private var commit:(()->Unit)?=null
    private fun editor(it:CompareStore.Item,i:Int,cells:List<TextView>):View{
        val box=NativeUi.column(activity).apply{setPadding(dp(10),0,dp(10),dp(10))}
        box.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,dp(1)).apply{bottomMargin=dp(4)})
        var a=it.a;var b=it.b
        val profile=ElevationProfileView(activity)
        fun preview(){
            val full=profiles[it.id]?:return
            val part=CompareStore.part(full,if(a!=null&&b!=null)a!! to b!! else null)
            if(i<series.size){series[i]=CompareChartView.Series(series[i].name,series[i].colour,part);chart.set(ArrayList(series))}
            val v=stats(part);for(k in 0..3)cells[k].text=cellText(LABELS[k],v[k])
            val ends=profile.rangeEnds();terrain.rangeMarkers(if(ends!=null)listOf(ends.first,ends.second)else emptyList())
        }
        profile.onInspect={p,_->if(profile.rangeEnds()==null)terrain.inspect(p.point)}
        // A section shows A and B on the map: drop the cursor dot that sat on A.
        profile.onRange={s->val r=profile.ends();if(s==null||r==null){a=null;b=null}else{a=r.first;b=r.second;terrain.inspect(null)};preview()}
        profile.onLeave={terrain.inspect(null)}
        profiles[it.id]?.let{p->profile.data(p);val x=a;val y=b;if(x!=null&&y!=null)profile.choose(x,y)}
        box.addView(profile,LinearLayout.LayoutParams(-1,dp(180)))
        val buttons=LinearLayout(activity).apply{gravity=Gravity.END}
        buttons.addView(NativeUi.button(activity,"Whole track"){a=null;b=null;profile.clearInspection();preview()},LinearLayout.LayoutParams(-2,dp(40)))
        buttons.addView(NativeUi.button(activity,"Done",primary=true){val save=commit;commit=null;editing=null;save?.invoke();render()},LinearLayout.LayoutParams(-2,dp(40)).apply{marginStart=dp(8)})
        box.addView(buttons,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
        val id=it.id
        commit={terrain.rangeMarkers(emptyList());terrain.inspect(null);CompareStore.setSection(activity,id,a,b)}
        terrain.post{terrain.focus(it.points,animate=true)}
        return box
    }
    private fun addMenu(anchor:View){
        val routes=savedRoutes().sortedByDescending{it.updatedMillis}.take(8)
        val items=routes.map{r->Popups.Item(r.name.ifBlank{"Untitled route"}){loadRoute(r.id){route->
            if(route!=null&&route.points.size>=2)added(CompareStore.add(activity,r.name.ifBlank{"Untitled route"},"Route",route.points,null))}}}
            .plus(Popups.Item("A walk or track: open it, then tap Compare",divider=routes.isNotEmpty()){hide(true)})
        Popups.menu(anchor,items,alignStart=true)
    }
    fun added(result:CompareStore.Added){if(result==CompareStore.Added.FULL)Popups.toast(activity,"Compare holds ${CompareStore.MAX} at a time. Remove one to add another.")}
    companion object{private val LABELS=listOf("Distance","Ascent","Descent","Highest");const val CHART_DP=220;const val CHART_TALL_DP=280}
}

/** The map's Compare button, under Layers: shown while anything is compared, with how many.
 * Laid out a little larger than the button so the count at its corner is never cut off. */
internal class CompareMapButton(context:Context,action:()->Unit):FrameLayout(context){
    private val badge=TextView(context).apply{textSize=10.5f;setTextColor(Color.WHITE);setTypeface(null,Typeface.BOLD);gravity=Gravity.CENTER;includeFontPadding=false
        setPadding(NativeUi.dp(context,4),0,NativeUi.dp(context,4),0);minWidth=NativeUi.dp(context,17)
        background=GradientDrawable().apply{setColor(Color.rgb(192,97,47));cornerRadius=NativeUi.dp(context,9).toFloat();setStroke(NativeUi.dp(context,1),NativeUi.surface)};elevation=NativeUi.dp(context,6).toFloat()
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO}
    private val button=MapControls.iconButton(context,CompareIcon(context),"Compare elevation"){action()}
    private val update={sync()}
    init{
        clipChildren=false;clipToPadding=false
        // The button at the bottom left of a box OVERHANG dp larger; the count at its top right.
        addView(button,LayoutParams(NativeUi.dp(context,34),NativeUi.dp(context,34),Gravity.BOTTOM or Gravity.START))
        addView(badge,LayoutParams(-2,NativeUi.dp(context,17),Gravity.TOP or Gravity.END))
        sync()
    }
    fun sync(){val n=CompareStore.count(context);visibility=if(n>0)View.VISIBLE else View.GONE;badge.text="$n";button.contentDescription="Compare elevation: $n ${if(n==1)"track" else "tracks"}"}
    override fun onAttachedToWindow(){super.onAttachedToWindow();CompareStore.listen(update);sync()}
    override fun onDetachedFromWindow(){super.onDetachedFromWindow();CompareStore.unlisten(update)}
    companion object{const val OVERHANG=8}
}

/** A sheet's Compare button text: "Compare" or "Compare section", with how many are compared. */
internal fun compareLabel(context:Context,section:Boolean):CharSequence{
    val n=CompareStore.count(context);val label=if(section)"Compare section" else "Compare"
    return if(n>0)"$label  ·  $n" else label
}
