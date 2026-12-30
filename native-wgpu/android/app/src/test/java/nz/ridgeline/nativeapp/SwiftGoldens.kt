package nz.ridgeline.nativeapp

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import java.io.File

/** Writes what the Android code produces for real inputs, for the iOS app's parity
 * tests (native-wgpu/ios/CoreTests/Goldens): the Swift port must reproduce it
 * exactly. Runs only when SWIFT_GOLDENS names the output folder. */
class SwiftGoldens {
    private val fixtures get()=File(requireNotNull(System.getProperty("ridgeline.fixtures")))
    private val assets get()=File(requireNotNull(System.getProperty("ridgeline.assets")))
    private fun out()=System.getenv("SWIFT_GOLDENS")?.let{File(it).apply{mkdirs()}}
    private fun p(x:VectorTile.Point)=JSONArray().put(x.x).put(x.y)
    private fun value(v:Any)=when(v){is Long->JSONObject().put("long",v.toString());is Double->JSONObject().put("double",v);is Boolean->JSONObject().put("bool",v);else->JSONObject().put("string",v.toString())}
    /** A line's points as a count, its ends and an order-sensitive sum (exact in both languages). */
    private fun digest(points:List<VectorTile.Point>):JSONObject{var d=0.0;for((i,x) in points.withIndex())d+=x.x*(i+1)+x.y*(i+2)
        return JSONObject().put("n",points.size).put("first",p(points.first())).put("last",p(points.last())).put("sum",d)}
    private fun features(decoded:List<VectorTile.Feature>)=JSONArray().apply{for(f in decoded)put(JSONObject().put("layer",f.layer).put("id",f.id.toString()).put("type",f.type)
        .put("properties",JSONObject().apply{for((k,v) in f.properties)put(k,value(v))})
        .put("paths",JSONArray().apply{for(path in f.paths)put(digest(path))}))}
    private fun output(o:TopographyStyle.Output)=JSONObject()
        .put("lines",JSONArray().apply{for(l in o.lines)put(JSONObject().put("points",digest(l.points)).put("color",l.color).put("width",l.width.toDouble()).put("dash",l.dash.toDouble()).put("gap",l.gap.toDouble()).put("order",l.order))})
        .put("labels",JSONArray().apply{for(l in o.labels)put(JSONObject().put("point",p(l.point)).put("text",l.text).put("size",l.size.toDouble()).put("color",l.color).put("priority",l.priority).put("bold",l.bold).put("circle",l.circle).put("key",l.key).put("anchor",l.anchor).put("variable",l.variable).put("spacing",l.spacing.toDouble()).put("ref",l.ref).put("section",l.section))})
    @Test fun topography(){
        val dir=out()?:return
        val style=TopographyStyle(File(assets,"topography-style.json").readText())
        val states=listOf("default" to MapSettings.State(),"contours" to MapSettings.State(contours=true),"nothing" to MapSettings.State(names=false,peaks=false,roads=false,tracks=false,huts=false))
        val tiles=JSONArray()
        for((file,z,x,y) in listOf(listOf("topography/linz-12-3983-2600.pbf",12,3983,2600),listOf("tracks/14-15885-10468.pbf",14,15885,10468))){
            file as String;z as Int;x as Int;y as Int
            val bytes=File(fixtures,file).readBytes()
            val everything=style.sourceLayers(MapSettings.State(contours=true),16.0)+setOf("streets","contours","place_labels","water_lines","water_polygons","pois","boundaries")
            val builds=JSONArray()
            for((name,state) in states)for(quarter in 36..72 step 3){val zoom=quarter/4.0
                for(tileZoom in listOf(z.toDouble(),z-2.0)){
                    val layers=style.sourceLayers(state,zoom)
                    builds.put(output(style.build(VectorTile.decode(bytes,z,x,y,layers),state,zoom,tileZoom)).put("state",name).put("zoom",zoom).put("tileZoom",tileZoom).put("layers",JSONArray(layers.sorted())))
                }
            }
            val decoded=VectorTile.decode(bytes,z,x,y,everything)
            val crossings=JSONArray()
            for(f in decoded.filter{it.type==2}.take(30))for(path in f.paths)for(g in listOf(12,14,16))
                crossings.put(JSONObject().put("path",JSONArray().apply{for(q in path)put(p(q))}).put("g",g).put("out",JSONArray().apply{for((q,k) in TopographyStyle.crossings(path,g))put(JSONObject().put("p",p(q)).put("k",k))}))
            tiles.put(JSONObject().put("file",file).put("z",z).put("x",x).put("y",y).put("decodedLayers",JSONArray(everything.sorted())).put("features",features(decoded)).put("builds",builds).put("crossings",crossings))
        }
        File(dir,"topography.json").writeText(JSONObject().put("tiles",tiles).toString())
    }
}
