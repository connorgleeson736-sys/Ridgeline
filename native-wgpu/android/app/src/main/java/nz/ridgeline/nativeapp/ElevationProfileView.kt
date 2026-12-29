package nz.ridgeline.nativeapp
import android.content.Context
import android.graphics.*
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import kotlin.math.*

/** O(log n) section statistics and grade over fixed profile samples. Same
 * values as [NativeGeo.section] and [NativeGeo.grade], without scanning every
 * sample on each drag event. */
internal class ProfileIndex(private val samples:List<NativeGeo.ProfilePoint>){
    private val distances=DoubleArray(samples.size){samples[it].distance}
    /** Sums over consecutive pairs (i-1,i) for i in 1..k: up, down, missing pairs. */
    private val up=DoubleArray(samples.size);private val down=DoubleArray(samples.size);private val gaps=IntArray(samples.size)
    private val nulls=IntArray(samples.size+1)
    init{
        for(i in samples.indices){
            nulls[i+1]=nulls[i]+if(samples[i].height==null)1 else 0
            if(i==0)continue
            val l=samples[i-1].height;val r=samples[i].height
            up[i]=up[i-1];down[i]=down[i-1];gaps[i]=gaps[i-1]
            if(l==null||r==null)gaps[i]++ else{val d=r-l;if(d>0)up[i]+=d else down[i]-=d}
        }
    }
    /** First index whose distance is greater than [d]. */
    private fun after(d:Double):Int{var lo=0;var hi=distances.size;while(lo<hi){val mid=(lo+hi) ushr 1;if(distances[mid]<=d)lo=mid+1 else hi=mid};return lo}
    /** First index whose distance is at least [d]. */
    private fun atLeast(d:Double):Int{var lo=0;var hi=distances.size;while(lo<hi){val mid=(lo+hi) ushr 1;if(distances[mid]<d)lo=mid+1 else hi=mid};return lo}
    fun section(a:Double,b:Double):NativeGeo.Section?{
        if(samples.isEmpty()||!a.isFinite()||!b.isFinite())return null
        val start=max(distances.first(),min(a,b));val end=min(distances.last(),max(a,b));if(end<=start)return null
        val first=NativeGeo.profileAt(samples,start)!!;val last=NativeGeo.profileAt(samples,end)!!
        val i0=after(start);val i1=atLeast(end)-1
        var ascent=0.0;var descent=0.0;var complete=true
        fun pair(l:Double?,r:Double?){if(l==null||r==null){complete=false;return};val d=r-l;if(d>0)ascent+=d else descent-=d}
        if(i0>i1)pair(first.height,last.height)
        else{
            pair(first.height,samples[i0].height)
            ascent+=up[i1]-up[i0];descent+=down[i1]-down[i0];if(gaps[i1]-gaps[i0]>0)complete=false
            pair(samples[i1].height,last.height)
        }
        return NativeGeo.Section(start,end,end-start,ascent,descent,complete)
    }
    /** Per cent, over [reach] metres either way. */
    fun grade(distance:Double,reach:Double=10.0):Double?{
        if(samples.size<2||!distance.isFinite())return null
        val lo=max(distances.first(),distance-reach);val hi=min(distances.last(),distance+reach);if(hi<=lo)return null
        if(nulls[atLeast(hi)]-nulls[after(lo)]>0)return null
        val a=NativeGeo.profileAt(samples,lo)?.height?:return null;val b=NativeGeo.profileAt(samples,hi)?.height?:return null
        return (b-a)/(hi-lo)*100
    }
}

/** What the graph shows. Speed needs a recording's times. */
internal enum class ProfileMetric(val label:String,val axis:String){ELEVATION("Elevation","Elevation (m)"),SPEED("Speed","Speed (km/h)"),SLOPE("Gradient","Gradient (%)")}

/** Capacitor chart semantics: inspect a point, drag a section (A to B),
 * preserve missing gaps. The static chart is cached as a bitmap, so a drag
 * only redraws the cursor, the section and the tooltip. */
