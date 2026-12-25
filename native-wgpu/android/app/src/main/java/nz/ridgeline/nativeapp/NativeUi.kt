package nz.ridgeline.nativeapp

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.*

/** Shared native equivalents of the Capacitor paper/green/orange controls. */
internal object NativeUi {
    /** Dark colours when the phone is in dark mode (MainActivity sets this before any view). */
    @Volatile var dark=false
    val paper get()=if(dark)Color.rgb(24,25,28) else Color.rgb(250,250,250)
    val ink get()=if(dark)Color.rgb(230,232,235) else Color.rgb(34,37,42)
    val muted get()=if(dark)Color.rgb(154,160,168) else Color.rgb(98,103,111)
    /** The accent (signal red): ticks, progress, highlights. */
    val orange=Color.rgb(224,62,45)
    val line get()=if(dark)Color.rgb(60,64,71) else Color.rgb(216,219,224)
    /** Buttons, fields and map controls. */
    val surface get()=if(dark)Color.rgb(36,38,42) else Color.WHITE
    /** Chips, tabs, the search field and thumbnails. */
    val chip get()=if(dark)Color.rgb(44,47,52) else Color.rgb(236,238,241)
    /** Notes over the map (status, credits, hints). */
    val glass get()=if(dark)Color.argb(235,28,29,32) else Color.argb(235,255,255,255)
    /** Text on a filled (ink) control. */
    val onInk get()=if(dark)Color.rgb(22,23,26) else Color.WHITE
    /** Orange text links. */
    val link get()=if(dark)Color.rgb(240,103,90) else Color.rgb(194,51,31)
    /** Field hints and secondary details. */
    val hint get()=if(dark)Color.rgb(128,134,142) else Color.rgb(138,143,151)
    val detail get()=if(dark)Color.rgb(150,156,164) else Color.rgb(123,128,136)
    /** The drag handle on bottom bars. */
    val grip get()=if(dark)Color.rgb(110,115,123) else Color.rgb(141,145,152)
    fun dp(context:Context,value:Int)=(value*context.resources.displayMetrics.density+.5f).toInt()
    fun background(context:Context,color:Int=paper,radius:Int=10,stroke:Boolean=false)=GradientDrawable().apply{
        setColor(color);cornerRadius=dp(context,radius).toFloat();if(stroke)setStroke(dp(context,1),line)
    }
    /** Segmented choice: the chosen one filled. The view's tag (a Runnable) shows the choice again. */
    fun segmented(activity:Context,labels:List<String>,selected:()->Int,height:Int=34,size:Float=13f,choose:(Int)->Unit):LinearLayout{
        val row=LinearLayout(activity).apply{background=NativeUi.background(activity,chip,if(height<34)9 else 11);setPadding(dp(activity,3),dp(activity,3),dp(activity,3),dp(activity,3))}
        val views=labels.map{l->TextView(activity).apply{text=l;textSize=size;gravity=android.view.Gravity.CENTER;isClickable=true;maxLines=1}}
        fun style(){for((i,v)in views.withIndex()){val on=i==selected();v.setTextColor(if(on)onInk else ink);v.setTypeface(null,if(on)android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL);v.background=if(on)NativeUi.background(activity,ink,8)else NativeUi.pressable(activity,null)}}
        for((i,v)in views.withIndex()){v.setOnClickListener{choose(i);style()};row.addView(v,LinearLayout.LayoutParams(0,dp(activity,height),1f))}
        style();row.tag=Runnable{style()};return row
    }
    fun text(context:Context,value:String,size:Float=13f)=TextView(context).apply{text=value;textSize=size;setTextColor(ink)}
    fun heading(context:Context,value:String)=text(context,value,19f).apply{setTypeface(null,Typeface.BOLD);setPadding(0,dp(context,12),0,dp(context,10))}
    fun button(context:Context,value:String,primary:Boolean=false,action:()->Unit)=Button(context).apply{
        text=value;isAllCaps=false;textSize=12f;minimumHeight=dp(context,44);minimumWidth=0
        // No Material press elevation: its shadow drew dark, uneven corners.
        stateListAnimator=null;elevation=0f
        setTextColor(if(primary)onInk else ink);setPadding(dp(context,9),0,dp(context,9),0)
        background=pressable(context,background(context,if(primary)ink else surface,7,true))
        setOnClickListener{action()}
    }
    /** Visible touch feedback on every control (a ripple over its background). */
    fun pressable(context:Context,content:android.graphics.drawable.Drawable?)=android.graphics.drawable.RippleDrawable(
        android.content.res.ColorStateList.valueOf(if(dark)Color.argb(50,255,255,255)else Color.argb(40,35,61,52)),content,
        if(content==null)GradientDrawable().apply{setColor(Color.WHITE);cornerRadius=dp(context,8).toFloat()}else null)
    /** When, in a few words, as apps commonly put it (GitHub's Primer guidance): "just now", "5 min
     * ago", "3 h ago" (within a day), "yesterday", "3 days ago" (within a week), "2 Nov", "2 Mar 2025". */
    fun ago(millis:Long,now:Long=System.currentTimeMillis()):String{
        val zone=java.util.TimeZone.getDefault()
        fun day(t:Long)=java.util.Calendar.getInstance(zone).apply{timeInMillis=t;set(java.util.Calendar.HOUR_OF_DAY,0);set(java.util.Calendar.MINUTE,0);set(java.util.Calendar.SECOND,0);set(java.util.Calendar.MILLISECOND,0)}.timeInMillis
        val days=((day(now)-day(millis))/86_400_000L).toInt()
        val year=java.util.Calendar.getInstance(zone).apply{timeInMillis=millis}.get(java.util.Calendar.YEAR)==java.util.Calendar.getInstance(zone).apply{timeInMillis=now}.get(java.util.Calendar.YEAR)
        val minutes=((now-millis)/60_000L).toInt()
        return when{minutes<1->"just now";minutes<60->"$minutes min ago";minutes<24*60&&days<=1->"${minutes/60} h ago"
            days<=0->"today";days==1->"yesterday";days<7->"$days days ago"
            else->java.text.SimpleDateFormat(if(year)"d MMM" else "d MMM yyyy",java.util.Locale.getDefault()).format(java.util.Date(millis))}
    }
    /** An empty list's note: a grey line icon, a title, a line on what goes here and a button to start. */
    fun emptyState(context:Context,icon:EmptyIcon.Kind,title:String,body:String,action:String,start:()->Unit)=column(context).apply{
        gravity=android.view.Gravity.CENTER_HORIZONTAL;setPadding(dp(context,10),dp(context,26),dp(context,10),dp(context,16))
        addView(View(context).apply{background=EmptyIcon(icon);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO},LinearLayout.LayoutParams(dp(context,40),dp(context,40)))
        addView(text(context,title,14.5f).apply{setTypeface(null,Typeface.BOLD);gravity=android.view.Gravity.CENTER;setPadding(0,dp(context,10),0,0)})
        addView(text(context,body,12.5f).apply{setTextColor(muted);gravity=android.view.Gravity.CENTER;setLineSpacing(0f,1.15f);setPadding(0,dp(context,5),0,0)})
        addView(button(context,"＋  $action",action=start).apply{textSize=12.5f;setTypeface(null,Typeface.BOLD);setPadding(dp(context,16),0,dp(context,16),0)},LinearLayout.LayoutParams(-2,dp(context,40)).apply{topMargin=dp(context,14)})
    }
    /** The empty lists' line icons (24-unit box, grey). */
    class EmptyIcon(private val kind:Kind):android.graphics.drawable.Drawable(){
        enum class Kind{ROUTE,MAP}
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeCap=android.graphics.Paint.Cap.ROUND;strokeJoin=android.graphics.Paint.Join.ROUND}
        override fun draw(canvas:android.graphics.Canvas){
            val b=bounds;val u=b.width()/24f;canvas.save();canvas.translate(b.left.toFloat(),b.top.toFloat());canvas.scale(u,u)
            paint.color=if(dark)Color.rgb(120,126,134) else Color.rgb(163,170,177);paint.strokeWidth=1.6f
            val path=android.graphics.Path()
            when(kind){
                Kind.ROUTE->{canvas.drawCircle(5f,18f,2f,paint);canvas.drawCircle(19f,6f,2f,paint)
                    path.moveTo(7f,18f);path.lineTo(13f,18f);path.arcTo(10f,12f,16f,18f,90f,-180f,false);path.lineTo(11f,12f);path.arcTo(8f,6f,14f,12f,90f,180f,false);path.lineTo(17f,6f)}
                Kind.MAP->{path.moveTo(3f,6f);path.lineTo(9f,4f);path.lineTo(15f,6f);path.lineTo(21f,4f);path.lineTo(21f,18f);path.lineTo(15f,20f);path.lineTo(9f,18f);path.lineTo(3f,20f);path.close()
                    path.moveTo(9f,4f);path.lineTo(9f,18f);path.moveTo(15f,6f);path.lineTo(15f,20f)}
            }
            canvas.drawPath(path,paint);canvas.restore()
        }
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    fun column(context:Context)=LinearLayout(context).apply{orientation=LinearLayout.VERTICAL}
    fun space(parent:LinearLayout,height:Int=10){parent.addView(View(parent.context),LinearLayout.LayoutParams(1,dp(parent.context,height)))}
    fun divider(parent:LinearLayout){parent.addView(View(parent.context).apply{setBackgroundColor(line)},LinearLayout.LayoutParams(-1,dp(parent.context,1)).apply{topMargin=dp(parent.context,10);bottomMargin=dp(parent.context,10)})}
    /** Back: a dark arrow (with a page's name only where it is given, as Te Araroa's sections). */
    fun backLabel(context:Context,text:String,onClick:()->Unit)=android.widget.TextView(context).apply{
        this.text=text;textSize=14f;setTextColor(ink);setTypeface(android.graphics.Typeface.create("sans-serif-medium",android.graphics.Typeface.NORMAL));gravity=android.view.Gravity.CENTER_VERTICAL
        maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;includeFontPadding=false
        setCompoundDrawablesRelativeWithIntrinsicBounds(LineIcon(context,ink,LineIcon.BACK),null,null,null);compoundDrawablePadding=dp(context,6)
        setPadding(dp(context,12),0,dp(context,10),0);isClickable=true;background=pressable(context,null);contentDescription="Back";setOnClickListener{onClick()}}
}

