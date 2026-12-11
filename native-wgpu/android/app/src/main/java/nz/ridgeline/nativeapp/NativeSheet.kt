package nz.ridgeline.nativeapp

import android.view.*
import android.widget.*
import kotlin.math.*

/** The route bar. Two stops, as every bottom bar moves (SheetMotion): compact (stats and
 * tools) and expanded (the chart too). It slides to a stop, a fling carries it on, and
 * pulled down firmly from compact it closes. The map keeps its size: the bar lies over it
 * and the map's controls ride its top edge. */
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
    private val grip=FrameLayout(context).apply{contentDescription="Resize route panel";isClickable=true;isFocusable=true}
    /** The route's "Saving…" / "✓ Saved": small, before the × while the bar is low; at the
     * right end of the name box ([raisedStatus]) when it is raised. */
    val status=android.widget.TextView(context).apply{textSize=12f;maxLines=1;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE
        importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_YES;accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE}
    /** Where [status] goes while the bar is raised (the name box); null: the grip row. */
    var raisedStatus:LinearLayout?=null;set(v){field=v;placeHeader()}
    /** The route's name at the start of the grip row while the sheet is low (the name box
     * shows it when raised). A tap on it raises the sheet, like the grip. */
    val title=android.widget.TextView(context).apply{textSize=16f;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;gravity=Gravity.CENTER_VERTICAL;visibility=View.GONE;setTextColor(NativeUi.ink)}
    /** Tapping the low sheet's name: renames the route. */
    var onRename:(()->Unit)?=null
    private var titleName=""
    /** Sets the low sheet's name, with a pencil to show a tap renames it; blank or the
     * default shows a grey "Untitled route". */
    fun title(name:String){
        val untitled=name.isBlank()||name.trim()=="Untitled route"
        val text=if(untitled)"Untitled route" else name.trim()
        if(titleName!=text){titleName=text
            title.text=android.text.SpannableString("$text  ✎").apply{setSpan(android.text.style.ForegroundColorSpan(NativeUi.muted),text.length,length,0)}}
        title.setTextColor(if(untitled)NativeUi.muted else NativeUi.ink)
        title.setTypeface(null,if(untitled)android.graphics.Typeface.NORMAL else android.graphics.Typeface.BOLD)
        titled=true;placeHeader()
    }
    private var titled=false
    /** Back (top left of the grip row) to the offline page this route was opened over. */
    private val backArrow=NativeUi.backLabel(context,""){val back=onBack;onBack=null;placeBack();back?.invoke()}.apply{visibility=View.GONE;contentDescription="Back to offline maps"}
    private var onBack:(()->Unit)?=null
    /** Shows Back to [again] while this route is up (cleared when the sheet closes). */
    fun backTo(again:()->Unit){onBack=again;placeBack()}
    private fun placeBack(){
        val v=if(onBack!=null)View.VISIBLE else View.GONE
        if(backArrow.visibility!=v){backArrow.visibility=v;placeHeader()}
    }
    /** 0 compact, 1 expanded. */
    private var level=0
    private var startY=0f;private var startLevel=0;private var dragging=false;private var sliding=false
    private val tracker=SheetMotion.Tracker()
    private var visible=false
    var onSnap:(Boolean)->Unit={}
    var onClose:()->Unit={}
    /** Height of the map the sheet covers now, following it while it moves (0 when hidden). */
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
        grip.addView(backArrow,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.START or Gravity.BOTTOM))
        grip.addView(status,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.END or Gravity.BOTTOM).apply{marginEnd=dp(46)})
        // The name leaves room for the status and × at the end.
        status.addOnLayoutChangeListener{_,l,_,r,_,ol,_,orr,_->if(r-l!=orr-ol)placeHeader()}
        panel.addView(ScrollView(context).apply{isFillViewport=true;addView(content)},LinearLayout.LayoutParams(-1,0,1f))
        root.addView(panel,FrameLayout.LayoutParams(-1,dp(COMPACT_DP),Gravity.BOTTOM))
        root.addOnLayoutChangeListener{_,_,_,_,_,_,_,_,_->if(visible&&!dragging&&!sliding)settle(level,false)}
        // A tap on the grip row: compact ⇄ expanded.
        grip.setOnClickListener{settle(1-level)}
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
        // Laid out at the tallest stop while dragged, slid down to where it was.
        val top=stops()[1];height(top);panel.translationY=top-now
    }
    private fun drag(rawY:Float){
        if(!dragging)return
        tracker.add(rawY)
        val top=stops()[1]
        panel.translationY=(top-(stops()[startLevel]+startY-rawY)).coerceIn(0f,top.toFloat());cover()
    }
    /** [moved]: a drag from the sheet body (always a drag, never a tap). */
    private fun finish(rawY:Float,cancel:Boolean,moved:Boolean){
        if(!dragging)return
        dragging=false;tracker.add(rawY)
        val dy=startY-rawY
        if(cancel){settle(level);return}
        // A tap on the grip (no movement) works as a click.
        if(!moved&&abs(dy)<dp(4)){val rename=onRename;if(downOnTitle&&rename!=null)rename() else grip.performClick();return}
        val i=SheetMotion.release(stops(),shown(),tracker.speed(),dy,startLevel,NativeUi.dp(context,1).toFloat(),true)
        if(i<0)onClose() else settle(i)
    }
    /** The grip takes every touch (to drag); a tap on the low name, pencil included, renames. */
    private var downOnTitle=false
    private fun onTitle(x:Float,y:Float):Boolean{
        if(title.visibility!=View.VISIBLE||onRename==null||y<title.top)return false
        val end=title.left+title.paddingLeft+title.layout.let{l->if(l==null||l.lineCount==0)title.width.toFloat() else l.getLineWidth(0)}+dp(12)
        return x>=title.left-dp(8)&&x<=end
    }
    /** Height the compact stop must show below the grip (stats and tools), when known. */
    var compactContent:()->Int={0}
    /** Heights shown at the compact and expanded stops. */
    private fun stops():IntArray{val h=(root.height-root.paddingTop-root.paddingBottom).takeIf{it>0}?:context.resources.displayMetrics.heightPixels
        // At least the stats and tools as laid out (larger phone fonts), at most half the screen.
        val compact=min(max(dp(COMPACT_DP),dp(GRIP_DP)+compactContent()),(h*.5).toInt())
        return intArrayOf(compact,min(h-dp(80),max(compact+dp(80),(h*.64).toInt())))}
    fun expanded()=level==1
    /** Applies the current stop again (map size and cover). */
    fun refresh()=settle(level,false)
    /** Back: a raised bar comes down a stop first (as the track bar). */
    fun lower():Boolean{if(!visible||level<1)return false;settle(0);return true}
    fun show(value:Boolean){
        if(visible==value)return
        visible=value
        if(value){
            // Slides up from below the screen to compact.
            panel.animate().cancel();level=0
            val st=stops();height(st[0]);panel.translationY=st[0].toFloat();panel.visibility=View.VISIBLE
            onSnap(false);placeHeader();settle(0)
        }else{
            onBack=null;placeBack()
            onInset(0);sliding=true
            SheetMotion.slide(panel,laidOut().toFloat(),SheetMotion.CLOSE_MS,{cover()}){sliding=false;if(!visible){panel.visibility=View.GONE;onCover(0)}}
        }
    }
    fun settle(next:Int,animate:Boolean=true){
        level=next.coerceIn(0,1)
        if(!visible)return
        val st=stops();val target=st[level].toFloat();val from=shown()
        if(map.layoutParams.height!=-1)map.layoutParams=map.layoutParams.apply{height=-1}
        onInset(target.toInt())
        grip.contentDescription="Resize route panel · ${if(level==1)"expanded" else "compact"}"
        placeHeader()
        fun go(translation:Float,end:()->Unit={}){
            if(!animate){panel.animate().cancel();sliding=false;panel.translationY=translation;cover();end();return}
            sliding=true;SheetMotion.slide(panel,translation,update={cover()}){sliding=false;end()}
        }
        if(level==1){
            // Up to expanded: laid out tall at once (the chart shows), slid up from where it was.
            height(st[1]);onSnap(true);panel.translationY=st[1]-from;go(0f)
        }else if(laidOut()>st[0]&&from>st[0]+1){
            // Down from expanded: slid down while still tall, then laid out compact.
            go(laidOut()-target){if(!dragging&&level<1){height(st[0]);panel.translationY=0f;onSnap(false);cover()}}
        }else{
            // Compact: laid out compact, slid into place.
            height(st[0]);onSnap(false);panel.translationY=st[0]-from;go(0f)
        }
    }
    /** Low (compact): name at the start, status small before the ×. Raised: the
     * status beside the name box (the name box has the name). */
    private fun placeHeader(){
        val low=titled&&level<1
        val v=if(low)View.VISIBLE else View.GONE;if(title.visibility!=v)title.visibility=v
        val home:ViewGroup=if(low||raisedStatus==null)grip else raisedStatus!!
        if(status.parent!==home){
            (status.parent as? ViewGroup)?.removeView(status)
            if(home===grip)grip.addView(status,FrameLayout.LayoutParams(-2,dp(ROW_DP),Gravity.END or Gravity.BOTTOM).apply{marginEnd=dp(46)})
            else home.addView(status,LinearLayout.LayoutParams(-2,-1).apply{marginStart=dp(6);marginEnd=dp(10)})
        }
        val tp=title.layoutParams as FrameLayout.LayoutParams
        val start=if(backArrow.visibility==View.VISIBLE)dp(44) else dp(16)
        if(tp.marginStart!=start){tp.marginStart=start;title.layoutParams=tp}
        val room=dp(46)+(if(status.parent===grip&&status.visibility==View.VISIBLE)status.width+dp(8) else 0)
        if(tp.marginEnd!=room){tp.marginEnd=room;title.layoutParams=tp}
        title.contentDescription="$titleName. Rename route"
    }
    companion object{
        /** Compact stop: grip, stats and tools, a little tighter (was 136 dp). */
        const val COMPACT_DP=124
        /** Top of the sheet that drags it: grip, route name and stats. */
        const val DRAG_ZONE_DP=122
        /** Grip row: the handle above a [ROW_DP] row of name, status and ×. */
        const val GRIP_DP=36
        const val ROW_DP=28
    }
}
