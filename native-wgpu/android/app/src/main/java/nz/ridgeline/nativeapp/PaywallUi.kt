package nz.ridgeline.nativeapp

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView

/** The paywall (the whole app is a subscription): a 3D map at the top, what the app does,
 * the plans with Google Play's prices (yearly first, with its free trial), the button, and
 * the terms Google Play requires beside it. No close: back leaves the app. */
internal class PaywallUi(private val activity:Activity,private val root:FrameLayout){
    var onBuy:(SubscriptionPlans.Plan)->Unit={}
    var onRestore:()->Unit={}
    var onRetry:()->Unit={}
    /** On screen and not fading out. */
    val showing get()=view.parent!=null&&!hiding
    private var hiding=false

    private fun dp(v:Int)=NativeUi.dp(activity,v)
    private fun dpf(v:Float)=v*activity.resources.displayMetrics.density
    private var plans:List<SubscriptionPlans.Plan>?=null
    private var selected=0
    private var failed=false

    private val hero=FrameLayout(activity)
    private val planBox=NativeUi.column(activity).apply{clipChildren=false;clipToPadding=false}
    private val note=TextView(activity).apply{textSize=13f;setTextColor(NativeUi.link);gravity=Gravity.CENTER;visibility=View.GONE;setPadding(0,dp(6),0,0)}
    private val button=TextView(activity).apply{
        textSize=17f;setTypeface(null,Typeface.BOLD);setTextColor(Color.WHITE);gravity=Gravity.CENTER
        background=NativeUi.pressable(activity,GradientDrawable().apply{setColor(NativeUi.orange);cornerRadius=dpf(14f)})
        isClickable=true;isFocusable=true;setOnClickListener{press()}}
    // Every plan's terms are laid out on top of each other, only the selected one visible:
    // the box is as tall as the longest, so picking another plan doesn't move the page.
    private val terms=FrameLayout(activity).apply{setPadding(0,dp(10),0,0)}
    private fun termsText(words:String,shown:Boolean)=TextView(activity).apply{text=words;textSize=12f;setTextColor(NativeUi.muted);gravity=Gravity.CENTER;setLineSpacing(0f,1.2f)
        visibility=if(shown)View.VISIBLE else View.INVISIBLE;importantForAccessibility=if(shown)View.IMPORTANT_FOR_ACCESSIBILITY_AUTO else View.IMPORTANT_FOR_ACCESSIBILITY_NO}
    private val content=NativeUi.column(activity).apply{clipChildren=false;clipToPadding=false;setPadding(dp(24),0,dp(24),dp(22))}
    private val view:FrameLayout