/** A thin drawn chevron (back, previous or next), centred in its bounds: crisper and better
 * placed than a "‹" character, which sits high and small. */
internal class Chevron(context:Context,private val colour:Int,private val left:Boolean,sizeDp:Float=13f):android.graphics.drawable.Drawable(){
    private val density=context.resources.displayMetrics.density
    private val h=(sizeDp*density).toInt();private val w=(sizeDp*.62f*density).toInt()
    private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=2.2f*density
        strokeCap=android.graphics.Paint.Cap.ROUND;strokeJoin=android.graphics.Paint.Join.ROUND;color=colour}
    override fun draw(canvas:android.graphics.Canvas){
        val b=bounds;val cx=b.exactCenterX();val cy=b.exactCenterY();val hw=w*.38f;val hh=h*.42f
        val path=android.graphics.Path()
        if(left){path.moveTo(cx+hw,cy-hh);path.lineTo(cx-hw,cy);path.lineTo(cx+hw,cy+hh)}else{path.moveTo(cx-hw,cy-hh);path.lineTo(cx+hw,cy);path.lineTo(cx-hw,cy+hh)}
        canvas.drawPath(path,paint)
    }
    override fun getIntrinsicWidth()=w
    override fun getIntrinsicHeight()=h
    override fun setAlpha(alpha:Int){paint.alpha=alpha}
    override fun setColorFilter(filter:android.graphics.ColorFilter?){paint.colorFilter=filter}
    @Deprecated("Deprecated in Java") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
}

