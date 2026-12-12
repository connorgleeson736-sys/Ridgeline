package nz.ridgeline.nativeapp

import android.content.Context
import org.json.JSONObject

/** DOC's own summaries, bundled (assets/doc-summaries.json, tools/package-assets.mjs):
 * a walk's introduction by its id and a hut's page lead by where it is, so the track
 * and hut sheets show them offline and before DOC's services answer. */
object DocSummaries {
    private class Hut(val at:Coordinate,val name:String,val text:String)
    private class Data(val walks:Map<String,String>,val huts:List<Hut>)
    @Volatile private var data:Data?=null
    private fun load(context:Context):Data=data?:synchronized(this){data?:runCatching{
        val j=JSONObject(context.assets.open("doc-summaries.json").bufferedReader().use{it.readText()})
        val w=j.optJSONObject("walks");val walks=HashMap<String,String>()
        w?.keys()?.forEach{k->walks[k]=w.optString(k)}
        val a=j.optJSONArray("huts");val huts=ArrayList<Hut>()
        if(a!=null)for(i in 0 until a.length()){val h=a.getJSONArray(i);huts+=Hut(Coordinate(h.getDouble(0),h.getDouble(1)),h.getString(2),h.getString(3))}
        Data(walks,huts)}.getOrElse{Data(emptyMap(),emptyList())}.also{data=it}}
    /** Reads the file off the main thread, before a sheet first needs it. */
    fun preload(context:Context){Thread({load(context)},"doc-summaries").start()}
    /** A walk's summary by its id (DOC's page GUID), or "". */
    fun walk(context:Context,guid:String?)=guid?.let{load(context).walks[it.lowercase()]}.orEmpty()
    /** The summary of the hut at [at]: the same name within 300 m, else the nearest within 60 m. */
    fun hut(context:Context,name:String,at:Coordinate):String{
        val huts=load(context).huts
        val same=huts.filter{it.name.equals(name,true)}.map{it to DocTracks.meters(it.at,at)}.filter{it.second<300}.minByOrNull{it.second}?.first
        return (same?:huts.map{it to DocTracks.meters(it.at,at)}.filter{it.second<60}.minByOrNull{it.second}?.first)?.text.orEmpty()
    }
}
