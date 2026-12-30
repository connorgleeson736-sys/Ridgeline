package nz.ridgeline.nativeapp

import java.io.ByteArrayOutputStream
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import kotlin.math.*

/** Areas painted for offline download: a grid of zoom-[CELL_ZOOM] cells
 * (about 440 m square in New Zealand), each with one of [DETAILS]. Painting
 * overwrites, erasing removes; each stroke can be undone. Pure Kotlin: no
 * Android types, so it is unit tested. */
internal class PaintedArea {
    /** Cell key (y * 2^16 + x at zoom 16) to detail index in [DETAILS].
     * Concurrent: the overlay and estimate read it off the UI thread. */
    private val cells=java.util.concurrent.ConcurrentHashMap<Int,Int>()
    /** Each stroke's previous values (-1: unpainted), newest last. */
    private val strokes=ArrayDeque<HashMap<Int,Int>>()
    private var open:HashMap<Int,Int>?=null
    var revision=0L;private set
    val size get()=cells.size
    fun isEmpty()=cells.isEmpty()
    fun canUndo()=strokes.isNotEmpty()||open?.isNotEmpty()==true
    fun detailAt(key:Int):Int=cells[key]?:-1
    fun snapshot():Map<Int,Int> = HashMap(cells)

    fun begin(){end();open=HashMap()}
    /** Ends the current stroke (kept for undo if it changed anything). */
    fun end(){val s=open?:return;open=null;if(s.isNotEmpty()){strokes.addLast(s);while(strokes.size>MAX_UNDO)strokes.removeFirst()}}
    /** Reverts the current stroke (a second finger turned it into a map gesture). */
    fun cancel(){val s=open?:return;open=null;restore(s)}
    fun undo():Boolean{
        open?.let{if(it.isNotEmpty()){open=null;restore(it);return true}}
        val s=strokes.removeLastOrNull()?:return false;restore(s);return true
    }
    private fun restore(previous:Map<Int,Int>){for((k,v)in previous)if(v<0)cells.remove(k)else cells[k]=v;revision++}
    private fun set(key:Int,value:Int){
        val before=cells[key]?:-1;if(before==value)return
        val stroke=open?:HashMap<Int,Int>().also{open=it}
        if(key !in stroke)stroke[key]=before
        if(value<0)cells.remove(key)else cells[key]=value
        revision++
    }
    /** Paints (or with [detail] -1 erases) a disc at Mercator ([mx], [my]) with
     * radius [r] in Mercator units. Cells whose centre is inside, plus the
     * cell under the centre so a small brush always paints something. */
    fun dab(mx:Double,my:Double,r:Double,detail:Int){
        if(!mx.isFinite()||!my.isFinite())return
        val n=GRID.toDouble();val rc=max(r,0.0)*n
        val cx=mx*n;val cy=my*n
        val x0=floor(cx-rc).toInt().coerceIn(0,GRID-1);val x1=floor(cx+rc).toInt().coerceIn(0,GRID-1)
        val y0=floor(cy-rc).toInt().coerceIn(0,GRID-1);val y1=floor(cy+rc).toInt().coerceIn(0,GRID-1)
        if((x1-x0+1).toLong()*(y1-y0+1)>MAX_DAB_CELLS)return
        for(y in y0..y1)for(x in x0..x1){val dx=x+.5-cx;val dy=y+.5-cy;if(dx*dx+dy*dy<=rc*rc)paint(key(x,y),detail)}
        paint(key(floor(cx).toInt().coerceIn(0,GRID-1),floor(cy).toInt().coerceIn(0,GRID-1)),detail)
    }
    /** True where a brush at [detail] must leave a cell as it is (a track's line at a higher detail). */
    var keep:((key:Int,detail:Int)->Boolean)?=null
    private fun paint(key:Int,detail:Int){if(detail<0)set(key,-1)else if(keep?.invoke(key,detail)==true)return else if(cells.size<MAX_CELLS||cells.containsKey(key))set(key,detail)}
    /** Dabs every [r]/2 along a straight segment. */
    fun line(ax:Double,ay:Double,bx:Double,by:Double,r:Double,detail:Int){
        val steps=max(1,ceil(hypot(bx-ax,by-ay)/max(r*.5,1e-9)).toInt()).coerceAtMost(4096)
        for(i in 1..steps){val t=i.toDouble()/steps;dab(ax+(bx-ax)*t,ay+(by-ay)*t,r,detail)}
    }
    /** A corridor [halfWidthMeters] either side of a route, as one stroke. */
    fun corridor(points:List<Coordinate>,halfWidthMeters:Double,detail:Int){
        if(points.isEmpty())return
        begin()
        var previous:Pair<Double,Double>?=null
        for(p in points){
            val mx=(p.longitude+180)/360;val my=CameraMath.mercatorY(p.latitude)
            val r=metersToMercator(halfWidthMeters,p.latitude)
            val last=previous
            if(last==null)dab(mx,my,r,detail)else line(last.first,last.second,mx,my,r,detail)
            previous=mx to my
        }
        end()
    }
    /** Cells the open stroke has changed so far. */
    fun openKeys():Set<Int> = open?.keys?.toSet()?:emptySet()
    fun clear(){if(cells.isEmpty())return;begin();for(k in cells.keys.toList())set(k,-1);end()}
    fun replace(values:Map<Int,Int>){cells.clear();cells.putAll(values);strokes.clear();open=null;revision++}

