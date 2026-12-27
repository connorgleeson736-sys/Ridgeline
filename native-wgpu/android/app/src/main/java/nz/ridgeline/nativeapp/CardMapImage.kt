package nz.ridgeline.nativeapp

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.math.floor
import kotlin.math.min
import kotlin.math.roundToInt

/** Draws the recording card's map (CardMap) from NZ Topo tiles, without the map's renderer,
 * so with the screen off or the app closed too: those on the phone, and any missing one
 * fetched where there is signal. Main thread, but for the drawing itself. */
internal object CardMapImage{
    private const val RED=0xffe8402c.toInt()
    private const val WALKED=0xff6f757d.toInt()
    private const val HERE=0xff2277dd.toInt()
    private const val PAPER=0xfff3f4ef.toInt()
    /** After a tile could not be had, this long from the phone only. */
    private const val QUIET=60_000L
    /** The app's own tiles (TileLoader.cardTile) while it is open: [local], from the phone only. */
    @Volatile var source:((Int,Int,Int,Boolean)->ByteArray?)?=null
    /** The map last drawn; null: none, or no NZ Topo here ([missing]). */
    var image:Bitmap?=null;private set
    var missing=false;private set
    /** Where its zoom button goes (CardMap.buttonRight). */
    var buttonRight=false;private set
    private var shown="";private var asked="";private var again=Long.MAX_VALUE
    private val main=Handler(Looper.getMainLooper())
    private val worker=ThreadPoolExecutor(0,1,15,TimeUnit.SECONDS,LinkedBlockingQueue<Runnable>())
    /** Tiles' files last used, so that a small move reads only the new ones. */
    private val kept=object:LinkedHashMap<Long,ByteArray>(32,.75f,true){override fun removeEldestEntry(e:MutableMap.MutableEntry<Long,ByteArray>)=size>40}
    @Volatile private var quiet=0L
    /** The lock screen's page has many more tiles than the card: a few at a time. */
    private val page=ThreadPoolExecutor(4,4,15,TimeUnit.SECONDS,LinkedBlockingQueue<Runnable>()).apply{allowCoreThreadTimeOut(true)}
    @Volatile private var saved:OfflineStore?=null

