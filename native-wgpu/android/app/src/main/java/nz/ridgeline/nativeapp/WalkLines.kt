package nz.ridgeline.nativeapp

import android.content.res.AssetManager
import org.json.JSONObject
import java.util.zip.GZIPInputStream

/** DOC's walk lines bundled with the app (tools/walk-lines.mjs), for when DOC's live
 * line service has none: it has dropped some walks' lines (the Routeburn Track among
 * them), and their summaries then had no line, profile or huts. Read once, on first
 * use (off the main thread); each walk's pieces decoded only when asked for. */
internal object WalkLines {
    const val ASSET="walks/lines.json.gz"
    @Volatile private var pieces:Map<String,List<String>>?=null
    /** The walk's pieces (lon/lat), or none. Blocks on the first read: call off the main thread. */
    fun get(assets:AssetManager,guid:String):List<List<Coordinate>> =
        map(assets)[guid.lowercase()].orEmpty().map{WalkRecords.decode(it)}.filter{it.size>=2}
    @Synchronized private fun map(assets:AssetManager):Map<String,List<String>>{
        pieces?.let{return it}
        val read=runCatching{
            val json=GZIPInputStream(assets.open(ASSET)).use{String(it.readBytes(),Charsets.UTF_8)}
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
