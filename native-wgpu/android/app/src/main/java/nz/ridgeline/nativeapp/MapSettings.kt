package nz.ridgeline.nativeapp
import android.content.Context

/** Immutable render/layer policy; readers never query preferences in frame loops. */
internal class MapSettings(context:Context){
    /** SATELLITE (Esri's World Imagery as the whole map) is no longer offered: a saved
     * choice of it opens as LINZ aerial, whose gaps Esri still fills. Kept for saved regions. */
    enum class Base{LINZ,SATELLITE,TOPO}
    data class State(val base:Base=Base.LINZ,val natural:Boolean=true,val names:Boolean=true,val peaks:Boolean=true,val roads:Boolean=true,val tracks:Boolean=true,val huts:Boolean=true,val contours:Boolean=false,/** Lines and labels where one imagery source meets another (off unless asked for). */
        val borders:Boolean=false,val hillshade:Boolean=false,val relief:Float=1f,val sky:Int=CLEAR_SKY,val threeD:Boolean=true,val lastPhoto:Base=Base.LINZ,
        /** DOC hunting permit areas (served live by DOC). */
        val hunting:Boolean=false,
        /** Te Araroa: the trail, its food stops, shops and places to stay (bundled). */
        val teAraroa:Boolean=false,
        /** The map zoom where NZ Topo changes from Topo250 to Topo50 (NaN: LINZ's own; TopoLayers). */
        val topoSwitch:Float=Float.NaN,
        /** The user's own waypoints as pins. */
        val waypoints:Boolean=true,
        /** The opened track or route, and its graph, coloured by how steep it is (Steepness). */
        val gradient:Boolean=false){
        fun needsElevation()=threeD||hillshade&&base!=Base.TOPO
        fun overlays()=base!=Base.TOPO&&(names||peaks||roads||tracks||huts||contours)
        fun enabled(group:String)=when(group){"names"->names;"peaks"->peaks;"roads"->roads;"tracks"->tracks;"huts"->huts;"contours"->contours;else->false}
    }
    private val prefs=context.getSharedPreferences("map-layers",0)
    @Volatile var state=State(
        base=runCatching{Base.valueOf(prefs.getString("base","LINZ")!!)}.getOrDefault(Base.LINZ).takeUnless{it==Base.SATELLITE}?:Base.LINZ,natural=prefs.getBoolean("natural",true),
        names=prefs.getBoolean("names",true),peaks=prefs.getBoolean("peaks",true),roads=prefs.getBoolean("roads",true),tracks=prefs.getBoolean("tracks",true),huts=prefs.getBoolean("huts",true),contours=prefs.getBoolean("contours",false),hunting=prefs.getBoolean("hunting",false),teAraroa=prefs.getBoolean("teAraroa",false),borders=prefs.getBoolean("imageryBorders",false),hillshade=prefs.getBoolean("hillshade",false),topoSwitch=prefs.getFloat("topoSwitch",Float.NaN).let{if(it.isFinite())it.coerceIn(TopoLayers.MIN_SWITCH,TopoLayers.MAX_SWITCH)else Float.NaN},waypoints=prefs.getBoolean("waypoints",true),gradient=prefs.getBoolean("gradient",false),relief=prefs.getFloat("relief",1f).takeIf{it.isFinite()}?.coerceIn(1f,2f)?:1f,sky=prefs.getInt("sky",CLEAR_SKY).let{if(it==0xffbdcbd0.toInt()&&!prefs.getBoolean("clearSkyDefault",false))CLEAR_SKY else it},lastPhoto=runCatching{Base.valueOf(prefs.getString("lastPhoto","LINZ")!!)}.getOrDefault(Base.LINZ).takeUnless{it!=Base.LINZ}?:Base.LINZ
    // Natural colour, no soft shading and the clear sky (night in dark mode: TerrainView)
    // are fixed; peak names follow the place names switch.
    ).let{it.copy(threeD=it.base!=Base.TOPO,natural=true,hillshade=false,sky=CLEAR_SKY,peaks=it.names)};private set
    // On by default: nearby terrain shows from its own elevation while the
    // neighbouring rim elevation is still downloading. Users can turn it off.
    @Volatile var progressiveTerrain=true
        private set
    fun progressiveTerrain(enabled:Boolean){progressiveTerrain=enabled;prefs.edit().putBoolean("progressiveTerrain",enabled).apply()}
    var onChange:(State,State)->Unit={_,_->}
    /** The offline Region page is open: the map lies flat under its frame, whatever the base map. */
    var flat=false;private set
    fun flat(on:Boolean){if(flat!=on){flat=on;change{it}}}
    /** The aerial map has its terrain (3D) and NZ Topo is flat: there is no switch between them. */
    fun change(update:(State)->State){val before=state;val candidate=update(before).let{it.copy(peaks=it.names,base=if(it.base==Base.SATELLITE)Base.LINZ else it.base)};val after=candidate.copy(threeD=!flat&&candidate.base!=Base.TOPO,lastPhoto=if(candidate.base!=Base.TOPO)candidate.base else before.lastPhoto);if(after==before)return;state=after
        prefs.edit().putBoolean("clearSkyDefault",true).putString("base",after.base.name).putBoolean("natural",after.natural).putBoolean("names",after.names).putBoolean("peaks",after.peaks).putBoolean("roads",after.roads).putBoolean("tracks",after.tracks).putBoolean("huts",after.huts).putBoolean("contours",after.contours).putBoolean("hunting",after.hunting).putBoolean("teAraroa",after.teAraroa).remove("borders").putBoolean("imageryBorders",after.borders).putBoolean("hillshade",after.hillshade).remove("slope").remove("avalanche").putBoolean("waypoints",after.waypoints).putBoolean("gradient",after.gradient).putFloat("topoSwitch",after.topoSwitch).putFloat("relief",after.relief).putInt("sky",after.sky).remove("threeD").putString("lastPhoto",after.lastPhoto.name).apply()
        onChange(before,after)
    }
}
/** The default sky: the clear-sky gradient (zero alpha selects it in the
 * renderer), deep blue overhead to pale haze at the horizon. */
internal const val CLEAR_SKY=0x0078b5fe
/** The night sky for dark mode: the renderer's night gradient (#0d1a26 overhead, as the website). */
internal const val NIGHT_SKY=0x000d1a26