/** A small ⓘ: a ring with an italic i, sized to sit in a line of text. */
internal class InfoDot(context:Context,private val colour:Int,sizeDp:Float=15f):android.graphics.drawable.Drawable(){
    private val density=context.resources.displayMetrics.density;private val size=(sizeDp*density).toInt()
    private val ring=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=1.4f*density;color=colour}
    private val letter=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{color=colour;textAlign=android.graphics.Paint.Align.CENTER;textSize=size*.62f
        typeface=android.graphics.Typeface.create(android.graphics.Typeface.SERIF,android.graphics.Typeface.BOLD_ITALIC)}
    override fun draw(canvas:android.graphics.Canvas){
        val b=bounds;val r=b.width()/2f-ring.strokeWidth;canvas.drawCircle(b.exactCenterX(),b.exactCenterY(),r,ring)
        canvas.drawText("i",b.exactCenterX(),b.exactCenterY()-(letter.descent()+letter.ascent())/2,letter)
    }
    override fun getIntrinsicWidth()=size
    override fun getIntrinsicHeight()=size
    override fun setAlpha(alpha:Int){ring.alpha=alpha;letter.alpha=alpha}
    override fun setColorFilter(filter:android.graphics.ColorFilter?){ring.colorFilter=filter;letter.colorFilter=filter}
    @Deprecated("Deprecated in Java") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
}

