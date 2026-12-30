package nz.ridgeline.nativeapp

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*

/** The app's own menus, dialogs and messages, in its colours and shapes, in place of
 * Android's (PopupMenu, AlertDialog and Toast): a rounded card beside the button for a
 * menu, a rounded card in the middle for a dialog, a small pill for a message; all in the light or dark theme. */
internal object Popups {
    private fun dp(a:Activity,v:Int)=NativeUi.dp(a,v)
    /** One menu choice; [danger] shows it in red below a line (Delete); [icon] before the label;
     * [divider] draws a line above it. */
    class Item(val label:String,val danger:Boolean=false,val note:Boolean=false,val icon:android.graphics.drawable.Drawable?=null,val divider:Boolean=false,val description:String?=null,val action:()->Unit={})

    /** A menu beside [anchor]: a rounded card of choices; a tap outside closes it. */
    /** The menu and the dialog last opened. */
    private var menuOpen=java.lang.ref.WeakReference<PopupWindow>(null);private var dialogOpen=java.lang.ref.WeakReference<Dialog>(null)
    fun closeMenu(){menuOpen.get()?.let{runCatching{it.dismiss()}}}
    fun asking()=dialogOpen.get()?.isShowing==true
    fun menu(anchor:View,items:List<Item>,alignStart:Boolean=false){
        val a=anchor.context as? Activity?:return
        val card=NativeUi.column(a).apply{setPadding(0,dp(a,6),0,dp(a,6));background=NativeUi.background(a,NativeUi.surface,13);elevation=dp(a,12).toFloat()}
        var picked=false
        val popup=PopupWindow(card,ViewGroup.LayoutParams.WRAP_CONTENT,ViewGroup.LayoutParams.WRAP_CONTENT,true).apply{
            isOutsideTouchable=true;elevation=dp(a,12).toFloat();setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            inputMethodMode=PopupWindow.INPUT_METHOD_NOT_NEEDED
            // Focus returning to the window lands on the search field and opens the keyboard: clear it.
            setOnDismissListener{
                if(picked)return@setOnDismissListener
                fun calm(){val f=a.currentFocus as? android.widget.EditText?:return;f.clearFocus()
                    a.getSystemService(android.view.inputmethod.InputMethodManager::class.java)?.hideSoftInputFromWindow(f.windowToken,0)}
                calm();a.window.decorView.post{calm()};a.window.decorView.postDelayed({calm()},150)}}
        menuOpen=java.lang.ref.WeakReference(popup)
        var lined=false
        for(item in items){
            // A note at the top (Download failed at 62%): small, not a choice, a line under it.
            if(item.note){card.addView(TextView(a).apply{text=item.label;textSize=13f;setTextColor(NativeUi.orange);setTypeface(null,Typeface.BOLD);setPadding(dp(a,18),dp(a,8),dp(a,22),dp(a,8))},LinearLayout.LayoutParams(-1,-2))
                card.addView(View(a).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1).apply{bottomMargin=dp(a,4)});continue}
            if(item.danger&&!lined&&card.childCount>0){lined=true;card.addView(View(a).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1).apply{topMargin=dp(a,4);bottomMargin=dp(a,4)})}
            if(item.divider&&card.childCount>0)card.addView(View(a).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1).apply{topMargin=dp(a,4);bottomMargin=dp(a,4)})
            card.addView(TextView(a).apply{text=item.label;textSize=15f;gravity=Gravity.CENTER_VERTICAL;minWidth=dp(a,190)
                item.description?.let{contentDescription=it}
                item.icon?.let{it.setBounds(0,0,dp(a,22),dp(a,22));setCompoundDrawablesRelative(it,null,null,null);compoundDrawablePadding=dp(a,12)}
                setTextColor(if(item.danger)NativeUi.orange else NativeUi.ink);setPadding(dp(a,18),0,dp(a,22),0)
                isClickable=true;background=NativeUi.pressable(a,null);setOnClickListener{picked=true;popup.dismiss();item.action()}},LinearLayout.LayoutParams(-1,dp(a,46)))
        }
        card.measure(View.MeasureSpec.UNSPECIFIED,View.MeasureSpec.UNSPECIFIED)
        // Below the button, or above it when there is no room below; its right edge on the button's.
        val at=IntArray(2);anchor.getLocationInWindow(at)
        val screen=a.window.decorView.height
        val below=at[1]+anchor.height+card.measuredHeight+dp(a,12)<screen
        val x=(if(alignStart)at[0] else at[0]+anchor.width-card.measuredWidth).coerceAtLeast(dp(a,8))
        val y=if(below)at[1]+anchor.height else (at[1]-card.measuredHeight).coerceAtLeast(dp(a,8))
        popup.showAtLocation(anchor,Gravity.TOP or Gravity.START,x,y)
    }

    /** A button at the foot of a dialog. */
    class Button(val label:String,val kind:Kind=Kind.PLAIN,val action:()->Unit={})
    enum class Kind{PLAIN,PRIMARY,DANGER}
    /** An open dialog: [dismiss] closes it; [title] and [message] can change while open. */
    class Handle(val dialog:Dialog,val title:TextView,val message:TextView){fun dismiss()=runCatching{dialog.dismiss()}}

    /** A dialog: a rounded card in the middle with a [title], a [message] and/or a [view],
     * and its [buttons] at the foot (the last one to the right). */
    fun dialog(a:Activity,title:String?,message:String?=null,view:View?=null,buttons:List<Button> = listOf(Button("Close")),cancelable:Boolean=true,scroll:Boolean=false):Handle{
        val dialog=Dialog(a);dialogOpen=java.lang.ref.WeakReference(dialog)
        val card=NativeUi.column(a).apply{setPadding(dp(a,20),dp(a,18),dp(a,20),dp(a,12));background=NativeUi.background(a,NativeUi.paper,18)}
        val heading=TextView(a).apply{textSize=17f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.ink);visibility=if(title.isNullOrEmpty())View.GONE else View.VISIBLE;text=title}
        card.addView(heading,LinearLayout.LayoutParams(-1,-2).apply{bottomMargin=dp(a,8)})
        val words=TextView(a).apply{textSize=14.5f;setTextColor(NativeUi.ink);setLineSpacing(0f,1.15f);visibility=if(message.isNullOrEmpty())View.GONE else View.VISIBLE;text=message}
        card.addView(words,LinearLayout.LayoutParams(-1,-2).apply{bottomMargin=dp(a,6)})
        if(view!=null){
            (view.parent as? ViewGroup)?.removeView(view)
            if(scroll)card.addView(ScrollView(a).apply{addView(view)},LinearLayout.LayoutParams(-1,0,1f))else card.addView(view,LinearLayout.LayoutParams(-1,-2))
        }
        if(buttons.isNotEmpty()){
            val row=LinearLayout(a).apply{gravity=Gravity.END or Gravity.CENTER_VERTICAL;setPadding(0,dp(a,10),0,0)}
            for((i,b) in buttons.withIndex()){
                val filled=b.kind!=Kind.PLAIN
                row.addView(TextView(a).apply{text=b.label;textSize=14.5f;gravity=Gravity.CENTER;setPadding(dp(a,16),0,dp(a,16),0)
                    setTypeface(null,if(filled)Typeface.BOLD else Typeface.NORMAL)
                    setTextColor(if(filled)Color.WHITE else NativeUi.ink)
                    background=NativeUi.pressable(a,if(filled)NativeUi.background(a,if(b.kind==Kind.DANGER)NativeUi.orange else NativeUi.ink,10) else null)
                    if(b.kind==Kind.PRIMARY)setTextColor(NativeUi.onInk)
                    isClickable=true;setOnClickListener{dialog.dismiss();b.action()}},LinearLayout.LayoutParams(-2,dp(a,42)).apply{if(i>0)marginStart=dp(a,8)})
            }
            card.addView(row,LinearLayout.LayoutParams(-1,-2))
        }
        dialog.setContentView(card)
        dialog.setCancelable(cancelable);dialog.setCanceledOnTouchOutside(cancelable)
        dialog.window?.apply{
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            val width=minOf(a.resources.displayMetrics.widthPixels-dp(a,40),dp(a,400))
            setLayout(width,if(scroll)(a.resources.displayMetrics.heightPixels*.7f).toInt() else ViewGroup.LayoutParams.WRAP_CONTENT)
        }
        dialog.show()
        return Handle(dialog,heading,words)
    }
    /** "Delete X?" and the like: Cancel and [action] (red when [danger]). */
    fun confirm(a:Activity,message:String,action:String,danger:Boolean=false,run:()->Unit)=
        dialog(a,null,message,buttons=listOf(Button("Cancel"),Button(action,if(danger)Kind.DANGER else Kind.PRIMARY,run)))
    /** A name to type: [initial] selected, at most [max] characters; [save] with the trimmed text. */
    fun input(a:Activity,title:String,initial:String,max:Int,save:(String)->Unit){
        val field=EditText(a).apply{setSingleLine();setText(initial);textSize=15f;setTextColor(NativeUi.ink);filters=arrayOf(android.text.InputFilter.LengthFilter(max))
            background=NativeUi.background(a,NativeUi.surface,10);setPadding(dp(a,12),dp(a,10),dp(a,12),dp(a,10));selectAll()}
        val h=dialog(a,title,view=field,buttons=listOf(Button("Cancel"),Button("Save",Kind.PRIMARY){val t=field.text.toString().trim();if(t.isNotEmpty())save(t)}))
        keyboard(a,h,field)
    }
    /** A popup's name box focused with its text selected, the keyboard up at once. */
    fun keyboard(a:Activity,h:Handle,field:EditText){
        field.requestFocus();h.dialog.window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        field.postDelayed({field.requestFocus();field.selectAll()
            (a.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).showSoftInput(field,android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)},120)
    }
    /** One of [items] ([selected] marked); a tap chooses it and closes. [notes]: a line under each. */
    fun choose(a:Activity,title:String,items:List<String>,selected:Int=-1,notes:List<String>?=null,chosen:(Int)->Unit){
        val list=NativeUi.column(a);lateinit var h:Handle
        for((i,item) in items.withIndex()){
            val row=LinearLayout(a).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(a,46);isClickable=true;background=NativeUi.pressable(a,null);setOnClickListener{h.dismiss();chosen(i)}}
            val words=NativeUi.column(a)
            words.addView(TextView(a).apply{text=item;textSize=15f;setTextColor(NativeUi.ink);if(i==selected)setTypeface(null,Typeface.BOLD)})
            notes?.getOrNull(i)?.let{n->words.addView(TextView(a).apply{text=n;textSize=12f;setTextColor(NativeUi.detail)})}
            row.addView(words,LinearLayout.LayoutParams(0,-2,1f))
            row.addView(TextView(a).apply{text=if(i==selected)"✓" else "";textSize=16f;setTypeface(null,Typeface.BOLD);setTextColor(NativeUi.orange)},LinearLayout.LayoutParams(dp(a,24),-2))
            list.addView(row);if(i<items.lastIndex)list.addView(View(a).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,1))
        }
        h=dialog(a,title,view=list,buttons=listOf(Button("Cancel")),scroll=items.size>8)
    }
    /** Several of [items], ticked or not; [done] with the ticks when Done is pressed. */
    fun tick(a:Activity,title:String,items:List<String>,notes:List<String>?,ticked:BooleanArray,done:(BooleanArray)->Unit){
        val list=NativeUi.column(a);val on=ticked.copyOf()
        for((i,item) in items.withIndex()){
            val box=TextView(a).apply{textSize=14f;gravity=Gravity.CENTER;setTypeface(null,Typeface.BOLD);setTextColor(Color.WHITE)}
            fun style(){box.text=if(on[i])"✓" else "";box.background=GradientDrawable().apply{cornerRadius=dp(a,6).toFloat();setColor(if(on[i])NativeUi.orange else Color.TRANSPARENT);setStroke(dp(a,2),if(on[i])NativeUi.orange else NativeUi.line)}}
            style()
            val row=LinearLayout(a).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(a,52);isClickable=true;background=NativeUi.pressable(a,null);setOnClickListener{on[i]=!on[i];style()}}
            row.addView(box,LinearLayout.LayoutParams(dp(a,22),dp(a,22)))
            val words=NativeUi.column(a)
            words.addView(TextView(a).apply{text=item;textSize=15f;setTextColor(NativeUi.ink)})
            notes?.getOrNull(i)?.let{n->words.addView(TextView(a).apply{text=n;textSize=12f;setTextColor(NativeUi.detail)})}
            row.addView(words,LinearLayout.LayoutParams(0,-2,1f).apply{marginStart=dp(a,14)})
            list.addView(row)
        }
        dialog(a,title,view=list,buttons=listOf(Button("Cancel"),Button("Done",Kind.PRIMARY){done(on)}))
    }

    /** A short message: a small pill (light or dark theme) at the top of the map, gone after a moment. */
    fun toast(a:Activity,text:CharSequence,long:Boolean=false){
        // In the app's light or dark theme (a light pill by day, a dark one at night).
        val pill=TextView(a).apply{this.text=text;textSize=12.5f;setTextColor(NativeUi.ink);gravity=Gravity.CENTER;maxLines=4
            setPadding(dp(a,13),dp(a,7),dp(a,13),dp(a,7));background=NativeUi.background(a,NativeUi.glass,15);elevation=dp(a,10).toFloat();alpha=0f
            accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE;tag=TOAST}
        val stack=stack(a)?:return
        // At most three messages at once: the oldest goes.
        val shown=(0 until stack.childCount).map{stack.getChildAt(it)}.filter{it.tag==TOAST}
        if(shown.size>=3)stack.removeView(shown.first())
        add(a,pill)
        pill.animate().alpha(1f).setDuration(180).start()
        pill.postDelayed({pill.animate().alpha(0f).setDuration(250).withEndAction{(pill.parent as? ViewGroup)?.removeView(pill)}.start()},if(long)3500L else 2000L)
    }
    private const val TOAST="razorback-toast"
    private const val STACK="razorback-stack"
    /** The column at the top of the map that messages, hints and the download chip share: each
     * new one goes under the last, so several stack instead of covering each other. */
    fun stack(a:Activity):LinearLayout?{
        val host=a.findViewById<FrameLayout>(android.R.id.content)?:return null
        host.findViewWithTag<LinearLayout>(STACK)?.let{host.bringChildToFront(it);return it}
        val column=LinearLayout(a).apply{orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER_HORIZONTAL;tag=STACK;elevation=dp(a,40).toFloat();clipChildren=false;clipToPadding=false}
        host.addView(column,FrameLayout.LayoutParams(-1,-2,Gravity.TOP).apply{topMargin=dp(a,62);leftMargin=dp(a,62);rightMargin=dp(a,52)})
        return column
    }
    /** Adds [view] to the top column; [first]: above what is there (the download chip). */
    fun add(a:Activity,view:View,first:Boolean=false){
        val stack=stack(a)?:return
        (view.parent as? ViewGroup)?.removeView(view)
        stack.addView(view,if(first)0 else -1,LinearLayout.LayoutParams(-2,-2).apply{bottomMargin=dp(a,8)})
    }
}