    fun clear(){image=null;missing=false;shown="";asked="";again=Long.MAX_VALUE}
    /** Asks for the map as it is now, [w] × [h] dp; [done] once a new one is drawn. */
    fun ask(c:Context,step:Int,w:Double,h:Double,done:()->Unit){
        val at=Recorder.fixes.lastOrNull()?.point?:return
        val guide=Recorder.guide;val ahead=guide?.rest().orEmpty()
        val whole=if(step==2)guide?.line?.map{it.point}.orEmpty() else emptyList()
        val view=CardMap.view(at,ahead,whole,if(step==2)Recorder.fixes.map{it.point}else emptyList(),step,w,h)
        val sign="${Recorder.started}|"+CardMap.signature(at,guide,step,view)
        if(sign==asked||sign==shown&&SystemClock.elapsedRealtime()<again)return
        asked=sign
        val right=CardMap.buttonRight(view,at,ahead)
        val fixes=Recorder.fixes.toList();val d=min(c.resources.displayMetrics.density,3f);val app=c.applicationContext
        worker.execute{
            var whole=true
            val drawn=runCatching{draw(app,view,at,ahead,fixes,d){whole=false}}.getOrNull()
            main.post{if(asked==sign){asked="";shown=sign;image=drawn;buttonRight=right;missing=drawn==null
                again=if(whole&&drawn!=null)Long.MAX_VALUE else SystemClock.elapsedRealtime()+QUIET;done()}}
        }
    }
    private fun tile(c:Context,z:Int,x:Int,y:Int,local:Boolean):ByteArray?{
        val key=(z.toLong() shl 50)or(x.toLong() shl 25)or y.toLong()
        synchronized(kept){kept[key]}?.let{return it}
        val from=source
        val bytes=if(from!=null)from(z,x,y,true)?:if(local||SystemClock.elapsedRealtime()<quiet)null else from(z,x,y,false).also{if(it==null)quiet=SystemClock.elapsedRealtime()+QUIET}
            // The app itself is closed (Android restarted the recording alone): downloaded regions.
            else{val store=saved?:synchronized(kept){saved?:OfflineStore(c).also{saved=it}}
                (if(z>=TopoLayers.LINZ_FIRST_TOPO50)listOf(TopoLayers.TOPO50,TopoLayers.TOPO250)else listOf(TopoLayers.TOPO250,TopoLayers.TOPO50)).firstNotNullOfOrNull{store.read("https://basemaps.linz.govt.nz/v1/tiles/$it/WebMercatorQuad/$z/$x/$y.webp?api=")}}
        if(bytes!=null)synchronized(kept){kept[key]=bytes}
        return bytes
    }
    /** One tile as a picture for the lock screen's page (LockMap), unless by its turn it is not
     * [wanted]; its part of a coarser one where only that is on the phone (then not whole). */
    fun tile(c:Context,z:Int,x:Int,y:Int,wanted:()->Boolean,done:(Bitmap?,Boolean)->Unit){
        page.execute{
            var out:Bitmap?=null;var up=0
            if(wanted())runCatching{
                var bytes:ByteArray?=null
                while(up<=5&&bytes==null){bytes=tile(c,z-up,x shr up,y shr up,up>0);if(bytes==null)up++}
                val b=bytes?.let{BitmapFactory.decodeByteArray(it,0,it.size,BitmapFactory.Options().apply{inScaled=false})}
                out=if(b==null||up==0)b else{val s=(b.width shr up).coerceAtLeast(1);Bitmap.createBitmap(b,(x%(1 shl up))*s,(y%(1 shl up))*s,s,s)}
            }
            main.post{done(out,up==0)}
        }
    }
    private fun draw(c:Context,view:CardMap.View,at:Coordinate,ahead:List<Coordinate>,fixes:List<TrackFix>,d:Float,part:()->Unit):Bitmap?{
        val w=(view.w*d).roundToInt();val h=(view.h*d).roundToInt();val z=view.zoom(d.toDouble());val n=(1 shl z).toDouble()
        val out=Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888);val canvas=Canvas(out);canvas.drawColor(PAPER)
        val paint=Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        fun left(x:Int)=(((x/n-view.x)/view.scale+view.w/2)*d).roundToInt()
        fun top(y:Int)=(((y/n-view.y)/view.scale+view.h/2)*d).roundToInt()
        for((i,t) in view.tiles(z,at).withIndex()){
            val(x,y)=t;var bytes:ByteArray?=null;var up=0
            // Its own tile, else the part of a coarser one that is on the phone.
            while(up<=5&&bytes==null){bytes=tile(c,z-up,x shr up,y shr up,up>0);if(bytes==null)up++}
            if(up>0)part()
            val b=bytes?.let{BitmapFactory.decodeByteArray(it,0,it.size,BitmapFactory.Options().apply{inScaled=false})}
            if(b==null){if(i==0){out.recycle();return null};continue}
            val f=1 shl up;val s=b.width.toDouble()/f;val sx=(x%f)*s;val sy=(y%f)*s
            canvas.drawBitmap(b,Rect(floor(sx).toInt(),floor(sy).toInt(),(sx+s).roundToInt().coerceAtLeast(floor(sx).toInt()+1),(sy+s).roundToInt().coerceAtLeast(floor(sy).toInt()+1)),Rect(left(x),top(y),left(x+1),top(y+1)),paint)
            b.recycle()
        }
        fun path(points:List<Coordinate>,breaks:(Int)->Boolean)=Path().apply{var lx=0f;var ly=0f
            for((i,p) in points.withIndex()){val x=(view.px(p)*d).toFloat();val y=(view.py(p)*d).toFloat()
                if(i==0||breaks(i)){moveTo(x,y);lx=x;ly=y}else if(i==points.lastIndex||kotlin.math.abs(x-lx)+kotlin.math.abs(y-ly)>d){lineTo(x,y);lx=x;ly=y}}}
        paint.style=Paint.Style.STROKE;paint.strokeJoin=Paint.Join.ROUND;paint.strokeCap=Paint.Cap.ROUND
        fun line(p:Path,colour:Int,width:Float){paint.color=Color.WHITE;paint.alpha=215;paint.strokeWidth=(width+2.6f)*d;canvas.drawPath(p,paint);paint.color=colour;paint.strokeWidth=width*d;canvas.drawPath(p,paint)}
        val gaps=BooleanArray(fixes.size){it>0&&(fixes[it].gap||TrackLog.jump(fixes[it-1],fixes[it]))}
        line(path(fixes.map{it.point}){gaps[it]},if(ahead.isEmpty())RED else WALKED,3f)
        if(ahead.size>1)line(path(ahead){false},RED,3.6f)
        val x=(view.px(at)*d).toFloat();val y=(view.py(at)*d).toFloat()
        paint.style=Paint.Style.FILL;paint.color=Color.WHITE;canvas.drawCircle(x,y,7.5f*d,paint);paint.color=HERE;canvas.drawCircle(x,y,5.4f*d,paint)
        return out
    }
}