/** A small line icon drawn in [colour]: the back arrow (←) or undo (↶), on a 20-unit grid. */
internal class LineIcon(context:Context,private val colour:Int,private val kind:Int,sizeDp:Float=19f):android.graphics.drawable.Drawable(){
    companion object{const val BACK=0;const val UNDO=1}
    private val density=context.resources.displayMetrics.density;private val size=(sizeDp*density).toInt()
    private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=2.1f*density
        strokeCap=android.graphics.Paint.Cap.ROUND;strokeJoin=android.graphics.Paint.Join.ROUND;color=colour}
    override fun draw(canvas:android.graphics.Canvas){
        val b=bounds;val k=b.width()/20f;canvas.save();canvas.translate(b.left.toFloat(),b.top+(b.height()-b.width())/2f);canvas.scale(k,k)
        paint.strokeWidth=2.1f*density/k
        val p=android.graphics.Path()
        if(kind==BACK){p.moveTo(16f,10f);p.lineTo(4f,10f);p.moveTo(9f,4.5f);p.lineTo(3.5f,10f);p.lineTo(9f,15.5f)}
        else{p.moveTo(7.5f,3.5f);p.lineTo(3.5f,7.5f);p.lineTo(7.5f,11.5f);p.moveTo(3.8f,7.5f);p.lineTo(12f,7.5f)
            p.arcTo(android.graphics.RectF(7.5f,7.5f,16.5f,16.5f),-90f,180f);p.lineTo(8.5f,16.5f)}
        canvas.drawPath(p,paint);canvas.restore()
    }
    override fun getIntrinsicWidth()=size
    override fun getIntrinsicHeight()=size
    override fun setAlpha(alpha:Int){paint.alpha=alpha}
    override fun setColorFilter(filter:android.graphics.ColorFilter?){paint.colorFilter=filter}
    @Deprecated("Deprecated in Java") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
}

/** An icon in a line of text, centred on the text and leaving its line height as it is
 * (a larger character there pushed the words down and cut them off). */
internal class CentredIconSpan(private val icon:android.graphics.drawable.Drawable):android.text.style.ReplacementSpan(){
    override fun getSize(paint:android.graphics.Paint,text:CharSequence?,start:Int,end:Int,fm:android.graphics.Paint.FontMetricsInt?)=icon.intrinsicWidth
    override fun draw(canvas:android.graphics.Canvas,text:CharSequence?,start:Int,end:Int,x:Float,top:Int,y:Int,bottom:Int,paint:android.graphics.Paint){
        val fm=paint.fontMetricsInt;val centre=y+(fm.ascent+fm.descent)/2f;val h=icon.intrinsicHeight
        icon.setBounds(x.toInt(),(centre-h/2f).toInt(),x.toInt()+icon.intrinsicWidth,(centre+h/2f).toInt());icon.draw(canvas)
    }
}

/** A small circular progress ring: a pale track and an accent arc that fills clockwise. */
internal class ProgressRing(context:Context):android.view.View(context){
    var fraction=0f;set(v){val c=v.coerceIn(0f,1f);if(c!=field){field=c;invalidate()}}
    private val density=context.resources.displayMetrics.density
    private val track=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=3f*density;color=NativeUi.line}
    private val arc=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{style=android.graphics.Paint.Style.STROKE;strokeWidth=3f*density;strokeCap=android.graphics.Paint.Cap.ROUND;color=NativeUi.orange}
    override fun onDraw(canvas:android.graphics.Canvas){
        val inset=track.strokeWidth/2+density;val box=android.graphics.RectF(inset,inset,width-inset,height-inset)
        canvas.drawOval(box,track);if(fraction>0f)canvas.drawArc(box,-90f,360f*fraction,false,arc)
    }
}
