package nz.ridgeline.nativeapp

import android.content.res.AssetManager
import org.json.JSONObject
import java.util.zip.GZIPInputStream

/** DOC's walk lines bundled with the app (tools/walk-lines.mjs), for when DOC's live
 * line service has none: it has dropped some walks' lines (the Routeburn Track among
 * them), and their summaries then had no line, profile or huts. Read once, on first
 * use (off the main thread); each walk's pieces decoded only when asked for. */
internal object WalkLines {
    /** In the source tree (gzipped); the Android build stores it unpacked, as [PACKED]. */
    const val ASSET="walks/lines.json.gz"
    /** The name it has in the APK: aapt unpacks .gz assets and drops the suffix. */
    const val PACKED="walks/lines.json"
    @Volatile private var pieces:Map<String,List<String>>?=null
    /** Each walk's extent [west, south, east, north], worked out once. */
    @Volatile private var boxes:Map<String,DoubleArray>?=null
    /** The walk's pieces (lon/lat), or none. Blocks on the first read: call off the main thread. */
    fun get(assets:AssetManager,guid:String):List<List<Coordinate>> =
        map(assets)[guid.lowercase()].orEmpty().map{WalkRecords.decode(it)}.filter{it.size>=2}
    /** The bundled walks crossing [box] (degrees, [west, south, east, north]), but for
     * those in [except] (DOC's live answer has them): DOC's map tiles of walk lines
     * lack the walks its service dropped, so a tap on the Kepler Track found only its
     * shorter section walks. Blocks on the first read: call off the main thread. */
    fun crossing(assets:AssetManager,box:DoubleArray,except:Set<String>)=crossing(map(assets),box,except)
    internal fun crossing(all:Map<String,List<String>>,box:DoubleArray,except:Set<String>):List<DocTracks.WalkLine>{
        val extents=boxes(all)
        return extents.mapNotNull{(guid,b)->
            if(guid in except||b[0]>box[2]||b[2]<box[0]||b[1]>box[3]||b[3]<box[1])return@mapNotNull null
            val paths=all[guid].orEmpty().map{WalkRecords.decode(it)}.filter{it.size>=2}
            if(paths.isEmpty())null else DocTracks.WalkLine(guid,paths.sumOf{DocTracks.length(it)},paths)
        }
    }
    @Synchronized private fun boxes(all:Map<String,List<String>>):Map<String,DoubleArray>{
        boxes?.takeIf{all===pieces}?.let{return it}
        val out=HashMap<String,DoubleArray>(all.size*2)
        for((guid,list) in all){val b=doubleArrayOf(180.0,90.0,-180.0,-90.0)
            for(p in list)for(c in WalkRecords.decode(p)){b[0]=minOf(b[0],c.longitude);b[1]=minOf(b[1],c.latitude);b[2]=maxOf(b[2],c.longitude);b[3]=maxOf(b[3],c.latitude)}
            if(b[0]<=b[2])out[guid]=b}
        if(all===pieces)boxes=out
        return out
    }
    @Synchronized private fun map(assets:AssetManager):Map<String,List<String>>{
        pieces?.let{return it}
        val read=runCatching{
            // As packaged (unpacked by aapt); the gzipped name only if a build kept it.
            val json=runCatching{assets.open(PACKED).use{String(it.readBytes(),Charsets.UTF_8)}}
                .getOrElse{GZIPInputStream(assets.open(ASSET)).use{String(it.readBytes(),Charsets.UTF_8)}}
            parse(json)
        }.getOrElse{emptyMap()}
        pieces=read
        return read
    }
    /** { "<guid>": ["<piece>", …] } as read from the asset. */
    internal fun parse(json:String):Map<String,List<String>>{
        val o=JSONObject(json);val out=HashMap<String,List<String>>(o.length()*2)
        for(key in o.keys()){val a=o.optJSONArray(key)?:continue;out[key]=List(a.length()){a.optString(it)}.filter{it.isNotEmpty()}}
        return out
    }
}
