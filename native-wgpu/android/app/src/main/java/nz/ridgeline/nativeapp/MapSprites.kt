package nz.ridgeline.nativeapp

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import kotlin.math.ceil
import kotlin.math.max

/** A picture fixed to a point on the map (a waypoint pin, a ruler point, A and B), drawn by the
 * renderer with the map's names so it moves exactly with the ground ([bottom]: the picture's
 * bottom centre on the point, else its centre). Hidden below [minZoom]. */
internal class MapSprite(val point:Coordinate,val bitmap:Bitmap,val bottom:Boolean=false,val minZoom:Double=0.0)

internal object MapSprites{
    /** The label atlas's density: 2 px per dp. */
    const val SCALE=2f
    /** [view] drawn into a sprite bitmap ([width], [height] in px; -1 for its own size). */
    fun of(view:View,width:Int=-1,height:Int=-1):Bitmap{
        fun spec(s:Int)=if(s>=0)View.MeasureSpec.makeMeasureSpec(s,View.MeasureSpec.EXACTLY)else View.MeasureSpec.makeMeasureSpec(0,View.MeasureSpec.UNSPECIFIED)
        view.measure(spec(width),spec(height));view.layout(0,0,view.measuredWidth,view.measuredHeight)
        val f=SCALE/view.resources.displayMetrics.density
        val bitmap=Bitmap.createBitmap(max(1,ceil(view.measuredWidth*f).toInt()),max(1,ceil(view.measuredHeight*f).toInt()),Bitmap.Config.ARGB_8888)
        val canvas=Canvas(bitmap);canvas.scale(f,f);view.draw(canvas)
        return bitmap
    }
}
