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
 * opened out (as the lock screen shows it), the card with its graph and figures. */
internal object RecordingNotice{
    /** Everything it says, to tell whether it has changed (its clock runs by itself). */
    const val KEY="nz.ridgeline.nativeapp.CARD"
    private const val RED=0xffe8402c.toInt()
    /** Reads on a light and a dark notification alike. */
    private const val AHEAD=0xff8a9099.toInt()
    private const val GRAPH_DP=46f

    fun build(c:Context,channel:String,card:RecordingCard,paused:Boolean,elapsed:Long,distance:Double,ascent:Double,altitude:Double?,open:PendingIntent,toggle:PendingIntent):Notification{
        val far=FieldGeo.distance(distance);val up=FieldGeo.height(ascent);val height=altitude?.let(FieldGeo::height)?:"—"
        val following=Recorder.guide!=null
        val views=RemoteViews(c.packageName,R.layout.recording_card).apply{
            setTextViewText(R.id.card_title,card.title);setTextViewText(R.id.card_note,card.note)
            setViewVisibility(R.id.card_note,if(card.note.isEmpty())android.view.View.GONE else android.view.View.VISIBLE)
            setChronometer(R.id.card_time,SystemClock.elapsedRealtime()-elapsed,null,!paused)
            setTextViewText(R.id.card_distance,far);setTextViewText(R.id.card_climbed,up);setTextViewText(R.id.card_height,height)
            if(card.graph.isEmpty())setViewVisibility(R.id.card_graph,android.view.View.GONE)
            else{setViewVisibility(R.id.card_graph,android.view.View.VISIBLE);setImageViewBitmap(R.id.card_graph,graph(c,card));setContentDescription(R.id.card_graph,"Elevation of your walk")}
        }
        val key=listOf(card.title,card.note,far,up,height,(card.done*200).roundToInt(),card.graph.contentHashCode()).joinToString("|")
        return Notification.Builder(c,channel)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation).setColor(RED)
            .setContentTitle(card.title).setContentText(if(following)card.note else "$far · $up up")
            .setStyle(Notification.DecoratedCustomViewStyle()).setCustomBigContentView(views)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setShowWhen(!paused).setUsesChronometer(!paused).setWhen(System.currentTimeMillis()-elapsed)
            .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open).setCategory(Notification.CATEGORY_SERVICE)
            .addAction(Notification.Action.Builder(null,if(paused)"Resume" else "Pause",toggle).build())
            .addAction(Notification.Action.Builder(null,"Open map",open).build())
            .addExtras(Bundle().apply{putCharSequence(KEY,key)})
            .build()
    }
    /** The elevation: walked in red up to a dot, what is ahead in grey. */
    fun graph(c:Context,card:RecordingCard):Bitmap{
        val metrics=c.resources.displayMetrics;val d=min(metrics.density,3f)
        val w=((min(metrics.widthPixels/metrics.density,480f)-72f)*d).roundToInt().coerceAtLeast(1);val h=(GRAPH_DP*d).roundToInt()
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
        draw(at,last.toFloat(),AHEAD,40,1.8f);draw(0f,at,RED,56,2.4f)
        val cx=x(at);val cy=y(value(at))
        paint.style=Paint.Style.FILL;paint.color=RED;canvas.drawCircle(cx,cy,6f*d,paint);paint.color=android.graphics.Color.WHITE;canvas.drawCircle(cx,cy,3.3f*d,paint)
        return out
    }
}