class ElevationProfileView(context:Context):View(context){
    private var samples=emptyList<NativeGeo.ProfilePoint>()
    private var index=ProfileIndex(samples)
    private var gradesOf:List<List<Steepness.At>>?=null
    private val grades get()=gradesOf?:Steepness.grades(samples).also{gradesOf=it}
    private var measured=false
    /** What is drawn: [samples] with the shown figure (elevation, speed, steepness) as the height. */
    private var plotted=samples
    internal var metric=ProfileMetric.ELEVATION;set(value){if(field!=value){field=value;plot()}}
    /** The line's colour (a recorded route's is red, as on the map). */
    var tint=END;set(value){if(field!=value){field=value;dirty=true;invalidate()}}
    /** The line in the colours of its gradient (Track gradient in Map layers); of the elevation only. */
    var gradient=false;set(value){if(field!=value){field=value;dirty=true;invalidate()}}
    /** A walk along this line under way: how far along it is, the part walked in red ([back]: from
     * the line's end), and a blue dot where it is now ([on]: not while off to the line's side). */
    private var walk:Double?=null;private var walkBack=false;private var walkOn=false
    fun walk(at:Double?,back:Boolean=false,on:Boolean=true){if(walk==at&&walkBack==back&&walkOn==on)return;walk=at;walkBack=back;walkOn=on;invalidate()}
    private fun drawWalked(canvas:Canvas){
        val at=walk?:return;val from=if(walkBack)x(at) else left;val to=if(walkBack)right else x(at)
        if(to<=from)return
        canvas.save();canvas.clipRect(max(from,left),0f,min(to,right),bottom)
        paint.style=Paint.Style.FILL;paint.color=(FieldUi.RECORD_LINE and 0xffffff) or 0x30000000;canvas.drawPath(fill,paint)
        paint.style=Paint.Style.STROKE;paint.strokeWidth=2.4f*density;paint.color=FieldUi.RECORD_LINE;paint.strokeJoin=Paint.Join.ROUND;canvas.drawPath(path,paint)
        canvas.restore()
    }
    private fun drawHere(canvas:Canvas){
        val at=walk?.takeIf{walkOn&&it in lo..hi}?:return;val h=NativeGeo.profileAt(plotted,at)?.height?:return
        paint.style=Paint.Style.FILL;paint.color=Color.WHITE;canvas.drawCircle(x(at),y(h),7*density,paint)
        paint.color=HERE;canvas.drawCircle(x(at),y(h),5*density,paint)
    }
    /** Speed is drawn over the hills: the elevation in grey behind it, its scale on the right. */
    private var hills=false
    private fun plot(){
        hills=metric==ProfileMetric.SPEED&&samples.count{it.height!=null}>=2
        plotted=when(metric){
            ProfileMetric.ELEVATION->samples
            ProfileMetric.SPEED->samples.map{it.copy(height=it.speed?.let{v->v*3.6})}
            ProfileMetric.SLOPE->samples.map{it.copy(height=index.grade(it.distance,SLOPE_REACH))}}
        measured=plotted.count{it.height!=null}>=2;dirty=true;invalidate()
    }
    private val path=Path();private val fill=Path();private val paint=Paint(Paint.ANTI_ALIAS_FLAG)
    private val text=Paint(Paint.ANTI_ALIAS_FLAG)
    private var low=0.0;private var high=1.0;private var cursor:NativeGeo.ProfilePoint?=null
    private var start:Double?=null;private var range:Pair<Double,Double>?=null
    /** The section before the touch, which a pinch or a double-tap keeps. */
    private var kept:Pair<Double,Double>?=null;private var tapKept:Pair<Double,Double>?=null
    private var downX=0f;private var moved=false
    /** A chosen section's A (0) or B (1) end, picked up to move it; the other end stays. */
    private var grabEnd=-1;private var grabOther=0.0
    /** The end being dragged (0 A, 1 B): the tooltip keeps clear of its bar. */
    private var moving=1
    private var section:NativeGeo.Section?=null
    private var base:Bitmap?=null;private var highlight:Bitmap?=null;private var dirty=true
    private val density=resources.displayMetrics.density
    private val scaled=resources.displayMetrics.scaledDensity
    private val left get()=38*density
    private val right get()=max(left+1,width-(if(hills)38 else 12)*density)
    private val top get()=22*density
    private val bottom get()=max(top+1,height-30*density)
    /** Shown in place of the chart while there is no elevation to draw. */
    var message="Elevation will appear here";set(value){if(field!=value){field=value;dirty=true;invalidate()}}
    /** Huts along the line (distance, name), drawn as small hut marks on the
     * profile; tap one for its name. */
    var markers:List<Pair<Double,String>> = emptyList();set(value){if(field!=value){field=value;marks=value.map{Mark(it.first,it.second,-1)}+pins.map{Mark(it.first,it.second,it.third)};picked=-1;dirty=true;invalidate()}}
    /** Saved waypoints near the line (distance, name, kind), drawn as their badges beside the huts. */
    var pins:List<Triple<Double,String,Int>> = emptyList();set(value){if(field!=value){field=value;marks=markers.map{Mark(it.first,it.second,-1)}+value.map{Mark(it.first,it.second,it.third)};picked=-1;dirty=true;invalidate()}}
    /** A waypoint kind's round badge. */
    var pinIcon:(Int)->android.graphics.drawable.Drawable? ={null}
    private class Mark(val d:Double,val name:String,val kind:Int)
    private var marks=emptyList<Mark>()
    private var picked=-1
    /** Zoomed distance window [v0, v1] (pinch, two-finger pan; double-tap resets); v1 <= v0 is the whole line. */
    private var v0=0.0;private var v1=0.0
    private var pinching=false;private var anchorA=0.0;private var anchorB=0.0
    private var lastTapAt=0L;private var lastTapX=0f
    private val total get()=samples.lastOrNull()?.distance?:0.0
    private val zoomed get()=v1>v0
    private val lo get()=if(zoomed)v0 else 0.0
    private val hi get()=if(zoomed)v1 else max(1.0,total)
    private fun distanceAt(px:Float)=lo+((px-left)/(right-left)).coerceIn(0f,1f)*(hi-lo)
    fun resetZoom(){if(!zoomed)return;v0=0.0;v1=0.0;dirty=true;invalidate()}
    /** Shaded spans (a section of a walk), zoomed to. */
    private var bands=emptyList<Pair<Double,Double>>()
    fun focus(spans:List<Pair<Double,Double>>){
        bands=spans;val a=spans.minOfOrNull{it.first}?:return;val b=spans.maxOf{it.second};val pad=(b-a)*.06
        v0=max(0.0,a-pad);v1=min(total,b+pad);if(v1-v0>=total*.999||v1<=v0){v0=0.0;v1=0.0}
        cursor=null;range=null;section=null;picked=-1;dirty=true;invalidate()
    }
    fun showAll(){if(bands.isEmpty()&&!zoomed)return;bands=emptyList();v0=0.0;v1=0.0;dirty=true;invalidate()}
    /** Ascent and descent over a span (null where elevation is missing). */
    fun sectionStats(a:Double,b:Double)=index.section(a,b)
    fun highest(a:Double,b:Double)=samples.filter{it.distance in a..b}.mapNotNull{it.height}.maxOrNull()
    var onInspect:(NativeGeo.ProfilePoint,Boolean)->Unit={_,_->}
    var onRange:(NativeGeo.Section?)->Unit={}
    var onLeave:()->Unit={}
    init{isFocusable=true;contentDescription="Route elevation profile. Drag for section statistics, pinch to zoom, double-tap to show all; arrow keys inspect samples."}
    /** A few words at the top right (when a recording was made). */
    var note="";set(value){if(field!=value){field=value;dirty=true;invalidate()}}
    /** [grown]: the same line with more on its end (a recording under way), so what is being looked at stays. */
    fun data(value:List<NativeGeo.ProfilePoint>,grown:Boolean=false){
        val sameGeometry=grown||samples.size==value.size&&samples.indices.all{samples[it].point==value[it].point&&samples[it].distance==value[it].distance}
        val distance=cursor?.distance;samples=value;index=ProfileIndex(value);gradesOf=null;plot()
        if(sameGeometry){cursor=distance?.let{NativeGeo.profileAt(value,it)};section=range?.let{directed(it.first,it.second)}}
        else{cursor=null;range=null;start=null;section=null;v0=0.0;v1=0.0;picked=-1;bands=emptyList()}
        dirty=true;invalidate()
    }
    fun clearInspection(){if(cursor==null&&range==null)return;cursor=null;range=null;start=null;section=null;onRange(null);onLeave();invalidate()}
    fun refreshInspection(){cursor?.let{onInspect(it,false)};range?.let{onRange(section)}}
    override fun onSizeChanged(w:Int,h:Int,oldw:Int,oldh:Int){dirty=true}
    private fun x(d:Double)=(left+(d-lo)/max(1e-6,hi-lo)*(right-left)).toFloat()
    private fun y(h:Double)=(bottom-(h-low)/(high-low)*(bottom-top)).toFloat()
    private fun rebuild(){
        dirty=false
        if(width<=0||height<=0)return
        // Only the zoomed window (and one sample either side, for the edges).
        val first=(plotted.indexOfFirst{it.distance>=lo}-1).coerceAtLeast(0)
        val last=(plotted.indexOfLast{it.distance<=hi}+1).coerceAtMost(plotted.size-1)
        val visible=if(plotted.isEmpty()||last<first)plotted else plotted.subList(first,last+1)
        val hs=visible.filter{it.distance in lo..hi}.mapNotNull{it.height}.ifEmpty{visible.mapNotNull{it.height}};val min=hs.minOrNull()?:0.0;val max=hs.maxOrNull()?:1.0
        val hStep:Double
        if(metric==ProfileMetric.SPEED){hStep=Axis.step(max(2.0,max*1.08),3);low=0.0;high=ceil(max(2.0,max*1.08)/hStep)*hStep}
        else{val slope=metric==ProfileMetric.SLOPE;val a=if(slope)min(min,0.0)else min;val z=if(slope)max(max,0.0)else max
            val pad=max(if(slope)2.0 else 15.0,(z-a)*.08);hStep=Axis.step(z-a+2*pad,3)
            low=floor((a-pad)/hStep)*hStep;high=ceil((z+pad)/hStep)*hStep;if(high<=low)high=low+30}
        // Steepness is filled from level ground: uphill above it, downhill below.
        val floorY=if(metric==ProfileMetric.SLOPE)y(0.0)else bottom
        path.reset();fill.reset();var pen=false;var lastX=0f
        // Draw at most four samples per chart column; analysis uses every sample.
        for(p in RouteProfile.chartSamples(visible)){val h=p.height
            if(h==null){if(pen){fill.lineTo(lastX,floorY);fill.close()};pen=false;continue}
            val px=x(p.distance);val py=y(h)
            if(pen){path.lineTo(px,py);fill.lineTo(px,py)}else{path.moveTo(px,py);fill.moveTo(px,floorY);fill.lineTo(px,py)}
            lastX=px;pen=true
        };if(pen){fill.lineTo(lastX,floorY);fill.close()}
        val b=base?.takeIf{it.width==width&&it.height==height}?:Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888).also{base?.recycle();base=it}
        val canvas=Canvas(b);canvas.drawColor(NativeUi.paper)
        text.textSize=10*scaled;text.color=NativeUi.muted;text.textAlign=Paint.Align.LEFT
        canvas.drawText(metric.axis,left,13*density,text)
        val behind=hills&&measured
        if(behind){text.textAlign=Paint.Align.RIGHT;canvas.drawText("Elevation (m)",width-6*density,13*density,text)}
        else if(measured&&note.isNotEmpty()){text.textAlign=Paint.Align.RIGHT;canvas.drawText(note,right,13*density,text)}
        val total=this.total
        text.textAlign=Paint.Align.CENTER
        canvas.drawText(if(total>=1000)"Distance (km)"else"Distance (m)",(left+right)/2,height-3*density,text)
        if(!measured){text.textSize=12*scaled;canvas.drawText(if(metric==ProfileMetric.ELEVATION||samples.isEmpty())message else metric.label+" unavailable",width/2f,height/2f,text);return}
        paint.style=Paint.Style.STROKE;paint.strokeWidth=density*.7f;paint.pathEffect=DashPathEffect(floatArrayOf(3*density,4*density),0f)
        text.textAlign=Paint.Align.RIGHT
        for(h in Axis.ticks(low,high,((high-low)/hStep).roundToInt().coerceAtLeast(1))){val yy=y(h);paint.color=NativeUi.line;canvas.drawLine(left,yy,right,yy,paint);canvas.drawText(if(hStep<1)String.format(java.util.Locale.ROOT,"%.1f",h)else String.format(java.util.Locale.ROOT,"%,d",h.roundToInt()).replace('-','−'),left-6*density,yy+3.5f*density,text)}
        paint.pathEffect=null
        if(behind)drawHills(canvas,first,last)
        text.textAlign=Paint.Align.CENTER
        val span=hi-lo
        val dStep=Axis.step(span,max(2,min(5,((right-left)/(70*density)).toInt())))
        for(d in Axis.ticks(lo,hi,(span/dStep).roundToInt().coerceAtLeast(1)))canvas.drawText(if(total>=1000)Axis.kilometres(d,dStep) else "${d.roundToInt()}",x(d),bottom+16*density,text)
        paint.color=Color.rgb(167,178,168);canvas.drawLine(left,bottom,right,bottom,paint);canvas.drawLine(left,top,left,bottom,paint)
        if(metric==ProfileMetric.SLOPE)canvas.drawLine(left,floorY,right,floorY,paint)
        canvas.save();canvas.clipRect(left,0f,right,bottom)
        paint.style=Paint.Style.FILL;paint.color=0x1F587d62;for((a,b) in bands)canvas.drawRect(x(a),top,x(b),bottom,paint)
        if(!behind){paint.color=if(tint==END)0x22e87944 else (tint and 0xffffff) or 0x22000000;canvas.drawPath(fill,paint)}
        paint.style=Paint.Style.STROKE;paint.strokeWidth=2*density;paint.color=tint;paint.strokeJoin=Paint.Join.ROUND;canvas.drawPath(path,paint)
        if(gradient&&metric==ProfileMetric.ELEVATION)drawGradient(canvas,visible)
        canvas.restore()
        // The selected-section fill, cut to the range at draw time.
        val h=highlight?.takeIf{it.width==width&&it.height==height}?:Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888).also{highlight?.recycle();highlight=it}
        h.eraseColor(Color.TRANSPARENT);paint.style=Paint.Style.FILL;paint.color=0x52587d62
        Canvas(h).apply{clipRect(left,0f,right,bottom);drawPath(fill,paint)}
    }
    /** The line again in its gradient's colours, the ground under it tinted (as the website's). */
    private fun drawGradient(canvas:Canvas,visible:List<NativeGeo.ProfilePoint>){
        val from=visible.first().distance;val to=visible.last().distance;val at=grades.flatten().filter{it.d in from..to}
        if(at.size<2||at.last().d<=at.first().d)return
        val a=at.first().d;val length=at.last().d-a
        paint.shader=LinearGradient(x(a),0f,x(a+length),0f,IntArray(at.size){Steepness.colour(at[it].g)},FloatArray(at.size){((at[it].d-a)/length).toFloat()},Shader.TileMode.CLAMP)
        paint.color=Color.BLACK;paint.style=Paint.Style.FILL;paint.alpha=77;canvas.drawPath(fill,paint)
        paint.alpha=255;paint.style=Paint.Style.STROKE;paint.strokeWidth=3*density;canvas.drawPath(path,paint);paint.shader=null
    }
    /** The elevation of samples [first]..[last] as a grey shape, its heights down the right. */
    private fun drawHills(canvas:Canvas,first:Int,last:Int){
        if(last<first)return
        val seen=samples.subList(first,last+1);val hs=seen.filter{it.distance in lo..hi}.mapNotNull{it.height}.ifEmpty{seen.mapNotNull{it.height}};if(hs.isEmpty())return
        val a=hs.min();val z=hs.max();val pad=max(15.0,(z-a)*.08);val step=Axis.step(z-a+2*pad,3)
        val from=floor((a-pad)/step)*step;val to=max(from+step,ceil((z+pad)/step)*step)
        fun yy(h:Double)=(bottom-(h-from)/(to-from)*(bottom-top)).toFloat()
        val shape=Path();var pen=false;var lastX=0f
        for(p in RouteProfile.chartSamples(seen)){val h=p.height
            if(h==null){if(pen){shape.lineTo(lastX,bottom);shape.close()};pen=false;continue}
            val px=x(p.distance);if(!pen){shape.moveTo(px,bottom);pen=true};shape.lineTo(px,yy(h));lastX=px}
        if(pen){shape.lineTo(lastX,bottom);shape.close()}
        canvas.save();canvas.clipRect(left,0f,right,bottom)
        paint.style=Paint.Style.FILL;paint.color=if(NativeUi.dark)0x40a8afb8 else 0x388d9198;canvas.drawPath(shape,paint);canvas.restore()
        paint.style=Paint.Style.STROKE;paint.strokeWidth=density*.7f
        text.textAlign=Paint.Align.LEFT;val own=text.color;text.color=NativeUi.hint
        for(h in Axis.ticks(from,to,((to-from)/step).roundToInt().coerceAtLeast(1)))canvas.drawText(String.format(java.util.Locale.ROOT,"%,d",h.roundToInt()),right+5*density,yy(h)+3.5f*density,text)
        text.color=own
    }
    /** Where hut mark [i] is drawn (above the profile), or null if outside the window. */
    private val at=PointF()
    private fun markerAt(i:Int):PointF?{
        val m=marks.getOrNull(i)?:return null;val d=m.d;if(d<lo||d>hi)return null
        val h=NativeGeo.profileAt(plotted,d)?.height?:return null
        at.set(x(d),y(h)-(if(m.kind>=0)10 else 7)*density);return at
    }
    private val hut=Path()
    private fun drawMarkers(canvas:Canvas){
        val r=4.5f*density
        for(i in marks.indices){val at=markerAt(i)?:continue;val mx=at.x;val my=at.y;val s=if(i==picked)1.35f else 1f
            val kind=marks[i].kind
            if(kind>=0){val icon=pinIcon(kind);if(icon!=null){val half=(if(i==picked)9 else 7)*density;icon.setBounds((mx-half).toInt(),(my-half).toInt(),(mx+half).toInt(),(my+half).toInt());icon.draw(canvas)};continue}
            hut.reset();hut.moveTo(mx-r*s,my);hut.lineTo(mx,my-r*s);hut.lineTo(mx+r*s,my);hut.lineTo(mx+r*.75f*s,my);hut.lineTo(mx+r*.75f*s,my+r*s);hut.lineTo(mx-r*.75f*s,my+r*s);hut.lineTo(mx-r*.75f*s,my);hut.close()
            paint.style=Paint.Style.FILL;paint.color=if(i==picked)END else NativeUi.ink;canvas.drawPath(hut,paint)
            paint.style=Paint.Style.STROKE;paint.strokeWidth=density;paint.color=NativeUi.paper;canvas.drawPath(hut,paint)}
        val at=markerAt(picked)?:return;val name=marks[picked].name
        text.textSize=11.5f*scaled;text.textAlign=Paint.Align.CENTER;text.isFakeBoldText=true
        val w=text.measureText(name)+16*density;val h=21*density
        val bx=(at.x-w/2).coerceIn(left,max(left,right-w));val by=max(2*density,at.y-r*1.4f-6*density-h)
        box.set(bx,by,bx+w,by+h);paint.style=Paint.Style.FILL;paint.color=NativeUi.ink;canvas.drawRoundRect(box,h/2,h/2,paint)
        text.color=Color.WHITE;canvas.drawText(name,bx+w/2,by+h/2+4*scaled,text);text.isFakeBoldText=false
    }
    /** The hut mark under a tap, nearest first, or -1. */
    private fun markerHit(px:Float,py:Float):Int{
        var best=-1;var bestD=Float.MAX_VALUE
        for(i in marks.indices){val at=markerAt(i)?:continue;val dx=abs(px-at.x);val dy=abs(py-at.y)
            if(dx<18*density&&dy<26*density&&dx+dy<bestD){bestD=dx+dy;best=i}}
        return best
    }
    private val clip=Rect();private val box=RectF()
    override fun onDraw(canvas:Canvas){
        if(dirty)rebuild()
        base?.let{canvas.drawBitmap(it,0f,0f,null)}?:canvas.drawColor(NativeUi.paper)
        if(!measured)return
        drawWalked(canvas)
        val selected=range
        if(selected!=null){
            // Zoomed in, only what is in view.
            val a=x(min(selected.first,selected.second)).coerceIn(left,right);val b=x(max(selected.first,selected.second)).coerceIn(left,right)
            if(b>a)highlight?.let{clip.set(floor(a).toInt(),0,ceil(b).toInt(),height);canvas.drawBitmap(it,clip,clip,null)}
            // A marks where the drag started, B where it is now, as on the map.
            for((d,label,color) in listOf(Triple(selected.first,"A",START),Triple(selected.second,"B",END))){
                val px=x(d);if(!inView(px))continue
                paint.color=color;paint.style=Paint.Style.STROKE;paint.strokeWidth=1.5f*density;canvas.drawLine(px,top,px,bottom,paint)
                paint.style=Paint.Style.FILL;canvas.drawCircle(px,top,8*density,paint)
                text.textSize=10*scaled;text.color=Color.WHITE;text.textAlign=Paint.Align.CENTER;text.isFakeBoldText=true
                canvas.drawText(label,px,top+3.5f*density,text);text.isFakeBoldText=false
            }
        }
        drawMarkers(canvas);drawHere(canvas)
        val p=cursor
        if(p!=null&&selected==null){
            paint.style=Paint.Style.STROKE;paint.strokeWidth=density;paint.color=NativeUi.ink;canvas.drawLine(x(p.distance),top,x(p.distance),bottom,paint)
            NativeGeo.profileAt(plotted,p.distance)?.height?.let{h->paint.style=Paint.Style.FILL;paint.color=tint;canvas.drawCircle(x(p.distance),y(h),4*density,paint)}
        }
        tooltip(canvas,p,selected)
    }
    /** Capacitor tooltip: elevation, distance and grade at the cursor, or the
     * section's distance, ascent and descent while dragging. */
    private fun tooltip(canvas:Canvas,p:NativeGeo.ProfilePoint?,selected:Pair<Double,Double>?){
        val lines:List<Pair<String,Int>> = if(selected!=null){val s=section?:return
            if(max(x(selected.first),x(selected.second))<left||min(x(selected.first),x(selected.second))>right)return
            // Between two places on a recording: how long it took.
            val ms=NativeGeo.profileAt(samples,s.start)?.time?.let{a->NativeGeo.profileAt(samples,s.end)?.time?.let{b->b-a}}
            val took=ms?.let{"Time "+TrackLog.time(it) to NativeUi.ink}
            if(metric==ProfileMetric.SPEED)listOfNotNull("Distance "+distance(s.distance) to NativeUi.ink,took,
                (if(ms!=null&&ms>0)"Avg "+FieldGeo.speed(s.distance/(ms/1000.0))+" with stops" else "Speed unavailable") to NativeUi.ink)
            else listOfNotNull("Distance "+distance(s.distance) to NativeUi.ink,took,
                "↑ Ascent "+(if(s.complete)"${s.ascent.roundToInt()} m" else "unavailable") to (if(NativeUi.dark)Color.rgb(126,196,146)else Color.rgb(60,120,83)),
                "↓ Descent "+(if(s.complete)"${s.descent.roundToInt()} m" else "unavailable") to END)
        }else{if(p==null)return;val grade=index.grade(p.distance)
            fun percent(g:Double)=(if(g>=.5)"+" else if(g<=-.5)"−" else "")+"${abs(g).roundToInt()}%"
            val head=when(metric){
                ProfileMetric.ELEVATION->p.height?.let{String.format(java.util.Locale.ROOT,"%,d m",it.roundToInt())}?:"Elevation unavailable"
                ProfileMetric.SPEED->p.speed?.let(FieldGeo::speed)?:"Speed unavailable"
                ProfileMetric.SLOPE->NativeGeo.profileAt(plotted,p.distance)?.height?.let{percent(it)+if(it>=.5)" uphill" else if(it<=-.5)" downhill" else ""}?:"Gradient unavailable"}
            listOf(head to NativeUi.ink,
                distance(p.distance)+" from start" to NativeUi.muted,
                p.time?.let{t->TrackLog.clock(t)+" · "+TrackLog.time(t-(samples.first().time?:t))+" in" to NativeUi.muted}?:(if(grade==null)"Gradient unavailable" else "Gradient "+percent(grade)) to NativeUi.muted)}
        text.textSize=11*scaled;text.textAlign=Paint.Align.LEFT
        val w=lines.maxOf{text.measureText(it.first)}+16*density;val line=15*density;val h=lines.size*line+8*density
        // Beside the bar being moved, never over it: outside the section if it fits, else inside, else the roomier side.
        val anchor=if(selected!=null)x(if(moving==0)selected.first else selected.second).coerceIn(left,right)else x(p!!.distance)
        val other=if(selected!=null)x(if(moving==0)selected.second else selected.first).coerceIn(left,right)else anchor-1
        val rx=anchor+12*density;val lx=anchor-12*density-w;val fitsR=rx+w<=right;val fitsL=lx>=left
        val bx=(if(anchor>=other){if(fitsR)rx else if(fitsL)lx else null}else{if(fitsL)lx else if(fitsR)rx else null})
            ?:(if(right-anchor>anchor-left)min(rx,right-w)else max(lx,left))
        val by=top+12*density
        box.set(bx,by,bx+w,by+h);paint.style=Paint.Style.FILL;paint.color=if(selected!=null)NativeUi.chip else NativeUi.surface;canvas.drawRoundRect(box,6*density,6*density,paint)
        paint.style=Paint.Style.STROKE;paint.strokeWidth=density;paint.color=if(selected!=null)Color.rgb(128,161,138)else NativeUi.line;canvas.drawRoundRect(box,6*density,6*density,paint)
        for((i,row) in lines.withIndex()){text.color=row.second;canvas.drawText(row.first,bx+8*density,by+line*(i+1),text)}
    }
    private fun distance(m:Double)=if(m>=1000)String.format(java.util.Locale.ROOT,"%.2f km",m/1000)else"${m.roundToInt()} m"
    private fun inspect(d:Double){cursor=NativeGeo.profileAt(samples,d);cursor?.let{onInspect(it,false)};invalidate()}
    /** Section from A to B in drag order: dragging backwards travels the route in
     * reverse, so its ascent and descent swap. */
    private fun directed(from:Double,to:Double)=index.section(from,to)?.let{if(to<from)it.copy(ascent=it.descent,descent=it.ascent)else it}
    private fun select(from:Double,to:Double){range=from to to;section=directed(from,to);cursor=NativeGeo.profileAt(samples,to);onRange(section);invalidate()}
    private fun inView(px:Float)=px>=left-density&&px<=right+density
    override fun onTouchEvent(e:MotionEvent):Boolean{
        if(samples.size<2||width==0||!measured)return false
        when(e.actionMasked){
            MotionEvent.ACTION_DOWN->{parent.requestDisallowInterceptTouchEvent(true);pinching=false;grabEnd=-1;kept=range
                // Near A or B of the chosen section: that end moves with the finger.
                range?.let{r->fun away(d:Double)=x(d).let{if(inView(it))abs(it-e.x)else Float.MAX_VALUE}
                    val da=away(r.first);val db=away(r.second);val tol=22*density
                    if(min(da,db)<=tol){grabEnd=if(da<=db)0 else 1;moving=grabEnd;grabOther=if(grabEnd==0)r.second else r.first;start=null;return true}}
                val d=distanceAt(e.x);start=d;downX=e.x;moved=false;moving=1;range=null;section=null;onRange(null);inspect(d);return true}
            // Two fingers zoom and pan the distance axis: the distances under
            // both fingers stay under them.
            MotionEvent.ACTION_POINTER_DOWN->if(e.pointerCount==2){
                pinching=true;grabEnd=-1;start=null;cursor=null;picked=-1;onLeave()
                kept?.let{select(it.first,it.second)}?:run{range=null;section=null;onRange(null)}
                if(!zoomed){v0=0.0;v1=total}
                anchorA=distanceAt(e.getX(0));anchorB=distanceAt(e.getX(1));invalidate();return true
            }
            MotionEvent.ACTION_MOVE->{
                if(pinching){
                    if(e.pointerCount<2)return true
                    val xa=e.getX(0);val xb=e.getX(1);if(abs(xb-xa)<8*density||anchorA==anchorB)return true
                    val width=(anchorB-anchorA)*(right-left)/(xb-xa);if(width<=0)return true
                    val span=width.coerceIn(min(total,MIN_SPAN),total)
                    if(span>=total*.999){v0=0.0;v1=0.0}
                    else{v0=(anchorA-(xa-left)/(right-left)*span).coerceIn(0.0,total-span);v1=v0+span}
                    dirty=true;invalidate();return true
                }
                if(grabEnd>=0){val d=distanceAt(e.x);if(grabEnd==0)select(d,grabOther)else select(grabOther,d);return true}
                val from=start?:return false;val d=distanceAt(e.x);moved=moved||abs(e.x-downX)>=4*density;if(moved)select(from,d)else inspect(d);return true}
            MotionEvent.ACTION_UP->{
                parent.requestDisallowInterceptTouchEvent(false)
                if(pinching){pinching=false;return true}
                if(grabEnd>=0){grabEnd=-1;picked=-1;return true}
                val from=start?:return false;start=null;val d=distanceAt(e.x)
                if(moved){picked=-1;select(from,d);return true}
                // Double-tap: back to the whole line.
                val now=android.os.SystemClock.uptimeMillis()
                if(zoomed&&now-lastTapAt<300&&abs(e.x-lastTapX)<30*density){lastTapAt=0;resetZoom();cursor=null;picked=-1;onLeave();tapKept?.let{select(it.first,it.second)};invalidate();return true}
                lastTapAt=now;lastTapX=e.x;tapKept=kept
                val hit=markerHit(e.x,e.y)
                if(hit>=0){picked=hit;cursor=null;range=null;section=null;onRange(null);NativeGeo.profileAt(samples,marks[hit].d)?.let{onInspect(it,false)};invalidate();performClick();return true}
                picked=-1;range=null;section=null;onRange(null);inspect(d);performClick();return true}
            MotionEvent.ACTION_CANCEL->{if(grabEnd>=0){grabEnd=-1;parent.requestDisallowInterceptTouchEvent(false);return true}
                start=null;pinching=false;cursor=null;range=null;section=null;onRange(null);onLeave();parent.requestDisallowInterceptTouchEvent(false);invalidate();return true}
        };return true
    }
    /** The chosen section (low end first), or null; at least [ElevationProfileView.MIN_SPAN]
     * long, as Compare takes it. */
    /** The dragged section, A then B as dragged (B before A runs it in reverse). */
    fun chosen():Pair<Double,Double>?{val r=range?:return null;return if(abs(r.second-r.first)>=MIN_SPAN)r else null}
    /** A and B as dragged, however short. */
    fun ends():Pair<Double,Double>?=range
    /** One shaded span (a leg focused on), or null. */
    fun focusedSpan():Pair<Double,Double>?=bands.singleOrNull()
    /** Chooses the section [a] to [b], as a drag would (Compare's saved section). */
    fun choose(a:Double,b:Double){if(samples.size<2)return;select(a,b)}
    /** Section ends in drag order: A where the drag started, B where it is now. */
    fun rangeEnds():Pair<Coordinate,Coordinate>?{val r=range?:return null;return (NativeGeo.profileAt(samples,r.first)?.point?:return null) to (NativeGeo.profileAt(samples,r.second)?.point?:return null)}
    override fun performClick():Boolean{super.performClick();return true}
    override fun onKeyDown(key:Int,event:KeyEvent):Boolean{
        if(key==KeyEvent.KEYCODE_ESCAPE){cursor=null;range=null;section=null;onRange(null);onLeave();invalidate();return true}
        if(key in listOf(KeyEvent.KEYCODE_DPAD_LEFT,KeyEvent.KEYCODE_DPAD_RIGHT)&&samples.isNotEmpty()){
            val i=samples.indexOfFirst{it.distance>=(cursor?.distance?:0.0)}.coerceAtLeast(0);range=null;section=null;inspect(samples[(i+if(key==KeyEvent.KEYCODE_DPAD_RIGHT)1 else -1).coerceIn(samples.indices)].distance);return true
        };return super.onKeyDown(key,event)
    }
    override fun onDetachedFromWindow(){super.onDetachedFromWindow();base?.recycle();base=null;highlight?.recycle();highlight=null;dirty=true}
    internal companion object{val START=Color.rgb(72,115,88);val END=Color.rgb(186,99,53);private val HERE=Color.rgb(34,119,221)
        /** Narrowest zoomed window, in metres. */
        const val MIN_SPAN=60.0
        /** Steepness is taken over this far either way: closer, it is mostly the GPS heights wandering. */
        private const val SLOPE_REACH=40.0}
}
