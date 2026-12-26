package nz.ridgeline.nativeapp

import android.view.*
import android.widget.*
import kotlin.math.*

/** The route bar. Three stops, as every bottom bar moves (SheetMotion): peek (the name row
 * only), compact (stats and tools) and expanded (the chart too). It slides to a stop and a
 * fling carries it on; only the × closes it. The map keeps its size: the bar lies over it
 * and the map's controls ride its top edge. */
internal class NativeSheet(private val root:FrameLayout,private val map:FrameLayout,private val what:String="route") {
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
                    if(abs(dy)>slop&&abs(dy)>abs(dx)){owning=true;begin(downY);drag(event.rawY);return true}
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
        background=android.graphics.drawable.GradientDrawable().apply{setColor(NativeUi.paper);val r=NativeUi.dp(context,20).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)};clipToOutline=true;elevation=NativeUi.dp(context,12).toFloat();visibility=View.GONE
    }
    val content=NativeUi.column(context).apply{setPadding(dp(16),0,dp(16),dp(8))}
    private val scroll by lazy{ScrollView(context).apply{isFillViewport=true;addView(content)}}
    private val grip=FrameLayout(context).apply{contentDescription="Resize $what panel";isClickable=true;isFocusable=true}
    /** The route's "Saving…" / "✓ Saved": small, before the × on the grip row. */
    val status=android.widget.TextView(context).apply{textSize=12f;maxLines=1;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_YES;accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE}
    /** The route's name at the start of the grip row, at both stops. A tap on it renames. */
    val title=android.widget.TextView(context).apply{textSize=16f;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE;setTextColor(NativeUi.ink)}
    /** Tapping the name: renames the route. */
    var onRename:(()->Unit)?=null
    private var titleName=""
    /** Sets the name; blank or the default shows a grey "Untitled route". */
    fun title(name:String){
        val untitled=name.isBlank()||name.trim()=="Untitled route"
        val text=if(untitled)"Untitled route" else name.trim()
        if(titleName!=text){titleName=text;title.text=text}
        title.setTextColor(if(untitled)NativeUi.muted else NativeUi.ink)
        title.setTypeface(null,if(untitled)android.graphics.Typeface.NORMAL else android.graphics.Typeface.BOLD)
        titled=true;placeHeader()
    }
    private var titled=false
    private val close=NativeUi.button(context,"×"){onClose()}.apply{contentDescription="Close $what";background=null;textSize=19f;setPadding(0,0,0,0)}
    private var asideView:View?=null
    /** A control at the end of the name row (Compare's "Line up starts"). With one, the × moves
     * up beside the handle, as on the track bar, and the control takes its place. */
    fun aside(v:View?){
        asideView?.let{grip.removeView(it)};asideView=v
        (close.layoutParams as FrameLayout.LayoutParams).let{it.gravity=Gravity.END or(if(v!=null)Gravity.TOP else Gravity.BOTTOM);close.layoutParams=it}
        if(v!=null){(v.parent as? ViewGroup)?.removeView(v);grip.addView(v,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.END or Gravity.BOTTOM).apply{marginEnd=dp(ASIDE_END_DP)})}
        placeHeader()
    }
    /** Back (top left of the grip row) to the offline page this route was opened over. */
    private val backArrow=NativeUi.backLabel(context,""){val back=onBack;onBack=null;placeBack();back?.invoke()}.apply{visibility=View.GONE;contentDescription="Back to offline maps"}
    private var onBack:(()->Unit)?=null
    /** Shows Back to [again] while this route is up (cleared when the sheet closes). */
    fun backTo(description:String="Back to offline maps",again:()->Unit){onBack=again;backArrow.contentDescription=description;placeBack()}
    private fun placeBack(){
        val v=if(onBack!=null)View.VISIBLE else View.GONE
        if(backArrow.visibility!=v){backArrow.visibility=v;placeHeader()}
    }
    /** 0 peek, 1 compact, 2 expanded (3 full height, with [tallStop]). */
    private var level=1
    /** A fourth stop near the top of the screen (the compare bar: room for its list and search over the keyboard). */
    var tallStop=false
    private fun topLevel()=if(tallStop)3 else 2
    private var startY=0f;private var startLevel=0;private var dragging=false;private var sliding=false
    private val tracker=SheetMotion.Tracker()
    private var visible=false
    var onSnap:(Boolean)->Unit={}
    var onClose:()->Unit={}
    /** Each settle: the stop it goes to (0 peek … 3 full height). */
    var onLevel:(Int)->Unit={}
    /** Height of the map the sheet covers now, following it while it moves (0 when hidden). */
    var onCover:(Int)->Unit={}
    /** Height of the map the sheet covers at its stop (0 when hidden), for framing. */
    var onInset:(Int)->Unit={}
    private fun dp(v:Int)=NativeUi.dp(context,v)
    init{
        // The handle sits at the top; the name, status and × share the row below it.
        grip.addView(View(context).apply{background=NativeUi.background(context,NativeUi.grip,3)},FrameLayout.LayoutParams(dp(32),dp(4),Gravity.CENTER_HORIZONTAL or Gravity.TOP).apply{topMargin=dp(HANDLE_TOP_DP)})
        grip.addView(close,FrameLayout.LayoutParams(dp(46),dp(ROW_DP),Gravity.END or Gravity.BOTTOM))
        panel.addView(grip,LinearLayout.LayoutParams(-1,dp(GRIP_DP)))
        grip.addView(title,FrameLayout.LayoutParams(-1,dp(ROW_DP),Gravity.START or Gravity.BOTTOM).apply{marginStart=dp(16)})
        grip.addView(backArrow,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.START or Gravity.BOTTOM))
        grip.addView(status,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.END or Gravity.BOTTOM).apply{marginEnd=dp(46)})
        // The name leaves room for the status and × at the end.
        status.addOnLayoutChangeListener{_,l,_,r,_,ol,_,orr,_->if(r-l!=orr-ol)placeHeader()}
        panel.addView(scroll,LinearLayout.LayoutParams(-1,0,1f))
        root.addView(panel,FrameLayout.LayoutParams(-1,dp(COMPACT_DP),Gravity.BOTTOM))
        root.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->if(visible&&!dragging&&!sliding)settle(level,false)}
        // A tap on the grip row: compact ⇄ expanded.
        grip.setOnClickListener{settle(if(level==1)2 else 1)}
        grip.setOnKeyListener{_,key,event->if(event.action==KeyEvent.ACTION_UP&&key in listOf(KeyEvent.KEYCODE_DPAD_UP,KeyEvent.KEYCODE_DPAD_DOWN)){settle(if(key==KeyEvent.KEYCODE_DPAD_UP)level+1 else level-1);true}else false}
        grip.setOnTouchListener{_,event->when(event.actionMasked){
            MotionEvent.ACTION_DOWN->{downOnTitle=onTitle(event.x,event.y);begin(event.rawY);true}
            MotionEvent.ACTION_MOVE->{drag(event.rawY);true}
            MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL->{finish(event.rawY,event.actionMasked==MotionEvent.ACTION_CANCEL,false);true}
            else->true
        }}
    }
    /** Height of the panel as laid out now. */
    private fun laidOut()=panel.layoutParams.height.takeIf{it>0}?:panel.height
    /** Height showing now (the panel less what is slid off the bottom). */
    private fun shown()=if(!visible&&panel.visibility!=View.VISIBLE)0f else (laidOut()-panel.translationY).coerceAtLeast(0f)
    private fun height(h:Int){if(panel.layoutParams.height!=h)panel.layoutParams=panel.layoutParams.apply{height=h}}
    private fun cover(){onCover(if(panel.visibility==View.VISIBLE)shown().toInt() else 0)}
    private fun begin(rawY:Float){
        panel.animate().cancel();sliding=false
        val now=shown();startY=rawY;startLevel=level;dragging=true;tracker.clear();tracker.add(rawY)
        // Pulled up from the lowest stop: the name and stats come back as it rises.
        if(level==0)lowStop(false)
        // Laid out at the tallest stop while dragged, slid down to where it was.
        val top=stops().last();height(top);panel.translationY=top-now
    }
    private fun drag(rawY:Float){
        if(!dragging)return
        tracker.add(rawY)
        val st=stops();val top=st.last()
        panel.translationY=(top-(st[startLevel]+startY-rawY)).coerceIn(0f,(top-st[0]).toFloat());cover()
    }
    /** [moved]: a drag from the sheet body (always a drag, never a tap). */
    private fun finish(rawY:Float,cancel:Boolean,moved:Boolean){
        if(!dragging)return
        dragging=false;tracker.add(rawY)
        val dy=startY-rawY
        if(cancel){settle(level);return}
        // A tap on the grip (no movement) works as a click.
        // A tap on the name renames: allowed the system's touch slop (a finger moves a few dp
        // while tapping; at 4 dp many taps on the name only nudged the bar).
        val slop=android.view.ViewConfiguration.get(context).scaledTouchSlop
        val rename=onRename
        if(!moved&&downOnTitle&&rename!=null&&startLevel>0&&abs(dy)<slop){settle(startLevel);rename();return}
        if(!moved&&abs(dy)<dp(4)){grip.performClick();return}
        settle(SheetMotion.release(stops(),shown(),tracker.speed(),dy,startLevel,NativeUi.dp(context,1).toFloat(),false))
    }
    /** The grip takes every touch (to drag); a tap on the low name, pencil included, renames. */
    private var downOnTitle=false
    private fun onTitle(x:Float,y:Float):Boolean{
        if(title.visibility!=View.VISIBLE||onRename==null||y<title.top)return false
        // From just left of the name to a little past its end (at least 120 dp: a short name is
        // easy to hit), never over the ×.
        val text=title.layout.let{l->if(l==null||l.lineCount==0)title.width.toFloat() else l.getLineWidth(0)}
        val end=minOf(maxOf(title.left+title.paddingLeft+text+dp(16),title.left+dp(120).toFloat()),title.right.toFloat())
        return x>=title.left-dp(10)&&x<=end
    }
    /** Height the compact stop must show below the grip (stats and tools), when known. */
    var compactContent:()->Int={0}
    /** While drawing: the height below the grip the lowest stop keeps (the tools row); null: the handle strip only. */
    var peekContent:()->Int?={null}
    /** While drawing: the view kept at the lowest stop (the tools row), raised to just under the
     * handle; everything else (the name, the stats) fades away there. */
    var peekView:()->View?={null}
    /** The lowest stop shows no text: the handle only, or while drawing the tools row alone,
     * raised to just under the handle. */
    private fun lowStop(low:Boolean){
        SheetMotion.stripHeader(header(),low)
        val keep=if(peekContent()!=null)peekView() else null
        val others=(0 until content.childCount).map{content.getChildAt(it)}.filter{it!==keep}
        if(keep!=null){SheetMotion.stripHeader(others,low);SheetMotion.stripHeader(listOf(scroll),false)}
        else{SheetMotion.stripHeader(listOf(scroll),low);SheetMotion.stripHeader(others,false)}
        val raise=if(low&&keep!=null)-dp(PEEK_RAISE_DP).toFloat() else 0f
        if(scroll.translationY!=raise)scroll.animate().translationY(raise).setDuration(SheetMotion.SLIDE_MS).start()
    }
    /** The grip row's header (name, status, ×, back): faded at the handle-only lowest stop. */
    private fun header()=(1 until grip.childCount).map{grip.getChildAt(it)}
    /** Heights shown at the peek, compact and expanded stops. */
    private fun stops():IntArray{val h=(root.height-root.paddingTop-root.paddingBottom).takeIf{it>0}?:context.resources.displayMetrics.heightPixels
        // At least the stats and tools as laid out (larger phone fonts), at most half the screen.
        val compact=min(max(dp(COMPACT_DP),dp(GRIP_DP)+compactContent()),(h*.5).toInt())
        val expanded=min(h-dp(80),max(compact+dp(80),(h*.64).toInt()))
        val peek=peekContent()?.let{dp(GRIP_DP-PEEK_RAISE_DP)+it}?:dp(SheetMotion.STRIP_DP)
        return if(tallStop)intArrayOf(peek,compact,expanded,max(expanded+dp(24),h-dp(TALL_GAP_DP))) else intArrayOf(peek,compact,expanded)}
    fun expanded()=level>=2
    /** Back to the top of the bar's content. */
    fun scrollToTop(){scroll.smoothScrollTo(0,0)}
    /** At the full-height stop ([tallStop]). */
    fun tall()=tallStop&&level==3
    fun lowered()=level==0
    /** Applies the current stop again (map size and cover). */
    fun refresh()=settle(level,false)
    /** Back: a raised bar comes down a stop first (as the track bar). */
    fun lower():Boolean{if(!visible||level<2)return false;settle(level-1);return true}
    fun show(value:Boolean){
        if(visible==value)return
        visible=value
        if(value){
            // Slides up from below the screen to compact.
            panel.animate().cancel();level=1
            val st=stops();height(st[1]);panel.translationY=st[1].toFloat();panel.visibility=View.VISIBLE
            onSnap(false);placeHeader();settle(1)
        }else{
            onBack=null;placeBack()
            onInset(0);sliding=true
            SheetMotion.slide(panel,laidOut().toFloat(),SheetMotion.CLOSE_MS,{cover()}){sliding=false;if(!visible){panel.visibility=View.GONE;onCover(0)}}
        }
    }
    fun settle(next:Int,animate:Boolean=true){
        level=next.coerceIn(0,topLevel())
        if(!visible)return
        onLevel(level)
        val st=stops();val target=st[level].toFloat();val from=shown()
        if(map.layoutParams.height!=-1)map.layoutParams=map.layoutParams.apply{height=-1}
        onInset(target.toInt())
        grip.contentDescription="Resize $what panel · ${when(level){3->"full height";2->"expanded";1->"compact";else->"lowered"}}"
        placeHeader()
        lowStop(level==0)
        fun go(translation:Float,end:()->Unit={}){
            if(!animate){panel.animate().cancel();sliding=false;panel.translationY=translation;cover();end();return}
            sliding=true;SheetMotion.slide(panel,translation,update={cover()}){sliding=false;end()}
        }
        // Below expanded the bar is laid out compact; the peek is compact slid down to the name row.
        // Expanded and full height are laid out at their own height.
        val lay=if(level>=2)st[level] else st[1]
        val rest=lay-target;val now=level
        if(laidOut()>lay&&from>target+1){
            // Down from a taller stop: slid down while still tall, then laid out at this stop.
            go(laidOut()-target){if(!dragging&&(level==now||(now<2&&level<2))){height(lay);panel.translationY=rest;onSnap(level>=2);cover()}}
        }else if(level>=2){
            // Up to expanded: laid out tall at once (the chart shows), slid up from where it was.
            height(lay);onSnap(true);panel.translationY=lay-from;go(0f)
        }else{
            // Compact or peek: laid out compact, slid into place.
            height(st[1]);onSnap(false);panel.translationY=st[1]-from;go(rest)
        }
    }
    /** The same at both stops: name at the start, status small before the ×. */
    private fun placeHeader(){
        val v=if(titled)View.VISIBLE else View.GONE;if(title.visibility!=v)title.visibility=v
        if(status.parent!==grip){
            (status.parent as? ViewGroup)?.removeView(status)
            grip.addView(status,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.END or Gravity.BOTTOM).apply{marginEnd=dp(46)})
        }
        val tp=title.layoutParams as FrameLayout.LayoutParams
        val start=if(backArrow.visibility==View.VISIBLE)dp(44) else dp(16)
        if(tp.marginStart!=start){tp.marginStart=start;title.layoutParams=tp}
        val room=(asideView?.let{it.measuredWidth.coerceAtLeast(dp(120))+dp(ASIDE_END_DP)+dp(8)}?:dp(46))+(if(status.parent===grip&&status.visibility==View.VISIBLE)status.width+dp(8) else 0)
        if(tp.marginEnd!=room){tp.marginEnd=room;title.layoutParams=tp}
        title.contentDescription="$titleName. Rename route"
    }
    companion object{
        /** The map left above the full-height stop. */
        const val TALL_GAP_DP=56
        /** Compact stop: grip, stats and tools. */
        const val COMPACT_DP=132
        /** Top of the sheet that drags it: grip, route name and stats. */
        const val DRAG_ZONE_DP=130
        /** The handle sits as far down as on every bar (centred in their 28 dp grip row). */
        const val HANDLE_TOP_DP=12
        /** Grip row: the handle above a [ROW_DP] row of name, status and ×. */
        const val GRIP_DP=44
        /** How far the content rises at the lowest stop while drawing: the name row's height. */
        const val PEEK_RAISE_DP=GRIP_DP-18
        const val ROW_DP=28
        /** An aside's gap from the bar's right edge: clear of the ×'s 46 dp column. */
        const val ASIDE_END_DP=52
    }
}
