package nz.ridgeline.nativeapp

import android.graphics.*
import java.util.concurrent.Executors
import java.util.concurrent.Future
import kotlin.math.*

/** A print-resolution map for PDFs, stitched from the map's own tiles (NZ Topo,
 * LINZ aerial or satellite) instead of a screen capture, which printed at about
 * 75 dpi. The open route is drawn on top. */
internal object PrintMap {
    const val DPI=200.0
    data class Plan(val zoom:Int,val width:Int,val height:Int,val tiles:List<GpuUploadQueue.Id>,val x0:Double,val y0:Double,val x1:Double,val y1:Double)
    /** Pixels for a map [mapWidthPt] points wide at [dpi], and the tile zoom
     * whose 256 px tiles reach that resolution (at most [maxZoom] and
     * [maxTiles] tiles). Never finer than the tiles themselves. */
    /** [native]: the map at its tiles' own size (no resizing, so lines stay crisp: [dpi] or more). */
    fun plan(b:TileLoader.Bounds,mapWidthPt:Double,maxZoom:Int,dpi:Double=DPI,maxTiles:Int=480,maxPixels:Long=12_000_000,native:Boolean=false):Plan{
        val x0=(b.west+180)/360;val x1=(b.east+180)/360;val y0=CameraMath.mercatorY(b.north);val y1=CameraMath.mercatorY(b.south)
        require(x1>x0&&y1>y0){"Choose an area on the map."}
        val aspect=(y1-y0)/(x1-x0)
        val wanted=mapWidthPt/72*dpi
        fun count(z:Int):Long{val n=1 shl z;return (floor(x1*n).toLong()-floor(x0*n).toLong()+1)*(floor(y1*n).toLong()-floor(y0*n).toLong()+1)}
        var z=ceil(log2(wanted/((x1-x0)*256))).toInt().coerceIn(0,maxZoom)
        while(z>0&&count(z)>maxTiles)z--
        var width=if(native)(x1-x0)*256*(1 shl z) else min(wanted,(x1-x0)*256*(1 shl z))
        if(width*width*aspect>maxPixels)width=sqrt(maxPixels/aspect)
        val w=max(1,width.roundToInt());val h=max(1,(width*aspect).roundToInt())
        val n=1 shl z
        val tiles=buildList{for(y in floor(y0*n).toInt()..floor(y1*n).toInt().coerceAtMost(n-1))for(x in floor(x0*n).toInt()..floor(x1*n).toInt().coerceAtMost(n-1))add(GpuUploadQueue.Id(z,x,y))}
        return Plan(z,w,h,tiles,x0,y0,x1,y1)
    }
    /** Saved PDFs: at least 400 dpi, so the map stays sharp when zoomed in on (never finer than the tiles). */
    const val PDF_DPI=400.0
    /** JPEG quality of aerial and satellite PDF maps (NZ Topo is lossless). */
    const val PHOTO_QUALITY=95
    /** Tiles per side of one rendered piece of a PDF map (about 2048 px). */
    const val CHUNK_TILES=8
    /** Pixels each piece reaches over its right and bottom neighbours, so no seam shows between them. */
    const val OVERLAP=2
    /** A piece of [Plan]'s map: pixels [left, right) × [top, bottom) and the tiles under them. */
    data class Chunk(val left:Int,val top:Int,val right:Int,val bottom:Int,val tiles:List<GpuUploadQueue.Id>){val width get()=right-left;val height get()=bottom-top}
    /** [plan]'s map in tile-aligned pieces of at most [per]² tiles (plus [OVERLAP] pixels),
     * so a very large map is drawn and stored a piece at a time. */
    fun chunks(plan:Plan,per:Int=CHUNK_TILES):List<Chunk>{
        if(plan.tiles.isEmpty())return emptyList()
        val n=(1 shl plan.zoom).toDouble()
        val tx0=plan.tiles.minOf{it.x};val tx1=plan.tiles.maxOf{it.x};val ty0=plan.tiles.minOf{it.y};val ty1=plan.tiles.maxOf{it.y}
        fun px(x:Int)=((x/n-plan.x0)/(plan.x1-plan.x0)*plan.width).roundToInt().coerceIn(0,plan.width)
        fun py(y:Int)=((y/n-plan.y0)/(plan.y1-plan.y0)*plan.height).roundToInt().coerceIn(0,plan.height)
        fun tileX(p:Double)=floor((plan.x0+p/plan.width*(plan.x1-plan.x0))*n).toInt()
        fun tileY(p:Double)=floor((plan.y0+p/plan.height*(plan.y1-plan.y0))*n).toInt()
        val out=ArrayList<Chunk>()
        for(cy in ty0..ty1 step per)for(cx in tx0..tx1 step per){
            val left=if(cx==tx0)0 else px(cx);val top=if(cy==ty0)0 else py(cy)
            val right=min(plan.width,(if(cx+per>tx1)plan.width else px(cx+per))+OVERLAP)
            val bottom=min(plan.height,(if(cy+per>ty1)plan.height else py(cy+per))+OVERLAP)
            if(right<=left||bottom<=top)continue
            val xs=tileX(left.toDouble())..tileX(right-1e-6);val ys=tileY(top.toDouble())..tileY(bottom-1e-6)
            out+=Chunk(left,top,right,bottom,plan.tiles.filter{it.x in xs&&it.y in ys})
        }
        return out
    }
    /** One stored piece of a PDF map: [chunk]'s pixels as a JPEG file. */
    data class Piece(val chunk:Chunk,val file:java.io.File,val lossless:Boolean=false)
    /** Draws [plan]'s map a piece at a time into JPEG files in [dir]; null if cancelled
     * or nothing could be drawn. [progress] counts tiles. */
    fun renderPieces(plan:Plan,fetch:(Int,Int,Int)->ByteArray?,route:List<Coordinate>,routeWidthPx:Float,dir:java.io.File,lossless:Boolean=false,quality:Int=PHOTO_QUALITY,progress:(Int,Int)->Boolean):List<Piece>?{
        val chunks=chunks(plan);val total=chunks.sumOf{it.tiles.size};var done=0
        dir.mkdirs()
        val pool=Executors.newFixedThreadPool(6)
        try{
            return chunks.mapIndexed{i,chunk->
                val bitmap=Bitmap.createBitmap(chunk.width,chunk.height,Bitmap.Config.ARGB_8888)
                try{
                    if(!draw(Canvas(bitmap),plan,chunk,fetch,route,routeWidthPx,pool){progress(done+it,total)})return null
                    done+=chunk.tiles.size
                    val file=java.io.File(dir,if(lossless)"piece-$i.rgb" else "piece-$i.jpg")
                    if(lossless)writeLossless(bitmap,file)
                    else java.io.FileOutputStream(file).use{if(!bitmap.compress(Bitmap.CompressFormat.JPEG,quality,it))return null}
                    Piece(chunk,file,lossless)
                }finally{bitmap.recycle()}
            }
        }finally{pool.shutdownNow()}
    }
    /** [bitmap] as a PDF's lossless image data: RGB rows, each led by PNG's "Up" filter
     * (the row's difference from the one above), deflated. */
    private fun writeLossless(bitmap:Bitmap,file:java.io.File){
        val w=bitmap.width;val row=IntArray(w);var above=ByteArray(w*3);val line=ByteArray(w*3);val out=ByteArray(1+w*3)
        java.util.zip.DeflaterOutputStream(java.io.BufferedOutputStream(java.io.FileOutputStream(file),1 shl 16),java.util.zip.Deflater(6)).use{z->
            for(y in 0 until bitmap.height){
                bitmap.getPixels(row,0,w,0,y,w,1)
                for(x in 0 until w){val c=row[x];line[x*3]=(c shr 16).toByte();line[x*3+1]=(c shr 8).toByte();line[x*3+2]=c.toByte()}
                out[0]=2;for(i in line.indices)out[i+1]=(line[i]-above[i]).toByte()
                z.write(out);above=line.copyOf()
            }
        }
    }
    /** Draws [plan]'s tiles (fetched four at a time) and [route]; null if
     * cancelled. A missing tile falls back to its parent. */
    fun render(plan:Plan,fetch:(Int,Int,Int)->ByteArray?,route:List<Coordinate>,routeWidthPx:Float,progress:(Int,Int)->Boolean):Bitmap?{
        val out=Bitmap.createBitmap(plan.width,plan.height,Bitmap.Config.ARGB_8888)
        val pool=Executors.newFixedThreadPool(4)
        try{
            if(!draw(Canvas(out),plan,Chunk(0,0,plan.width,plan.height,plan.tiles),fetch,route,routeWidthPx,pool){progress(it,plan.tiles.size)}){out.recycle();return null}
        }finally{pool.shutdownNow()}
        return out
    }
    /** Draws [chunk] of [plan] onto [canvas] (its top left at the chunk's); false if cancelled. */
    private fun draw(canvas:Canvas,plan:Plan,chunk:Chunk,fetch:(Int,Int,Int)->ByteArray?,route:List<Coordinate>,routeWidthPx:Float,pool:java.util.concurrent.ExecutorService,progress:(Int)->Boolean):Boolean{
        canvas.drawColor(Color.rgb(242,240,232))
        canvas.translate(-chunk.left.toFloat(),-chunk.top.toFloat())
        val paint=Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
        val n=(1 shl plan.zoom).toDouble()
        fun px(mx:Double)=((mx-plan.x0)/(plan.x1-plan.x0)*plan.width).toFloat()
        fun py(my:Double)=((my-plan.y0)/(plan.y1-plan.y0)*plan.height).toFloat()
        fun decode(bytes:ByteArray?)=bytes?.let{BitmapFactory.decodeByteArray(it,0,it.size)}
        val tiles=chunk.tiles
        val jobs:List<Future<Pair<Bitmap?,Rect?>>> = tiles.map{t->pool.submit<Pair<Bitmap?,Rect?>>{
            decode(fetch(t.z,t.x,t.y))?.let{return@submit it to null}
            if(t.z==0)return@submit null to null
            val parent=decode(fetch(t.z-1,t.x/2,t.y/2))?:return@submit null to null
            val hw=parent.width/2;val hh=parent.height/2
            parent to Rect((t.x%2)*hw,(t.y%2)*hh,(t.x%2)*hw+hw,(t.y%2)*hh+hh)
        }}
        for((i,t)in tiles.withIndex()){
            if(!progress(i)){jobs.forEach{it.cancel(true)};return false}
            val (bitmap,src)=runCatching{jobs[i].get()}.getOrDefault(null to null)
            if(bitmap!=null){
                // Whole-pixel edges shared with the neighbours: no seams, and at the tiles' own
                // size each is copied exactly, not resampled.
                val dst=RectF(Math.round(px(t.x/n)).toFloat(),Math.round(py(t.y/n)).toFloat(),Math.round(px((t.x+1)/n)).toFloat(),Math.round(py((t.y+1)/n)).toFloat())
                canvas.drawBitmap(bitmap,src,dst,paint);bitmap.recycle()
            }
        }
        if(route.size>=2){
            val path=Path()
            route.forEachIndexed{i,p->val x=px((p.longitude+180)/360);val y=py(CameraMath.mercatorY(p.latitude));if(i==0)path.moveTo(x,y)else path.lineTo(x,y)}
            val stroke=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeJoin=Paint.Join.ROUND;strokeCap=Paint.Cap.ROUND}
            stroke.color=Color.WHITE;stroke.strokeWidth=routeWidthPx*1.8f;canvas.drawPath(path,stroke)
            stroke.color=Color.rgb(214,88,37);stroke.strokeWidth=routeWidthPx;canvas.drawPath(path,stroke)
        }
        return true
    }
}
