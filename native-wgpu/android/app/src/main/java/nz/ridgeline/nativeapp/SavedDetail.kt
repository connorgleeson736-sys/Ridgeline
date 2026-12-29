package nz.ridgeline.nativeapp

import kotlin.math.PI
import kotlin.math.asinh
import kotlin.math.floor
import kotlin.math.min
import kotlin.math.tan

/** How deep the saved regions go at each place, from their metadata alone (no database
 * reads): a wanted tile finer than that is drawn from its saved ancestor at once, instead of
 * the coarse backdrop while its network request fails (seconds with a weak signal, up to
 * the request timeouts). Regions hold imagery to their detail zoom (NZ Topo to 17) and,
 * with a photo map, the elevation under every tile (TileLoader.downloadRegion). */
internal class SavedDetail(private val areas:List<Area>) {
    enum class Kind { AERIAL, TOPO, ELEVATION }
    /** One region: its box (Mercator 0..1, west, north, east, south) or painted cells, and
     * the finest zoom it keeps of each kind. */
    class Area(val box:DoubleArray?,val cells:Map<Int,Int>?,val zooms:Map<Kind,Int>)
    fun isEmpty()=areas.isEmpty()
    /** The finest zoom of [kind] saved over the tile's centre, or -1. A geometry tile at
     * zoom z reads elevation at z - 1 (DemSampling.terrainSourceZoom), so elevation saved
     * to zoom d holds terrain tiles to d + 1. */
    fun finest(z:Int,x:Int,y:Int,kind:Kind):Int{
        val n=(1 shl z).toDouble();val mx=(x+.5)/n;val my=(y+.5)/n
        var best=-1
        for(a in areas){val zoom=a.zooms[kind]?:continue;if(zoom<=best)continue
            val d=if(a.cells!=null){
                val g=PaintedArea.GRID;val cx=floor(mx*g).toInt();val cy=floor(my*g).toInt()
                a.cells[PaintedArea.key(cx,cy)]?.let{min(zoom,PaintedArea.DETAILS[it]+if(kind==Kind.ELEVATION)1 else 0)}?:-1
            }else{val b=a.box!!;if(mx>=b[0]&&mx<=b[2]&&my>=b[1]&&my<=b[3])zoom else -1}
            if(d>best)best=d}
        return best
    }
    /** The saved ancestor to draw in place of tile [z]/[x]/[y] of [kind], or null when the
     * tile itself is saved or nothing is saved there. */
    fun standIn(z:Int,x:Int,y:Int,kind:Kind):Triple<Int,Int,Int>?{
        val d=finest(z,x,y,kind);if(d<0||d>=z)return null
        val s=z-d;return Triple(d,x shr s,y shr s)
    }
    companion object {
        val NONE=SavedDetail(emptyList())
        /** From saved regions' metadata (OfflineStore.Metadata), as the download keeps them. */
        fun of(regions:List<OfflineStore.Metadata>)=SavedDetail(regions.mapNotNull{m->
            val bases=(listOf(m.basemap)+m.also).toSet()
            val photo=bases.any{it!=MapSettings.Base.TOPO.name}
            val zooms=HashMap<Kind,Int>()
            // Esri's satellite map left the apps: those regions' photos are not the aerial map's.
            if(MapSettings.Base.LINZ.name in bases)zooms[Kind.AERIAL]=m.zoom
            // NZ Topo: the map itself, or with a photo map (older regions: with the overlays).
            if(MapSettings.Base.TOPO.name in bases||photo&&(m.topo?:m.overlays))zooms[Kind.TOPO]=min(m.zoom,TOPO_MAX_ZOOM)
            if(photo)zooms[Kind.ELEVATION]=min(m.zoom,PaintedArea.ELEVATION_ZOOM)+1
            if(zooms.isEmpty())return@mapNotNull null
            val cells=m.cells?.let{PaintedArea.decode(it)}
            if(cells!=null)Area(null,cells,zooms)
            else Area(doubleArrayOf((m.bounds.west+180)/360,mercatorY(m.bounds.north),(m.bounds.east+180)/360,mercatorY(m.bounds.south)),null,zooms)
        })
        private fun mercatorY(lat:Double)=(1-asinh(tan(Math.toRadians(lat)))/PI)/2
    }
}