    /** Image tiles to download (see [tilesOf]). */
    fun tiles()=tilesOf(cells)
    fun bounds()=boundsOf(cells)
    fun maxDetail()=cells.values.maxOrNull()?.let{DETAILS[it]}?:-1
    fun encode():String=encode(cells)

    companion object{
    /** An n×n RGBA coverage image of [cells] around (cx, cy) ± half (Mercator 0..1), and its
     * bounds (west, north, east, south). The image is locked to the cells' grid: a texel is a
     * whole number of cells (or a cell a whole number of texels) and its window starts on a texel
     * edge, so a painted shape looks the same at every zoom (sampling between cells made its edges
     * jump). A texel any part of which is painted is drawn whole, at [alpha], so edges stay sharp
     * when zoomed out (fading part-painted texels made them look soft); [under] gives the colour
     * (ARGB, 0 for none) where nothing is painted. */
    fun raster(cells:Map<Int,Int>,cx:Double,cy:Double,half:Double,n:Int,alpha:Int,under:((Double,Double)->Int)?=null):Pair<ByteArray,DoubleArray>{
        val g=GRID;val out=ByteArray(n*n*4)
        val k=ceil(log2(2*half*g/n)).toInt().coerceIn(-8,16)
        val texel=2.0.pow(k)/g
        val x0=floor((cx-half)/texel).toLong();val y0=floor((cy-half)/texel).toLong()
        val wx=x0*texel;val wy=y0*texel;val span=n*texel
        // Work follows the painted cells, not the image (a large image redrawn texel by texel
        // as the map panned made it stutter).
        val a=alpha.coerceIn(1,255).toByte()
        fun put(i:Int,d:Int){val c=COLORS[d];val o=i*4;out[o]=(c shr 16 and 255).toByte();out[o+1]=(c shr 8 and 255).toByte();out[o+2]=(c and 255).toByte();out[o+3]=a}
        if(k<=0){val per=1L shl -k
            for((key,d) in cells){if(d<0)continue
                val c0=(key and 0xffff)*per-x0;val r0=(key ushr 16)*per-y0
                if(c0>=n||r0>=n||c0+per<=0||r0+per<=0)continue
                val ca=max(0L,c0).toInt();val cb=min(n.toLong(),c0+per).toInt()
                for(row in max(0L,r0).toInt() until min(n.toLong(),r0+per).toInt()){val base=row*n;for(col in ca until cb)put(base+col,d)}}
        }else{val per=1L shl k;val best=HashMap<Int,Int>()
            for((key,d) in cells){if(d<0)continue
                val col=Math.floorDiv((key and 0xffff).toLong(),per)-x0;val row=Math.floorDiv((key ushr 16).toLong(),per)-y0
                if(col<0||col>=n||row<0||row>=n)continue
                val i=(row*n+col).toInt();val b0=best[i];if(b0==null||d>b0){best[i]=d;put(i,d)}}
        }
        if(under!=null)for(row in 0 until n){val my=wy+(row+.5)*texel
            for(col in 0 until n){val o=(row*n+col)*4;if(out[o+3].toInt()!=0)continue
                val argb=under(wx+(col+.5)*texel,my);if(argb==0)continue
                out[o]=(argb shr 16 and 255).toByte();out[o+1]=(argb shr 8 and 255).toByte();out[o+2]=(argb and 255).toByte();out[o+3]=(argb ushr 24).toByte()}}
        return out to doubleArrayOf(wx,wy,wx+span,wy+span)
    }
    /** Image tiles to download: every tile from zoom 0 to each cell's detail
     * zoom ([finest] at most: NZ Topo alone stops at its own) that covers a painted cell,
     * ordered coarse to fine. */
    fun tilesOf(cells:Map<Int,Int>,finest:Int=MAX_DETAIL_ZOOM):List<GpuUploadQueue.Id>{
        val byZoom=Array(MAX_DETAIL_ZOOM+1){HashSet<Long>()}
        for((k,d)in cells){val x=k and 0xffff;val y=k ushr 16;val dz=min(DETAILS[d],finest)
            for(z in 0..min(dz,CELL_ZOOM))byZoom[z].add(pack(x shr(CELL_ZOOM-z),y shr(CELL_ZOOM-z)))
            for(z in CELL_ZOOM+1..dz){val f=1 shl(z-CELL_ZOOM);for(dy in 0 until f)for(dx in 0 until f)byZoom[z].add(pack(x*f+dx,y*f+dy))}
        }
        val out=ArrayList<GpuUploadQueue.Id>(byZoom.sumOf{it.size})
        for(z in byZoom.indices)for(v in byZoom[z].sorted())out.add(GpuUploadQueue.Id(z,(v ushr 32).toInt(),(v and 0xffffffffL).toInt()))
        return out
    }
    /** Longitude/latitude bounds of the painted cells, or null if none. */
    fun boundsOf(cells:Map<Int,Int>):TileLoader.Bounds?{
        if(cells.isEmpty())return null
        var x0=Int.MAX_VALUE;var x1=-1;var y0=Int.MAX_VALUE;var y1=-1
        for(k in cells.keys){val x=k and 0xffff;val y=k ushr 16;x0=min(x0,x);x1=max(x1,x);y0=min(y0,y);y1=max(y1,y)}
        val n=GRID.toDouble()
        return TileLoader.Bounds(x0/n*360-180,CameraMath.latitude((y1+1)/n),(x1+1)/n*360-180,CameraMath.latitude(y0/n))
    }
        /** The cells a corridor would paint, without painting them. */
        fun corridorKeys(points:List<Coordinate>,halfWidthMeters:Double):Set<Int> =
            PaintedArea().apply{corridor(points,halfWidthMeters,0)}.cells.keys.toSet()
        const val CELL_ZOOM=16
        const val GRID=1 shl CELL_ZOOM
        /** Every detail a cell can have, as its imagery zoom, coarse to fine. Zooms 13 and 15 are
         * no longer offered: areas saved with them (1.0.4 and earlier) keep them. */
        val DETAILS=intArrayOf(13,14,15,16,17,18)
        /** The details offered (indices in [DETAILS]): Overview, Standard, Detailed, Maximum. */
        val CHOICES=intArrayOf(1,3,4,5)
        const val STANDARD=3
        val NAMES=arrayOf("Overview","Overview","Standard","Standard","Detailed","Maximum")
        /** Red, orange, yellow, green: as the stored-detail legend. */
        val COLORS=intArrayOf(0xffe0503a.toInt(),0xffe0503a.toInt(),0xffef8a2b.toInt(),0xffef8a2b.toInt(),0xffe8c22e.toInt(),0xff3fae5a.toInt())
        /** The offered detail of the same name as [d]. */
        fun choice(d:Int)=CHOICES.first{NAMES[it]==NAMES[d]}
        const val MAX_DETAIL_ZOOM=18
        /** The finest elevation a download keeps. Terrain is drawn from elevation one zoom coarser
         * than its imagery (DemSampling.terrainSourceZoom), so 17 is all that zoom-18 imagery uses. */
        const val ELEVATION_ZOOM=17
        /** Version 1's details (zooms 13, 14, 15, 17) in [DETAILS]. */
        private val VERSION_1=intArrayOf(0,1,2,4)
        /** About 100,000 km²: more than the South Island's hill country. */
        const val MAX_CELLS=400_000
        private const val MAX_DAB_CELLS=200_000L
        private const val MAX_UNDO=50
        fun key(x:Int,y:Int)=(y shl 16) or (x and 0xffff)
        private fun pack(x:Int,y:Int)=(x.toLong() shl 32) or (y.toLong() and 0xffffffffL)
        fun metersToMercator(meters:Double,latitude:Double)=meters/(40_075_016.686*cos(Math.toRadians(latitude)))
        /** Index in [DETAILS] for a stored imagery zoom, or -1 (below Overview). */
        fun detailForZoom(z:Int)=DETAILS.indexOfLast{it<=z}
        /** Compact text form: per detail, the count and sorted key deltas as
         * varints; gzip; Base64 (no wraps). */
        fun encode(cells:Map<Int,Int>):String{
            val raw=ByteArrayOutputStream()
            fun varint(value:Long){var v=value;while(v>=0x80){raw.write(((v and 0x7f) or 0x80).toInt());v=v ushr 7};raw.write(v.toInt())}
            raw.write(2)
            for(d in DETAILS.indices){
                val keys=cells.filterValues{it==d}.keys.map{it.toLong() and 0xffffffffL}.sorted()
                varint(keys.size.toLong());var last=0L;for(k in keys){varint(k-last);last=k}
            }
            val zipped=ByteArrayOutputStream();GZIPOutputStream(zipped).use{it.write(raw.toByteArray())}
            return java.util.Base64.getEncoder().encodeToString(zipped.toByteArray())
        }
        fun decode(text:String):Map<Int,Int>?=runCatching{
            val bytes=GZIPInputStream(java.util.Base64.getDecoder().decode(text).inputStream()).use{it.readBytes()}
            var at=0
            fun varint():Long{var shift=0;var v=0L;while(true){val b=bytes[at++].toInt() and 255;v=v or((b and 0x7f).toLong() shl shift);if(b<0x80)return v;shift+=7;require(shift<64)}}
            val version=bytes[at++].toInt();require(version==1||version==2)
            val out=HashMap<Int,Int>()
            for(d in if(version==1)VERSION_1 else DETAILS.indices.toList().toIntArray()){val n=varint();require(n in 0..MAX_CELLS.toLong());var k=0L;repeat(n.toInt()){k+=varint();out[k.toInt()]=d}}
            out
        }.getOrNull()
    }
}
