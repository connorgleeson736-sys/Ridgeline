package nz.ridgeline.nativeapp

import kotlin.math.roundToInt

import android.app.Activity
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.widget.*

/** Capacitor Layers/Advanced structure, backed by native settings and services. */
internal class LayersUi(private val activity:Activity,private val root:FrameLayout,private val terrain:TerrainView,private val loader:TileLoader,private val offline:OfflineUi,private val newRoute:()->Unit){
    private val settings get()=loader.mapSettings
    private var overlay:View?=null;private var advanced=false
    private fun dp(v:Int)=NativeUi.dp(activity,v)
    private var dismissedAt=0L
    fun dismiss():Boolean{val view=overlay?:return false;root.removeView(view);overlay=null;dismissedAt=android.os.SystemClock.uptimeMillis();return true}
    /** Toggles. A tap outside closes the panel and still reaches what was tapped;
     * when that was the Layers button itself, it must not reopen the panel. */
    fun show(){if(overlay!=null){dismiss();return};if(android.os.SystemClock.uptimeMillis()-dismissedAt<400)return;render()}
    private val bounds=android.graphics.Rect()
    /** Called by the activity for every touch-down, before normal dispatch: a
     * touch outside the panel closes it and still reaches what was touched
     * (Capacitor's layers panel has no modal cover). */
    fun touchDown(x:Float,y:Float){
        val panel=(overlay as? FrameLayout)?.getChildAt(0)?:return
        if(!panel.getGlobalVisibleRect(bounds)||!bounds.contains(x.toInt(),y.toInt()))dismiss()
    }
    private fun render(){
        dismiss();val cover=FrameLayout(activity)
        val panel=NativeUi.column(activity).apply{setPadding(dp(16),dp(8),dp(16),dp(12));background=NativeUi.background(activity,NativeUi.paper,12,true);elevation=dp(10).toFloat();isClickable=true}
        val heading=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL}
        heading.addView(NativeUi.text(activity,"Map layers",16f).apply{setTypeface(null,android.graphics.Typeface.BOLD)},LinearLayout.LayoutParams(0,-2,1f))
        heading.addView(closeButton{dismiss()}.apply{contentDescription="Close layers"},LinearLayout.LayoutParams(dp(44),dp(44)));panel.addView(heading)
        val tabs=LinearLayout(activity)
        for((label,flag)in listOf("Layers" to false,"Advanced" to true))tabs.addView(TextView(activity).apply{
            text=label;textSize=14f;gravity=Gravity.CENTER;isClickable=true;isFocusable=true;isSelected=advanced==flag
            setTextColor(if(advanced==flag)NativeUi.onInk else NativeUi.ink)
            background=if(advanced==flag)android.graphics.drawable.GradientDrawable().apply{setColor(NativeUi.ink);val r=dp(8).toFloat();cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)}else NativeUi.pressable(activity,null)
            setOnClickListener{if(advanced!=flag){advanced=flag;render()}}
        },LinearLayout.LayoutParams(0,dp(36),1f))
        panel.addView(tabs);panel.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(-1,dp(1)))
        // As tall as its content, scrolling only when that is taller than the screen allows.
        val most=activity.resources.displayMetrics.heightPixels-dp(52+16+80)
        val content=NativeUi.column(activity);panel.addView(object:ScrollView(activity){override fun onMeasure(w:Int,h:Int){super.onMeasure(w,MeasureSpec.makeMeasureSpec(most,MeasureSpec.AT_MOST))}}.apply{addView(content)},LinearLayout.LayoutParams(-1,-2))
        if(advanced)advanced(content)else basic(content)
        cover.addView(panel,FrameLayout.LayoutParams(minOf(dp(296),activity.resources.displayMetrics.widthPixels-dp(82)),-2,Gravity.TOP or Gravity.END).apply{topMargin=dp(52);bottomMargin=dp(16);marginEnd=dp(10)})
        // The holder does not intercept touches; only the panel is clickable.
        // Above any bottom bar (they are raised 12 dp): the layers open in front of them.
        cover.elevation=dp(30).toFloat()
        root.addView(cover,FrameLayout.LayoutParams(-1,-1));overlay=cover
    }
    private fun closeButton(action:()->Unit)=TextView(activity).apply{text="✕";textSize=18f;gravity=Gravity.CENTER;setTextColor(NativeUi.ink);background=NativeUi.pressable(activity,null);isClickable=true;setOnClickListener{action()}}
    private fun legend(parent:LinearLayout,label:String){
        val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;setPadding(0,dp(14),0,dp(6))}
        row.addView(NativeUi.text(activity,label,14f).apply{setTypeface(null,android.graphics.Typeface.BOLD)})
        row.addView(View(activity).apply{setBackgroundColor(NativeUi.line)},LinearLayout.LayoutParams(0,dp(1),1f).apply{marginStart=dp(8)})
        parent.addView(row)
    }
    private fun note(parent:LinearLayout,text:String){parent.addView(NativeUi.text(activity,text,12.5f).apply{setTextColor(NativeUi.muted);setPadding(0,dp(4),0,dp(4))})}
    /** Capacitor ".setting" row: label on the left, checkbox on the right. */
    private fun check(parent:LinearLayout,label:String,value:Boolean,key:android.graphics.drawable.Drawable?=null,change:(Boolean)->Unit){
        val box=CheckBox(activity).apply{isChecked=value;buttonTintList=android.content.res.ColorStateList.valueOf(NativeUi.ink);contentDescription=label;setOnCheckedChangeListener{_,checked->change(checked)}}
        val row=LinearLayout(activity).apply{gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(42);isClickable=true;background=NativeUi.pressable(activity,null);setOnClickListener{box.toggle()}}
        if(key!=null)row.addView(ImageView(activity).apply{setImageDrawable(key)},LinearLayout.LayoutParams(dp(22),dp(14)).apply{marginEnd=dp(6)})
        row.addView(NativeUi.text(activity,label,14f),LinearLayout.LayoutParams(0,-2,1f));row.addView(box)
        parent.addView(row)
    }
    /** Where NZ Topo changes from the 1:250,000 map (Topo250) to the detailed
     * 1:50,000 one (Topo50): a map zoom, in half steps; applied on release. */
    private fun topoSwitch(parent:LinearLayout,state:MapSettings.State){
        val density=activity.resources.displayMetrics.density.toDouble()
        val auto=TopoLayers.defaultSwitch(density)
        fun shown(v:Float,isAuto:Boolean)=String.format(java.util.Locale.ROOT,"%.1f",v)+if(isAuto)" (LINZ)" else ""
        val current=if(state.topoSwitch.isFinite())state.topoSwitch else auto
        val row=LinearLayout(activity).apply{setPadding(0,dp(12),0,0)}
        val value=NativeUi.text(activity,shown(current,!state.topoSwitch.isFinite()),14f)
        row.addView(NativeUi.text(activity,"Topo50 from zoom",14f),LinearLayout.LayoutParams(0,-2,1f));row.addView(value);parent.addView(row)
        val steps=((TopoLayers.MAX_SWITCH-TopoLayers.MIN_SWITCH)*2).toInt()
        fun at(p:Int)=TopoLayers.MIN_SWITCH+p/2f
        parent.addView(SeekBar(activity).apply{max=steps;progress=((current.coerceIn(TopoLayers.MIN_SWITCH,TopoLayers.MAX_SWITCH)-TopoLayers.MIN_SWITCH)*2).roundToInt();contentDescription="Zoom where Topo50 replaces Topo250"
            progressTintList=android.content.res.ColorStateList.valueOf(NativeUi.ink);thumbTintList=progressTintList
            setOnSeekBarChangeListener(object:SeekBar.OnSeekBarChangeListener{
                override fun onProgressChanged(bar:SeekBar?,v:Int,user:Boolean){if(user)value.text=shown(at(v),false)}
                override fun onStartTrackingTouch(bar:SeekBar?){}
                // Applied on release: each change redraws NZ Topo from the other map.
                override fun onStopTrackingTouch(bar:SeekBar?){val v=at(bar?.progress?:return);settings.change{it.copy(topoSwitch=v)};render()}
            })},LinearLayout.LayoutParams(-1,dp(40)))
        val note=NativeUi.text(activity,String.format(java.util.Locale.ROOT,"Lower shows the detailed 1:50,000 map further out; higher keeps the 1:250,000 overview longer. The map is at zoom %.1f.",terrain.cameraPose.zoom),13f).apply{setTextColor(NativeUi.muted)}
        parent.addView(note)
        if(state.topoSwitch.isFinite())parent.addView(NativeUi.text(activity,"Reset to LINZ's",14f).apply{
            paintFlags=paintFlags or android.graphics.Paint.UNDERLINE_TEXT_FLAG;setTextColor(if(NativeUi.dark)Color.rgb(126,196,146)else Color.rgb(58,110,76));minHeight=dp(40);gravity=Gravity.CENTER_VERTICAL;isClickable=true
            setOnClickListener{settings.change{it.copy(topoSwitch=Float.NaN)};render()}})
    }
    private fun slider(parent:LinearLayout,label:String,max:Int,value:Int,format:(Int)->String={it.toString()},change:(Int)->Unit){
        val row=LinearLayout(activity).apply{setPadding(0,dp(10),0,0)};val shown=NativeUi.text(activity,format(value),14f)
        row.addView(NativeUi.text(activity,label,14f),LinearLayout.LayoutParams(0,-2,1f));row.addView(shown);parent.addView(row)
        parent.addView(SeekBar(activity).apply{this.max=max;progress=value;contentDescription=label
            progressTintList=android.content.res.ColorStateList.valueOf(NativeUi.ink);thumbTintList=progressTintList
            setOnSeekBarChangeListener(object:SeekBar.OnSeekBarChangeListener{override fun onProgressChanged(bar:SeekBar?,v:Int,user:Boolean){shown.text=format(v);if(user)change(v)};override fun onStartTrackingTouch(bar:SeekBar?){};override fun onStopTrackingTouch(bar:SeekBar?){} })},LinearLayout.LayoutParams(-1,dp(40)))
    }
    private fun swatch(topo:Boolean):android.graphics.drawable.Drawable=if(!topo)android.graphics.drawable.GradientDrawable(android.graphics.drawable.GradientDrawable.Orientation.TL_BR,intArrayOf(Color.rgb(122,134,96),Color.rgb(83,104,74),Color.rgb(35,61,52))).apply{cornerRadius=dp(4).toFloat()}
        else object:android.graphics.drawable.Drawable(){
            private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
            override fun draw(canvas:android.graphics.Canvas){val b=bounds;paint.style=android.graphics.Paint.Style.FILL;paint.color=Color.rgb(236,234,214);canvas.drawRoundRect(android.graphics.RectF(b),dp(4).toFloat(),dp(4).toFloat(),paint)
                paint.style=android.graphics.Paint.Style.STROKE;paint.strokeWidth=dp(1).toFloat();paint.color=Color.rgb(196,190,160)
                for(i in 1..5){val w=b.width()*.13f*i;val h=b.height()*.13f*i;canvas.drawOval(b.exactCenterX()-w,b.exactCenterY()-h*.6f,b.exactCenterX()+w,b.exactCenterY()+h*.6f,paint)}}
            override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
            @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
        }
    private fun basic(parent:LinearLayout){
        val state=settings.state
        val bases=LinearLayout(activity).apply{setPadding(0,dp(12),0,0)}
        for((label,mode)in listOf("LINZ aerial" to MapSettings.Base.LINZ,"Satellite" to MapSettings.Base.SATELLITE,"NZ Topo · 2D" to MapSettings.Base.TOPO)){
            val selected=state.base==mode
            val card=NativeUi.column(activity).apply{
                setPadding(dp(6),dp(6),dp(6),dp(6));isClickable=true;isSelected=selected;contentDescription=label
                background=NativeUi.pressable(activity,android.graphics.drawable.GradientDrawable().apply{setColor(NativeUi.surface);cornerRadius=dp(8).toFloat();setStroke(dp(if(selected)2 else 1),if(selected)NativeUi.ink else NativeUi.line)})
                addView(View(activity).apply{background=swatch(mode==MapSettings.Base.TOPO)},LinearLayout.LayoutParams(-1,dp(32)))
                addView(NativeUi.text(activity,label,13f).apply{setSingleLine();ellipsize=android.text.TextUtils.TruncateAt.END;setPadding(0,dp(6),0,0)})
                setOnClickListener{settings.change{it.copy(base=mode)};render()}
            }
            bases.addView(card,LinearLayout.LayoutParams(0,-2,1f).apply{if(mode!=MapSettings.Base.TOPO)marginEnd=dp(6)})
        }
        parent.addView(bases)
        // The map and its overlays only; detail, relief and the Topo50 zoom are under Advanced.
        legend(parent,"Overlays")
        check(parent,"Roads & road names",state.roads){v->settings.change{it.copy(roads=v)}}
        check(parent,"Place, peak & water names",state.names){v->settings.change{it.copy(names=v,peaks=v)}}
        check(parent,"Mapped walking tracks",state.tracks,trackKey()){v->settings.change{it.copy(tracks=v)}}
        check(parent,"Huts & bivouacs",state.huts,hutKey()){v->settings.change{it.copy(huts=v)}}
        check(parent,"Contour lines & heights",state.contours){v->settings.change{it.copy(contours=v)}}
        check(parent,"Hunting permit areas",state.hunting,huntingKey()){v->settings.change{it.copy(hunting=v)}}
        check(parent,"Te Araroa",state.teAraroa,teAraroaKey()){v->settings.change{it.copy(teAraroa=v)}}
        check(parent,"My waypoints",state.waypoints,waypointKey()){v->settings.change{it.copy(waypoints=v)}}
        legend(parent,"Snow & avalanche")
        check(parent,"Slope angle (avalanche terrain)",state.slope,slopeSwatch()){v->settings.change{it.copy(slope=v)}}
        check(parent,"Avalanche advisory (today's danger)",state.avalanche,avalancheSwatch()){v->settings.change{it.copy(avalanche=v)}}
        note(parent,"Slopes of 30–45° are where most avalanches start. The advisory is the NZ Avalanche Advisory's (avalanche.net.nz), in season. Neither replaces training and your own judgement.")
    }
    /** A key strip of colours (slope bands, danger ratings). */
    private fun stripes(colours:IntArray)=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        override fun draw(canvas:android.graphics.Canvas){val b=bounds;val h=dp(10).toFloat();val top=b.exactCenterY()-h/2;val w=b.width().toFloat()/colours.size
            for((i,c) in colours.withIndex()){paint.color=c;canvas.drawRect(b.left+i*w,top,b.left+(i+1)*w,top+h,paint)}}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    private fun slopeSwatch()=stripes(SLOPE_COLOURS)
    private fun avalancheSwatch()=stripes(Avalanche.COLOURS.copyOfRange(1,6))
    /** A small orange teardrop, as the waypoint pins. */
    private fun waypointKey()=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        override fun draw(canvas:android.graphics.Canvas){val r=dp(5).toFloat();val cx=bounds.left+r+dp(2);val cy=bounds.exactCenterY()-r*.4f
            paint.color=Waypoint.COLOURS[4]
            canvas.drawPath(android.graphics.Path().apply{moveTo(cx,cy+r*2.1f);lineTo(cx-r*.7f,cy+r*.6f);lineTo(cx+r*.7f,cy+r*.6f);close()},paint);canvas.drawCircle(cx,cy,r,paint)
            paint.color=android.graphics.Color.WHITE;canvas.drawCircle(cx,cy,r*.4f,paint)}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    /** The slope bands, on the map above the scale bar while slope shading is on. */
    private var slopeKeyView:View?=null
    fun slopeKey(on:Boolean){
        slopeKeyView?.let{root.removeView(it)};slopeKeyView=null
        if(!on)return
        val key=LinearLayout(activity).apply{
            gravity=Gravity.CENTER_VERTICAL;setPadding(dp(8),dp(4),dp(8),dp(4));background=NativeUi.background(activity,NativeUi.glass,12)
            contentDescription="Slope angle: yellow 27 to 29 degrees, through orange and red, to purple and blue 46 degrees and steeper"
            for((i,label) in listOf("27°","30°","32°","35°","46°","51°").withIndex()){
                addView(View(activity).apply{setBackgroundColor(SLOPE_COLOURS[i])},LinearLayout.LayoutParams(dp(9),dp(9)).apply{if(i>0)marginStart=dp(5)})
                addView(NativeUi.text(activity,label,10.5f),LinearLayout.LayoutParams(-2,-2).apply{marginStart=dp(2)})
            }
        }
        root.addView(key,minOf(1,root.childCount),FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.START).apply{marginStart=dp(12);bottomMargin=dp(40)})
        slopeKeyView=key
    }
    /** Capacitor legend keys: dashed orange track, ochre hut dot. */
    private fun trackKey()=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{color=Color.rgb(201,122,46);strokeWidth=dp(2).toFloat()}
        override fun draw(canvas:android.graphics.Canvas){val y=bounds.exactCenterY();val w=bounds.width()/5f;canvas.drawLine(bounds.left.toFloat(),y,bounds.left+w*2,y,paint);canvas.drawLine(bounds.left+w*3,y,bounds.left+w*5,y,paint)}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    /** Dashed blaze-orange outline, as drawn on the map. */
    private fun huntingKey()=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{color=MapLayers.HUNTING_LINE;strokeWidth=dp(2).toFloat();style=android.graphics.Paint.Style.STROKE}
        override fun draw(canvas:android.graphics.Canvas){val r=android.graphics.RectF(bounds).apply{inset(dp(2).toFloat(),dp(2).toFloat())};paint.pathEffect=android.graphics.DashPathEffect(floatArrayOf(dp(4).toFloat(),dp(2).toFloat()),0f);canvas.drawRoundRect(r,dp(2).toFloat(),dp(2).toFloat(),paint)}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    /** The trail's red line on its dark edge, as drawn on the map. */
    private fun teAraroaKey()=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply{strokeCap=android.graphics.Paint.Cap.ROUND}
        override fun draw(canvas:android.graphics.Canvas){val y=bounds.exactCenterY();val a=bounds.left+dp(2).toFloat();val b=bounds.right-dp(2).toFloat()
            paint.color=MapLayers.TA_HALO;paint.strokeWidth=dp(4).toFloat();canvas.drawLine(a,y,b,y,paint);paint.color=MapLayers.TA_LINE;paint.strokeWidth=dp(2).toFloat();canvas.drawLine(a,y,b,y,paint)}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    private fun hutKey()=object:android.graphics.drawable.Drawable(){
        private val paint=android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        override fun draw(canvas:android.graphics.Canvas){val r=dp(5).toFloat();val cx=bounds.left+r+dp(1);val cy=bounds.exactCenterY();paint.style=android.graphics.Paint.Style.FILL;paint.color=Color.rgb(196,160,58);canvas.drawCircle(cx,cy,r,paint);paint.style=android.graphics.Paint.Style.STROKE;paint.strokeWidth=dp(1).toFloat();paint.color=Color.rgb(60,60,40);canvas.drawCircle(cx,cy,r,paint)}
        override fun setAlpha(alpha:Int){};override fun setColorFilter(filter:android.graphics.ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=android.graphics.PixelFormat.TRANSLUCENT
    }
    /** Only what is worth changing: everything else keeps its tested default. */
    private companion object{
        /** terrain.wgsl's slope bands: 27–29°, 30–31°, 32–34°, 35–45°, 46–50°, 51°+. */
        val SLOPE_COLOURS=intArrayOf(0xffe8e86a.toInt(),0xfff5c842.toInt(),0xfff39a2b.toInt(),0xffe0412b.toInt(),0xff8e3fa8.toInt(),0xff2d3a8c.toInt())
    }
    /** The stored-detail colours (Little to Detailed), on the map above the scale bar while
     * Show stored map detail is on. */
    private var coverageKeyView:View?=null
    fun coverageKey(on:Boolean){
        coverageKeyView?.let{root.removeView(it)};coverageKeyView=null
        if(!on)return
        val key=LinearLayout(activity).apply{
            gravity=Gravity.CENTER_VERTICAL;setPadding(dp(8),dp(4),dp(8),dp(4));background=NativeUi.background(activity,NativeUi.glass,12)
            contentDescription="Stored map detail: red little, through yellow, to green detailed"
            addView(NativeUi.text(activity,"Little",11f))
            addView(View(activity).apply{background=android.graphics.drawable.GradientDrawable(android.graphics.drawable.GradientDrawable.Orientation.LEFT_RIGHT,(intArrayOf(-1)+(10..17).toList().toIntArray()).map{CacheCoverage.color(it) or (0xff shl 24)}.toIntArray()).apply{cornerRadius=dp(3).toFloat()}},LinearLayout.LayoutParams(dp(96),dp(8)).apply{marginStart=dp(6);marginEnd=dp(6)})
            addView(NativeUi.text(activity,"Detailed",11f))
        }
        // Just above the map (index 1): bars and menus stay in front of it.
        root.addView(key,minOf(1,root.childCount),FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM or Gravity.START).apply{marginStart=dp(12);bottomMargin=dp(40)})
        coverageKeyView=key
    }
    private fun advanced(parent:LinearLayout){
        val state=settings.state;NativeUi.space(parent,6)
        // Theme: automatic follows the phone; the map's sky follows the theme.
        legend(parent,"Theme")
        val display=activity.getSharedPreferences("display",0);val theme=display.getInt("theme",0)
        // Not baseline-aligned: the selected (filled) button's text sits differently and
        // pulled it below the other two.
        parent.addView(LinearLayout(activity).apply{isBaselineAligned=false
            for((i,label)in listOf("Automatic","Light","Dark").withIndex())addView(NativeUi.button(activity,label,i==theme){
                if(display.getInt("theme",0)!=i){display.edit().putInt("theme",i).commit();dismiss();(activity as? MainActivity)?.restartForTheme()?:activity.recreate()}
            }.apply{minimumHeight=0;minHeight=0;maxLines=1;contentDescription="Theme: $label"},LinearLayout.LayoutParams(0,dp(40),1f).apply{if(i>0)marginStart=dp(6)})
        })
        legend(parent,"Map detail")
        slider(parent,"Imagery detail",DetailPolicy.MAX,loader.imageryDetail,{String.format(java.util.Locale.ROOT,"%.1f×",DetailPolicy.multiplier(it))}){loader.detail(false,it)}
        slider(parent,"Terrain detail",DetailPolicy.MAX,loader.terrainDetail,{String.format(java.util.Locale.ROOT,"%.1f×",DetailPolicy.multiplier(it))}){loader.detail(true,it)}
        slider(parent,"Terrain relief",10,((state.relief-1)*10).toInt(),{String.format(java.util.Locale.ROOT,"%.1f×",1+it/10f)}){v->settings.change{it.copy(relief=1+v/10f)}}
        topoSwitch(parent,state)
        NativeUi.divider(parent)
        check(parent,"Imagery source borders",state.borders){v->settings.change{it.copy(borders=v)}}
        check(parent,"Show stored map detail",loader.cacheCoverage){loader.cacheCoverage(it);coverageKey(it)}
        check(parent,"Downloaded maps only",loader.offlineOnly){loader.offlineOnly(it)}
        check(parent,"Power saving",terrain.powerSaving){terrain.powerSaving=it;loader.powerSaving=it}
        slider(parent,"Automatic disk cache",1000,loader.automaticCacheMiB,{"$it MiB"}){loader.automaticCacheMiB(it)}
        NativeUi.divider(parent)
        parent.addView(NativeUi.button(activity,"About & licences"){
            val text=NativeUi.text(activity,"Razorback Maps\n3D topo maps and route planner for New Zealand · razorbackmaps.co.nz\n\nLINZ imagery, elevation and topographic data · CC BY 4.0. Esri World Imagery and contributors. Hunting permit areas, track summaries and huts: Department of Conservation · CC BY 4.0, shown live from DOC; a guide only.\n\nMapLibre adaptation notice:\n"+activity.assets.open("licenses/maplibre-gl-js.txt").bufferedReader().use{it.readText()},12f).apply{setPadding(dp(16),dp(12),dp(16),dp(12));setTextIsSelectable(true)}
            Popups.dialog(activity,"About Razorback Maps",view=text,scroll=true)
        })
        parent.addView(NativeUi.text(activity,"LINZ topographic data · CC BY 4.0. Mapped tracks and huts are not a condition or availability report.",11f))
    }
}
