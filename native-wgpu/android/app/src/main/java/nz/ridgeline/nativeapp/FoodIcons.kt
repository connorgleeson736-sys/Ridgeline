package nz.ridgeline.nativeapp

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.Drawable
import kotlin.math.min

/** Te Araroa's food stops and shops as round badges with a white symbol, like the waypoints:
 * supermarket (a trolley), store (a bag), café (a cup), a box to send (a parcel). */
internal object FoodIcons{
    fun colour(kind:String)=when(kind){"supermarket"->0xFF22A35A.toInt();"store"->0xFF2B8C7E.toInt();"cafe"->0xFFC4742F.toInt();else->MapLayers.TA_LINE}
    private val bitmaps=HashMap<Pair<String,Int>,Bitmap>()
    /** The badge [dp] across, drawn for the map's label atlas ([MapSprites.SCALE] px per dp). */
    @Synchronized fun bitmap(kind:String,dp:Int):Bitmap=bitmaps.getOrPut(kind to dp){
        val px=(dp*MapSprites.SCALE).toInt();val b=Bitmap.createBitmap(px,px,Bitmap.Config.ARGB_8888)
        draw(Canvas(b),kind,px/2f,px/2f,px/2f,MapSprites.SCALE);b}
    /** The badge as a drawable, for lists. */
    fun drawable(kind:String,density:Float):Drawable=object:Drawable(){
        override fun draw(canvas:Canvas){val r=bounds;draw(canvas,kind,r.exactCenterX(),r.exactCenterY(),min(r.width(),r.height())/2f,density)}
        override fun setAlpha(alpha:Int){}
        override fun setColorFilter(filter:ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
    /** The badge centred on [x],[y] with radius [radius] px ([unit]: px per dp). */
    fun draw(c:Canvas,kind:String,x:Float,y:Float,radius:Float,unit:Float){
        val p=Paint(Paint.ANTI_ALIAS_FLAG);val fill=colour(kind)
        p.style=Paint.Style.FILL;p.color=Color.argb(60,0,0,0);c.drawCircle(x,y+unit*.5f,radius-unit*.2f,p)
        val r=radius-unit*.6f
        p.color=fill;c.drawCircle(x,y,r,p)
        p.style=Paint.Style.STROKE;p.strokeWidth=unit*1.4f;p.color=Color.WHITE;c.drawCircle(x,y,r-unit*.7f,p)
        symbol(c,p,kind,x,y,r*.5f,fill)
    }
    private fun symbol(c:Canvas,p:Paint,kind:String,x:Float,y:Float,s:Float,fill:Int){
        p.color=Color.WHITE;p.style=Paint.Style.FILL
        when(kind){
            "supermarket"->{ // A trolley: handle, basket, wheels.
                p.style=Paint.Style.STROKE;p.strokeWidth=s*.2f;p.strokeCap=Paint.Cap.ROUND;p.strokeJoin=Paint.Join.ROUND
                c.drawPath(Path().apply{moveTo(x-s*1.05f,y-s*.8f);lineTo(x-s*.7f,y-s*.8f);lineTo(x-s*.4f,y+s*.35f);lineTo(x+s*.75f,y+s*.35f)},p)
                p.style=Paint.Style.FILL
                c.drawPath(Path().apply{moveTo(x-s*.62f,y-s*.5f);lineTo(x+s*1.0f,y-s*.5f);lineTo(x+s*.8f,y+s*.18f);lineTo(x-s*.45f,y+s*.18f);close()},p)
                c.drawCircle(x-s*.3f,y+s*.78f,s*.2f,p);c.drawCircle(x+s*.6f,y+s*.78f,s*.2f,p)}
            "store"->{ // A shopping bag with a handle.
                c.drawRoundRect(RectF(x-s*.8f,y-s*.4f,x+s*.8f,y+s*.95f),s*.15f,s*.15f,p)
                p.style=Paint.Style.STROKE;p.strokeWidth=s*.2f
                c.drawArc(RectF(x-s*.42f,y-s*.95f,x+s*.42f,y-s*.1f),180f,180f,false,p)}
            "cafe"->{ // A cup with a handle, on a saucer.
                c.drawPath(Path().apply{moveTo(x-s*.85f,y-s*.55f);lineTo(x+s*.55f,y-s*.55f);lineTo(x+s*.45f,y+s*.45f);quadTo(x+s*.4f,y+s*.7f,x+s*.15f,y+s*.7f);lineTo(x-s*.45f,y+s*.7f);quadTo(x-s*.7f,y+s*.7f,x-s*.75f,y+s*.45f);close()},p)
                c.drawRoundRect(RectF(x-s*1.0f,y+s*.82f,x+s*.75f,y+s*1.0f),s*.09f,s*.09f,p)
                p.style=Paint.Style.STROKE;p.strokeWidth=s*.18f
                c.drawCircle(x+s*.68f,y-s*.08f,s*.28f,p)
                p.strokeCap=Paint.Cap.ROUND;p.strokeWidth=s*.13f
                for(dx in floatArrayOf(-.45f,-.05f))c.drawPath(Path().apply{moveTo(x+s*dx,y-s*.75f);quadTo(x+s*(dx+.2f),y-s*.95f,x+s*dx,y-s*1.15f)},p)}
            else->{ // A parcel with tape.
                c.drawRoundRect(RectF(x-s*.9f,y-s*.7f,x+s*.9f,y+s*.85f),s*.12f,s*.12f,p)
                p.color=fill;c.drawRect(x-s*.13f,y-s*.7f,x+s*.13f,y+s*.85f,p);c.drawRect(x-s*.9f,y-s*.2f,x+s*.9f,y-s*.06f,p)}
        }
    }
}
