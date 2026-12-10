package nz.ridgeline.nativeapp

import android.view.*
import android.widget.*
import kotlin.math.*

/** Two Capacitor stops. Dragging transforms/clips; map resizes only at gesture boundaries. */
internal class NativeSheet(private val root:FrameLayout,private val map:FrameLayout) {
    private val context=root.context
    /** Vertical drags that start on the top of the sheet (grip, route name and
     * stats) move it too, not only the thin grip, which was easy to miss. */
    private inner class Panel:LinearLayout(context){
        private val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop
        private var downX=0f;private var downY=0f;private var candidate=false;private var owning=false
        override fun onInterceptTouchEvent(event:MotionEvent):Boolean{
            when(event.actionMasked){
                MotionEvent.ACTION_DOWN->{downX=event.rawX;downY=event.rawY;owning=false;candidate=event.y>=dp(GRIP_DP)&&event.y<dp(DRAG_ZONE_DP)} // The grip handles its own drags.
                MotionEvent.ACTION_MOVE->if(candidate&&!owning){
                    val dy=event.rawY-downY;val dx=event.rawX-downX
                    if(abs(dy)>slop&&abs(dy)>abs(dx)){owning=true;begin(downY);return true}
                }
                MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL->candidate=false
            }
            return false
        }
        override fun onTouchEvent(event:MotionEvent):Boolean{
            if(!owning)return super.onTouchEvent(event)
            when(event.actionMasked){
                MotionEvent.ACTION_MOVE->drag(event.rawY)
                MotionEvent.ACTION_UP->{owning=false;finish(event.rawY,false,true)}
                MotionEvent.ACTION_CANCEL->{owning=false;finish(event.rawY,true,true)}
            }
            return true
        }
    }
    val panel:LinearLayout=Panel().apply{orientation=LinearLayout.VERTICAL
        background=android.graphics.drawable.GradientDrawable().apply{setColor(NativeUi.paper);val r=NativeUi.dp(context,20).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)};clipToOutline=true;elevation=NativeUi.dp(context,8).toFloat();visibility=View.GONE
    }
    val content=NativeUi.column(context).apply{setPadding(dp(16),0,dp(16),dp(8))}
    private val grip=FrameLayout(context).apply{contentDescription="Resize route panel";isClickable=true;isFocusable=true}
    /** Small text at the start of the grip row (the route's "Saving…" / "✓ Saved"), as the offline
     * pages put their title there: seen whether the sheet is low or raised. */
    val status=android.widget.TextView(context).apply{textSize=12f;maxLines=1;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_YES;accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE}
    /** The route's name at the start of the grip row while the sheet is low (the name box
     * shows it when raised). A tap on it raises the sheet, like the grip. */
    val title=android.widget.TextView(context).apply{textSize=16f;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE;setTextColor(NativeUi.ink)}
    /** Sets the low sheet's name; blank or the default shows a grey "Untitled route". */
    fun title(name:String){
        val untitled=name.isBlank()||name.trim()=="Untitled route"
        val text=if(untitled)"Untitled route" else name.trim()
        if(title.text.toString()!=text)title.text=text
        title.setTextColor(if(untitled)NativeUi.muted else NativeUi.ink)
        title.setTypeface(null,if(untitled)android.graphics.Typeface.NORMAL else android.graphics.Typeface.BOLD)
        titled=true;placeHeader()
    }
    private var titled=false
    private var index=0
    private var startY=0f;private var startHeight=0;private var dragged=false;private var dragging=false
    private var visible=false
    var onSnap:(Boolean)->Unit={}
    var onClose:()->Unit={}
    /** Height of the map the sheet covers now, following it while dragged (0 when hidden). */
    var onCover:(Int)->Unit={}
    /** Height of the map the sheet covers at its stop (0 when hidden), for framing. */
    var onInset:(Int)->Unit={}
    private fun dp(v:Int)=NativeUi.dp(context,v)
    init{
        // The handle sits at the top; the name, status and × share the row below it.
        grip.addView(View(context).apply{background=NativeUi.background(context,NativeUi.grip,3)},FrameLayout.LayoutParams(dp(32),dp(4),Gravity.CENTER_HORIZONTAL or Gravity.TOP).apply{topMargin=dp(6)})
        grip.addView(NativeUi.button(context,"×"){onClose()}.apply{contentDescription="Close route";background=null;textSize=19f;setPadding(0,0,0,0)},FrameLayout.LayoutParams(dp(46),dp(ROW_DP),Gravity.END or Gravity.BOTTOM))
        panel.addView(grip,LinearLayout.LayoutParams(-1,dp(GRIP_DP)))
        grip.addView(title,FrameLayout.LayoutParams(-1,dp(ROW_DP),Gravity.START or Gravity.BOTTOM).apply{marginStart=dp(16)})
        grip.addView(status,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.START or Gravity.BOTTOM).apply{marginStart=dp(16)})
        // The name leaves room for the status and × at the end.
        status.addOnLayoutChangeListener{_,l,_,r,_,ol,_,orr,_->if(r-l!=orr-ol)placeHeader()}
        panel.addView(ScrollView(context).apply{isFillViewport=true;addView(content)},LinearLayout.LayoutParams(-1,0,1f))
        root.addView(panel,FrameLayout.LayoutParams(-1,dp(COMPACT_DP),Gravity.BOTTOM))
        root.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->if(visible&&!dragging)settle(index)}
        grip.setOnClickListener{settle(1-index)}
        grip.setOnKeyListener{_,key,event->if(event.action==KeyEvent.ACTION_UP&&key in listOf(KeyEvent.KEYCODE_DPAD_UP,KeyEvent.KEYCODE_DPAD_DOWN)){settle(if(key==KeyEvent.KEYCODE_DPAD_UP)1 else 0);true}else false}
        grip.setOnTouchListener{_,event->when(event.actionMasked){
            MotionEvent.ACTION_DOWN->{begin(event.rawY);true}
            MotionEvent.ACTION_MOVE->{drag(event.rawY);true}
            MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL->{finish(event.rawY,event.actionMasked==MotionEvent.ACTION_CANCEL,false);true}
            else->true
        }}
    }
    private fun begin(rawY:Float){
        startY=rawY;startHeight=panel.height;dragged=false;dragging=true
        panel.layoutParams=panel.layoutParams.apply{height=stops()[1]};panel.translationY=(stops()[1]-startHeight).toFloat()
    }
    private fun drag(rawY:Float){
        if(!dragging)return
        val delta=startY-rawY;dragged=dragged||abs(delta)>dp(4);val h=(startHeight+delta).toInt().coerceIn(stops()[0],stops()[1])
        panel.translationY=(stops()[1]-h).toFloat();onCover(h)
    }
    /** [moved]: a drag from the sheet body (always a drag, never a tap). */
    private fun finish(rawY:Float,cancel:Boolean,moved:Boolean){
        if(!dragging)return
        val delta=startY-rawY;val h=stops()[1]-panel.translationY
        var next=if(abs(h-stops()[0])<abs(h-stops()[1]))0 else 1
        if(!dragged&&!moved)next=1-index else if(abs(delta)>dp(32)&&next==index)next=(index+if(delta>0)1 else -1).coerceIn(0,1)
        dragging=false;settle(if(cancel)index else next)
    }
    /** Height the compact stop must show below the grip (stats and tools), when known. */
    var compactContent:()->Int={0}
    private fun stops():IntArray{val h=(root.height-root.paddingTop-root.paddingBottom).takeIf{it>0}?:context.resources.displayMetrics.heightPixels
        // At least the stats and tools as laid out (larger phone fonts), at most half the screen.
        val compact=min(max(dp(COMPACT_DP),dp(GRIP_DP)+compactContent()),(h*.5).toInt())
        return intArrayOf(compact,min(h-dp(80),max(compact+dp(80),(h*.64).toInt())))}
    fun expanded()=index==1
    /** Applies the current stop again (map size and cover). */
    fun refresh()=settle(index)
    fun show(value:Boolean){if(visible==value)return;visible=value;panel.visibility=if(value)View.VISIBLE else View.GONE;settle(index)}
    fun settle(next:Int){
        index=next.coerceIn(0,1);panel.translationY=0f
        val h=if(visible)stops()[index]else 0
        if(panel.layoutParams.height!=h&&visible)panel.layoutParams=panel.layoutParams.apply{height=h}
        // The map keeps its size (resizing it made the renderer reload): the sheet
        // lies over it, the map's controls ride above it and framing uses the map above.
        if(map.layoutParams.height!=-1)map.layoutParams=map.layoutParams.apply{height=-1}
        onCover(h);onInset(h)
        grip.contentDescription="Resize route panel · ${if(index==1)"expanded"else"compact"}"
        placeHeader()
        onSnap(index==1)
    }
    /** Low: name at the start, status small before the ×. Raised: status at the start (the
     * name box below has the name). */
    private fun placeHeader(){
        val low=titled&&index==0
        val v=if(low)View.VISIBLE else View.GONE;if(title.visibility!=v)title.visibility=v
        val sp=status.layoutParams as FrameLayout.LayoutParams
        val gravity=(if(low)Gravity.END else Gravity.START) or Gravity.BOTTOM
        val start=if(low)0 else dp(16);val end=if(low)dp(46) else 0
        if(sp.gravity!=gravity||sp.marginStart!=start||sp.marginEnd!=end){sp.gravity=gravity;sp.marginStart=start;sp.marginEnd=end;status.layoutParams=sp}
        val tp=title.layoutParams as FrameLayout.LayoutParams
        val room=dp(46)+(if(status.visibility==View.VISIBLE)status.width+dp(8) else 0)
        if(tp.marginEnd!=room){tp.marginEnd=room;title.layoutParams=tp}
        title.contentDescription=title.text.toString()+". Tap to expand"
    }
    companion object{
        /** Compact (lowest) stop: grip, stats and tools, a little tighter (was 136 dp). */
        const val COMPACT_DP=124
        /** Top of the sheet that drags it: grip, route name and stats. */
        const val DRAG_ZONE_DP=122
        /** Grip row: the handle above a [ROW_DP] row of name, status and ×. */
        const val GRIP_DP=36
        const val ROW_DP=28
    }
}