    init{
        hero.addView(ImageView(activity).apply{setImageResource(R.drawable.paywall_hero);scaleType=ImageView.ScaleType.CENTER_CROP;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO},
            // Ends just above the fade's own end: on some screen sizes the photo's last row showed as a dark line.
            FrameLayout.LayoutParams(-1,-1).apply{bottomMargin=dp(1)})
        val paper=NativeUi.paper
        hero.addView(View(activity).apply{background=GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,intArrayOf(Color.argb(50,0,0,0),Color.TRANSPARENT,Color.TRANSPARENT,
            Color.argb(150,Color.red(paper),Color.green(paper),Color.blue(paper)),paper))},FrameLayout.LayoutParams(-1,-1))
        // The logo and name.
        content.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL
            addView(ImageView(activity).apply{setImageResource(R.drawable.paywall_logo);scaleType=ImageView.ScaleType.FIT_CENTER;elevation=dpf(4f)
                outlineProvider=object:android.view.ViewOutlineProvider(){override fun getOutline(v:View,o:android.graphics.Outline){o.setRoundRect(0,0,v.width,v.height,dpf(16f))}};clipToOutline=true
                contentDescription=null;importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO},LinearLayout.LayoutParams(dp(64),dp(64)))
            addView(TextView(activity).apply{text="Razorback Maps";textSize=26f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.ink);maxLines=1;ellipsize=TextUtils.TruncateAt.END},
                LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(14)})})
        val features=NativeUi.column(activity).apply{setPadding(0,dp(20),0,dp(10))}
        for((kind,words) in listOf(Feature.MOUNTAIN to "3D topo maps of all of Aotearoa New Zealand",Feature.DOWNLOAD to "Offline maps for when there's no signal",
            Feature.HUT to "Every DOC track, hut and route, with elevation",Feature.CLOUD to "Mountain weather, avalanche danger and Te Araroa"))
            features.addView(LinearLayout(activity).apply{gravity=Gravity.TOP
                addView(View(activity).apply{background=Feature(kind,activity)},LinearLayout.LayoutParams(dp(22),dp(22)).apply{marginEnd=dp(12)})
                addView(TextView(activity).apply{text=words;textSize=15f;setTextColor(NativeUi.ink);setLineSpacing(0f,1.1f)},LinearLayout.LayoutParams(0,-2,1f))
            },LinearLayout.LayoutParams(-1,-2).apply{bottomMargin=dp(11)})
        content.addView(features)
        content.addView(planBox,LinearLayout.LayoutParams(-1,-2))
        content.addView(note,LinearLayout.LayoutParams(-1,-2))
        content.addView(button,LinearLayout.LayoutParams(-1,dp(54)).apply{topMargin=dp(8)})
        content.addView(terms,LinearLayout.LayoutParams(-1,-2))
        content.addView(LinearLayout(activity).apply{gravity=Gravity.CENTER
            fun link(words:String,action:()->Unit)=addView(TextView(activity).apply{text=words;textSize=13f;setTextColor(NativeUi.ink);setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL))
                setPadding(dp(9),dp(10),dp(9),dp(10));background=NativeUi.pressable(activity,null);isClickable=true;setOnClickListener{action()}})
            link("Restore purchase"){note(null);onRestore()}
            link("Privacy"){runCatching{activity.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse(PRIVACY)))}}
        },LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(2)})

        val column=NativeUi.column(activity).apply{clipChildren=false}
        column.addView(hero,LinearLayout.LayoutParams(-1,dp(300)))
        // The content overlaps the map's faded foot.
        column.addView(content,LinearLayout.LayoutParams(-1,-2).apply{topMargin=-dp(OVERLAP)})
        val scroll=ScrollView(activity).apply{isFillViewport=true;isVerticalScrollBarEnabled=false;overScrollMode=View.OVER_SCROLL_NEVER;addView(column,FrameLayout.LayoutParams(-1,-2))}
        view=FrameLayout(activity).apply{setBackgroundColor(paper);isClickable=true;isFocusable=true;addView(scroll,FrameLayout.LayoutParams(-1,-1))
            // The picture runs up behind the status bar, as the map does.
            if(android.os.Build.VERSION.SDK_INT>=30)setOnApplyWindowInsetsListener{v,insets->val top=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout()).top
                (v.layoutParams as? FrameLayout.LayoutParams)?.let{if(it.topMargin!=-top){it.topMargin=-top;v.layoutParams=it}};insets}}
        // The map fills what the content leaves (at least a third of the screen): the content sits at the foot.
        val fit=View.OnLayoutChangeListener{_,_,_,_,_,_,_,_,_->scroll.post{
            val want=maxOf(dp(220),scroll.height-content.height+dp(OVERLAP))
            val lp=hero.layoutParams;if(scroll.height>0&&content.height>0&&lp.height!=want){lp.height=want;hero.layoutParams=lp}}}
        scroll.addOnLayoutChangeListener(fit);content.addOnLayoutChangeListener(fit)
        render()
    }

    // In front of every bar and panel (they are raised up to 30 dp).
    // A show during the hide's fade cancels it (its end action, which removes the view, then never runs).
    fun show(){view.animate().cancel();hiding=false;if(view.parent==null){view.elevation=dpf(60f);root.addView(view,FrameLayout.LayoutParams(-1,-1))};view.alpha=1f}
    fun hide(){if(showing){hiding=true;view.animate().alpha(0f).setDuration(200).withEndAction{hiding=false;(view.parent as? FrameLayout)?.removeView(view);view.alpha=1f}.start()}}

    /** Google Play's plans (null: they couldn't be loaded). */
    fun plans(list:List<SubscriptionPlans.Plan>?){
        failed=list==null;plans=list
        if(list!=null)selected=list.indexOfFirst{it.basePlan==SubscriptionPlans.YEARLY}.coerceAtLeast(0)
        render()
    }
    fun note(text:String?){note.text=text.orEmpty();note.visibility=if(text.isNullOrEmpty())View.GONE else View.VISIBLE}

    private fun press(){
        val list=plans
        when{list!=null->list.getOrNull(selected)?.let(onBuy);failed->{failed=false;note(null);render();onRetry()}}
    }

    private fun render(){
        planBox.removeAllViews();terms.removeAllViews()
        val list=plans
        when{
            list!=null->{
                val save=SubscriptionPlans.saving(list)
                list.forEachIndexed{i,p->planBox.addView(row(p,i==selected,if(p.basePlan==SubscriptionPlans.YEARLY&&save!=null)"SAVE $save%" else null){selected=i;render()},
                    LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(10)})}
                val plan=list.getOrNull(selected)
                button.text=plan?.button?:"Subscribe";button.alpha=1f
                list.forEachIndexed{i,p->terms.addView(termsText(p.terms,i==selected),FrameLayout.LayoutParams(-1,-2))}
            }
            failed->{
                planBox.addView(TextView(activity).apply{text="Prices couldn't load. Check your connection and try again.";textSize=14f;setTextColor(NativeUi.muted);gravity=Gravity.CENTER;setPadding(0,dp(18),0,dp(18))})
                button.text="Try again";button.alpha=1f
            }
            else->{
                planBox.addView(ProgressBar(activity).apply{isIndeterminate=true},LinearLayout.LayoutParams(dp(28),dp(28)).apply{gravity=Gravity.CENTER_HORIZONTAL;topMargin=dp(24);bottomMargin=dp(24)})
                button.text="Loading prices…";button.alpha=.6f
            }
        }
    }

    private fun row(p:SubscriptionPlans.Plan,on:Boolean,badge:String?,pick:()->Unit):View{
        val frame=FrameLayout(activity).apply{clipChildren=false;clipToPadding=false}
        val box=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(64)
            setPadding(dp(16),dp(12),dp(16),dp(12))
            background=NativeUi.pressable(activity,GradientDrawable().apply{setColor(NativeUi.surface);cornerRadius=dpf(14f)
                setStroke(if(on)dp(2) else dpf(1.5f).toInt(),if(on)NativeUi.orange else NativeUi.line)})
            isClickable=true;setOnClickListener{pick()}
            contentDescription="${p.name}, ${p.price}, ${p.detail}"+if(on)", selected" else ""
            addView(View(activity).apply{background=GradientDrawable().apply{shape=GradientDrawable.OVAL;setStroke(if(on)dp(6) else dp(2),if(on)NativeUi.orange else NativeUi.line)}},LinearLayout.LayoutParams(dp(20),dp(20)).apply{marginEnd=dp(12)})
            addView(NativeUi.column(activity).apply{
                addView(TextView(activity).apply{text=p.name;textSize=16f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.ink)})
                addView(TextView(activity).apply{text=p.detail;textSize=13f;setTextColor(NativeUi.muted);setPadding(0,dp(2),0,0)})
            },LinearLayout.LayoutParams(0,-2,1f))
            addView(NativeUi.column(activity).apply{gravity=Gravity.END
                addView(TextView(activity).apply{text=p.price;textSize=16f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.ink);gravity=Gravity.END})
                p.perMonth?.let{m->addView(TextView(activity).apply{text=m;textSize=12.5f;setTextColor(NativeUi.muted);gravity=Gravity.END;setPadding(0,dp(2),0,0)})}
            },LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(8)})
        }
        frame.addView(box,FrameLayout.LayoutParams(-1,-2))
        badge?.let{frame.addView(TextView(activity).apply{text=it;textSize=11.5f;setTypeface(null,Typeface.BOLD);setTextColor(Color.WHITE);letterSpacing=.03f
            setPadding(dp(8),dp(3),dp(8),dp(3));background=GradientDrawable().apply{setColor(NativeUi.orange);cornerRadius=dpf(8f)};translationY=-dpf(10f);elevation=dpf(1f)},
            FrameLayout.LayoutParams(-2,-2,Gravity.TOP or Gravity.END).apply{marginEnd=dp(14)})}
        return frame
    }

    /** The feature list's line icons (24-unit box, the accent colour). */
    private class Feature(private val kind:Int,activity:Activity):Drawable(){
        companion object{const val MOUNTAIN=0;const val DOWNLOAD=1;const val HUT=2;const val CLOUD=3}
        private val density=activity.resources.displayMetrics.density
        private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeCap=Paint.Cap.ROUND;strokeJoin=Paint.Join.ROUND;color=NativeUi.orange}
        override fun draw(canvas:Canvas){
            val b=bounds;val u=b.width()/24f;canvas.save();canvas.translate(b.left.toFloat(),b.top.toFloat());canvas.scale(u,u)
            paint.strokeWidth=2f*density/u
            val p=Path()
            when(kind){
                MOUNTAIN->{p.moveTo(2f,20f);p.lineTo(9f,8f);p.lineTo(13f,14f);p.lineTo(16f,10f);p.lineTo(22f,20f);p.close()}
                DOWNLOAD->{p.moveTo(12f,4f);p.lineTo(12f,15f);p.moveTo(7f,10f);p.lineTo(12f,15f);p.lineTo(17f,10f);p.moveTo(5f,20f);p.lineTo(19f,20f)}
                HUT->{p.moveTo(3f,11f);p.lineTo(12f,4f);p.lineTo(21f,11f);p.lineTo(21f,20f);p.lineTo(3f,20f);p.close();p.moveTo(9f,20f);p.lineTo(9f,14f);p.lineTo(15f,14f);p.lineTo(15f,20f)}
                else->{p.moveTo(7f,17f);p.arcTo(3f,9f,11f,17f,90f,180f,false);p.arcTo(6.5f,4f,16.5f,14f,200f,150f,false);p.arcTo(13.5f,10f,20.5f,17f,270f,180f,false);p.close()}
            }
            canvas.drawPath(p,paint);canvas.restore()
        }
        override fun setAlpha(alpha:Int){paint.alpha=alpha}
        override fun setColorFilter(filter:ColorFilter?){paint.colorFilter=filter}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }

    companion object{
        const val OVERLAP=96
        const val PRIVACY="https://razorbackmaps.co.nz/about/#privacy"
    }
}
