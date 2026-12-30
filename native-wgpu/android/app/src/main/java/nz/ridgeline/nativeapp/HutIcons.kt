package nz.ridgeline.nativeapp

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.Drawable

/** The map's hut and bivouac symbols (the website's huts.js), in the hut names' cream with a dark
 * outline: a small hut, and NZ Topo50's own bivouac, a rock shelter's round mouth on a ground line. */
internal object HutIcons{
    const val HUT="hut";const val BIVOUAC="bivouac"
    private const val CREAM=0xFFF6DB94.toInt();private const val EDGE=0xFF233D34.toInt()
    /** Both are drawn in a 20 by 20 box. */
    private const val BOX=20f
    private fun lines(vararg v:Float)=Path().apply{moveTo(v[0],v[1]);for(i in 2 until v.size step 2)lineTo(v[i],v[i+1]);close()}
    /** Walls under wide eaves, a chimney, and its door. */
    private val hut=lines(10f,2.6f,18f,9.7f,16.6f,11.3f,15.6f,10.4f,15.6f,17f,4.4f,17f,4.4f,10.4f,3.4f,11.3f,2f,9.7f,4.9f,7.1f,4.9f,3.9f,7f,3.9f,7f,5.3f)
    private val door=lines(8.3f,17f,8.3f,12.2f,11.7f,12.2f,11.7f,17f)
    /** Topo50's proportions: the disc cut 0.72 of its radius below its middle, the line 1.7 out each way. */
    private val bivouac=Path().apply{moveTo(1.7f,13.5f);lineTo(6.36f,13.5f);arcTo(RectF(4.95f,4.95f,15.05f,15.05f),136.1f,267.8f);lineTo(18.3f,13.5f);lineTo(18.3f,15.1f);lineTo(1.7f,15.1f);close()}
    /** [kind] with its box [size] px across, its corner at [x],[y]. */
    fun draw(c:Canvas,kind:String,x:Float,y:Float,size:Float){
        val p=Paint(Paint.ANTI_ALIAS_FLAG);val body=if(kind==BIVOUAC)bivouac else hut
        c.save();c.translate(x,y);c.scale(size/BOX,size/BOX)
        p.color=EDGE;p.style=Paint.Style.STROKE;p.strokeWidth=2.8f;p.strokeJoin=Paint.Join.ROUND;c.drawPath(body,p)
        p.color=CREAM;p.style=Paint.Style.FILL;c.drawPath(body,p)
        if(kind!=BIVOUAC){p.color=EDGE;c.drawPath(door,p)}
        c.restore()
    }
    private val bitmaps=HashMap<Pair<String,Int>,Bitmap>()
    /** The symbol for the map's label atlas, larger closer in (the same picture between steps:
     * a new one is painted into the atlas again). */
    @Synchronized fun bitmap(kind:String,zoom:Double):Bitmap{val dp=if(zoom<13)17 else if(zoom<14.5)19 else 22
        return bitmaps.getOrPut(kind to dp){val px=(dp*MapSprites.SCALE).toInt()
            Bitmap.createBitmap(px,px,Bitmap.Config.ARGB_8888).also{draw(Canvas(it),kind,0f,0f,px.toFloat())}}}
    /** The ring round the hut whose page is open, in an open track's yellow with the symbols' dark edge. */
    val ring:Bitmap by lazy{val s=MapSprites.SCALE;val c=RING/2*s
        Bitmap.createBitmap((RING*s).toInt(),(RING*s).toInt(),Bitmap.Config.ARGB_8888).also{val p=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE}
            p.color=EDGE;p.strokeWidth=6*s;Canvas(it).drawCircle(c,c,17*s,p);p.color=0xFFFFC94A.toInt();p.strokeWidth=3.4f*s;Canvas(it).drawCircle(c,c,17*s,p)}}
    private const val RING=42f
    /** Both, side by side, for the Layers panel. */
    fun key():Drawable=object:Drawable(){
        override fun draw(canvas:Canvas){val s=bounds.height().toFloat();val y=bounds.top.toFloat();draw(canvas,HUT,bounds.left.toFloat(),y,s);draw(canvas,BIVOUAC,bounds.right-s,y,s)}
        override fun setAlpha(alpha:Int){}
        override fun setColorFilter(filter:ColorFilter?){}
        @Deprecated("Drawable API") override fun getOpacity()=PixelFormat.TRANSLUCENT
    }
}
