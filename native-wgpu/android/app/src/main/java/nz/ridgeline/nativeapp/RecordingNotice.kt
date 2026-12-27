package nz.ridgeline.nativeapp

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.os.Bundle
import android.os.SystemClock
import android.widget.RemoteViews
import kotlin.math.min
import kotlin.math.roundToInt

/** The recording's notification, drawn from its [RecordingCard]: folded, a line of text;
 * opened out (as the lock screen shows it), the card with its map or its graph, and figures. */
internal object RecordingNotice{
    /** Everything it says, to tell whether it has changed (its clock runs by itself). */
    const val KEY="nz.ridgeline.nativeapp.CARD"
    private const val RED=0xffe8402c.toInt()
    /** Reads on a light and a dark notification alike. */
    private const val WALKED=0xff8a9099.toInt()
    private const val GRAPH_DP=46f

    fun build(c:Context,channel:String,card:RecordingCard,paused:Boolean,elapsed:Long,distance:Double,ascent:Double,altitude:Double?,open:PendingIntent,toggle:PendingIntent,map:MapCard?=null):Notification{
        val far=FieldGeo.distance(distance);val up=FieldGeo.height(ascent);val height=altitude?.let(FieldGeo::height)?:"—"
        val following=Recorder.guide!=null
        val pause=if(paused)"Resume" else "Pause"
        val drawn=map?.image
        val views=if(drawn!=null)RemoteViews(c.packageName,R.layout.recording_map).apply{
            // Little room for words: the button already says it is paused.
            setTextViewText(R.id.card_title,if(card.title=="Recording paused")"Paused" else card.title);setTextViewText(R.id.card_note,card.note.removePrefix("Paused · "))
            setTextViewText(R.id.card_distance,far);setTextViewText(R.id.card_climbed,up);setTextViewText(R.id.card_height,height)
            setImageViewBitmap(R.id.card_map,drawn);setContentDescription(R.id.card_map,"Map of where you are")
            for((button,on) in listOf(R.id.card_zoom to !map.right,R.id.card_zoom_right to map.right)){
                setViewVisibility(button,if(on)android.view.View.VISIBLE else android.view.View.GONE)
                setTextViewText(button,map.label);setContentDescription(button,"Map shows ${map.label}. Change");setOnClickPendingIntent(button,map.zoom)}
            setImageViewResource(R.id.card_pause,if(paused)R.drawable.card_resume else R.drawable.card_pause);setContentDescription(R.id.card_pause,"$pause recording")
            setOnClickPendingIntent(R.id.card_view,map.swap);setOnClickPendingIntent(R.id.card_pause,toggle)
        }else RemoteViews(c.packageName,R.layout.recording_card).apply{
            setViewVisibility(R.id.card_missing,if(map?.missing==true)android.view.View.VISIBLE else android.view.View.GONE)
            setTextViewText(R.id.card_title,card.title);setTextViewText(R.id.card_note,card.note)
            setViewVisibility(R.id.card_note,if(card.note.isEmpty())android.view.View.GONE else android.view.View.VISIBLE)
            setChronometer(R.id.card_time,SystemClock.elapsedRealtime()-elapsed,null,!paused)
            setTextViewText(R.id.card_distance,far);setTextViewText(R.id.card_climbed,up);setTextViewText(R.id.card_height,height)
            if(card.graph.isEmpty())setViewVisibility(R.id.card_graph,android.view.View.GONE)
            else{setViewVisibility(R.id.card_graph,android.view.View.VISIBLE);setImageViewBitmap(R.id.card_graph,graph(c,card));setContentDescription(R.id.card_graph,"Elevation of your walk")}
        }
        val key=listOf(card.title,card.note,far,up,height,(card.done*200).roundToInt(),card.graph.contentHashCode(),drawn?.let(System::identityHashCode),map?.label,map?.chosen,map?.missing).joinToString("|")
        return Notification.Builder(c,channel)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation).setColor(RED)
            .setContentTitle(card.title).setContentText(if(following)card.note else "$far · $up up")
            .setStyle(Notification.DecoratedCustomViewStyle()).setCustomBigContentView(views)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setShowWhen(!paused).setUsesChronometer(!paused).setWhen(System.currentTimeMillis()-elapsed)
            .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open).setCategory(Notification.CATEGORY_SERVICE)
            // The map card has its own buttons.
            .apply{if(drawn==null){addAction(Notification.Action.Builder(null,pause,toggle).build())
                if(map!=null&&!map.chosen)addAction(Notification.Action.Builder(null,"Show map",map.swap).build())
                else addAction(Notification.Action.Builder(null,"Open map",open).build())}}
            .addExtras(Bundle().apply{putCharSequence(KEY,key)})
            .build()
    }
    /** The card's map (null: the lock screen may not show where you are). [chosen]: the map
     * rather than the elevation; [image]: none yet, or none to be had ([missing]); [right]: its
     * zoom button is in the right corner. */
    class MapCard(val chosen:Boolean,val image:Bitmap?,val missing:Boolean,val right:Boolean,val label:String,val zoom:PendingIntent,val swap:PendingIntent)
    /** The map's size in dp: the notification's width less its margins and the figures. */
    fun mapSize(c:Context):Pair<Double,Double>{
        val m=c.resources.displayMetrics
        return (min(m.widthPixels/m.density,480f)-(if(android.os.Build.VERSION.SDK_INT>=31)101f else 32f)-107f).coerceAtLeast(120f).toDouble() to 190.0
    }
    /** The elevation, coloured as the map: what is ahead of the dot in red, walked in grey;
     * with no route to follow, the walk so far in red. */
    fun graph(c:Context,card:RecordingCard,wide:Float?=null,high:Float=GRAPH_DP):Bitmap{
        val metrics=c.resources.displayMetrics;val d=min(metrics.density,3f)
        val w=((wide?:min(metrics.widthPixels/metrics.density,480f)-72f)*d).roundToInt().coerceAtLeast(1);val h=(high*d).roundToInt()
        val out=Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888);val canvas=Canvas(out)
        val side=6.5f*d;val top=7f*d;val foot=h-6f*d;val last=card.graph.lastIndex
        fun x(i:Float)=side+(w-2*side)*i/last
        fun y(v:Float)=foot-(foot-top)*v/100f
        val at=card.done*last
        fun value(i:Float):Float{val a=i.toInt().coerceIn(0,last);val b=min(a+1,last);return card.graph[a]+(card.graph[b]-card.graph[a])*(i-a)}
        fun line(from:Float,to:Float)=Path().apply{moveTo(x(from),y(value(from)))
            for(i in from.toInt()+1..to.toInt())if(i<to)lineTo(x(i.toFloat()),y(card.graph[i].toFloat()))
            lineTo(x(to),y(value(to)))}
        val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{strokeJoin=Paint.Join.ROUND;strokeCap=Paint.Cap.ROUND}
        fun draw(from:Float,to:Float,colour:Int,fill:Int,width:Float){if(to-from<.01f)return
            val path=line(from,to)
            paint.style=Paint.Style.FILL;paint.color=colour;paint.alpha=fill
            canvas.drawPath(Path(path).apply{lineTo(x(to),h.toFloat());lineTo(x(from),h.toFloat());close()},paint)
            paint.style=Paint.Style.STROKE;paint.color=colour;paint.strokeWidth=width*d;canvas.drawPath(path,paint)}
        if(Recorder.guide==null)draw(0f,at,RED,56,2.4f)else{draw(0f,at,WALKED,40,1.8f);draw(at,last.toFloat(),RED,56,2.4f)}
        val cx=x(at);val cy=y(value(at))
        paint.style=Paint.Style.FILL;paint.color=RED;canvas.drawCircle(cx,cy,6f*d,paint);paint.color=android.graphics.Color.WHITE;canvas.drawCircle(cx,cy,3.3f*d,paint)
        return out
    }
}
