package nz.ridgeline.nativeapp

import android.app.Activity
import android.content.Context
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView

/** One-off hints: each is shown once, at the moment it helps, then never again
 * ("Got it", or doing the thing it describes, puts it away for good). */
internal object Tips {
    const val ROUTE="route"
    const val PRESS="press"
    /** Days the app has been opened on, before the press-and-hold tip shows. */
    private const val PRESS_AFTER_DAYS=3
    private fun prefs(c:Context)=c.getSharedPreferences("tips",Context.MODE_PRIVATE)
    private var showing:View?=null
    fun seen(c:Context,key:String)=prefs(c).getBoolean(key,false)
    /** Puts a tip away without showing it (the person already did what it describes). */
    fun done(c:Context,key:String){if(!seen(c,key))prefs(c).edit().putBoolean(key,true).apply();if(showing?.tag==key)hide()}
    /** Counts the days the app is opened on (for the press-and-hold tip). */
    fun opened(c:Context){
        val today=java.text.SimpleDateFormat("yyyy-MM-dd",java.util.Locale.ROOT).format(java.util.Date())
        val p=prefs(c);val days=p.getStringSet("days",emptySet())!!
        if(today !in days&&days.size<PRESS_AFTER_DAYS)p.edit().putStringSet("days",days+today).apply()
    }
    fun pressDue(c:Context)=!seen(c,PRESS)&&(prefs(c).getStringSet("days",emptySet())!!.size>=PRESS_AFTER_DAYS)
    /** Shows tip [key] once in [host]: [top] dp below the top, or centred when null. */
    fun once(a:Activity,host:FrameLayout,key:String,title:String,body:String,top:Int?){
        if(seen(a,key)||showing!=null)return
        prefs(a).edit().putBoolean(key,true).apply()
        fun dp(v:Int)=NativeUi.dp(a,v)
        val view=NativeUi.column(a).apply{
            tag=key;setPadding(dp(14),dp(11),dp(14),dp(9));elevation=dp(12).toFloat();isClickable=true
            background=NativeUi.background(a,NativeUi.ink,12)
            addView(TextView(a).apply{text=title;textSize=13.5f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.onInk)})
            addView(TextView(a).apply{text=body;textSize=13f;setTextColor(NativeUi.onInk);setLineSpacing(0f,1.12f);setPadding(0,dp(2),0,0)})
            addView(TextView(a).apply{text="Got it";textSize=13.5f;setTypeface(null,Typeface.BOLD);setTextColor(android.graphics.Color.rgb(240,160,112));gravity=Gravity.END
                setPadding(dp(12),dp(8),0,dp(2));contentDescription="Got it, hide this tip"},android.widget.LinearLayout.LayoutParams(-1,-2))
            contentDescription="$title. $body";setOnClickListener{hide()}
            alpha=0f;translationY=dp(6).toFloat()
        }
        val params=FrameLayout.LayoutParams(minOf(dp(280),a.resources.displayMetrics.widthPixels-dp(48)),-2,
            if(top==null)Gravity.CENTER else Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply{if(top!=null)topMargin=dp(top)}
        host.addView(view,params);showing=view
        view.animate().alpha(1f).translationY(0f).setDuration(220).start()
    }
    /** Puts away tip [key] (any, when null). */
    fun hide(key:String?=null){
        val v=showing?:return;if(key!=null&&v.tag!=key)return;showing=null
        v.animate().alpha(0f).setDuration(160).withEndAction{(v.parent as? android.view.ViewGroup)?.removeView(v)}.start()
    }
}
