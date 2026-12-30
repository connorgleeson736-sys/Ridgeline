package nz.ridgeline.nativeapp

import nz.ridgeline.nativeapp.MapSettings.Base

/** The maps a painted area saves (the Paint tab's Maps row): LINZ aerial, NZ Topo or both,
 * always in that order. LINZ stands for the photo map. No Android types: unit tested. */
internal object PaintMaps {
    val ALL=listOf(Base.LINZ,Base.TOPO)
    /** Until the user picks: the map on show. Over the photos NZ Topo is saved too, unless it was last unticked. */
    fun following(shown:Base,topoToo:Boolean)=if(shown==Base.TOPO)listOf(Base.TOPO) else if(topoToo)ALL else listOf(Base.LINZ)
    /** Those a saved region holds: its [basemap], and NZ Topo with it. */
    fun of(basemap:Base,topo:Boolean)=following(basemap,topo)
    /** The map to show once [maps] are picked in place of [before]: a newly ticked aerial shows
     * (unticking everything but NZ Topo had hidden it), else the map on show if it is one of them. */
    fun show(now:Base,before:List<Base>,maps:List<Base>)=if(now==Base.TOPO&&Base.LINZ in maps&&Base.LINZ !in before)Base.LINZ
        else if(photo(now) in maps)now else maps.first()
    /** [maps] with the map on show, which is always saved. */
    fun with(maps:List<Base>,shown:Base)=ALL.filter{it in maps||it==photo(shown)}
    private fun photo(b:Base)=if(b==Base.TOPO)Base.TOPO else Base.LINZ
    /** Short, for the row beside the Line | Brush switch. */
    fun name(maps:List<Base>)=if(maps.size>1)"Aerial + Topo" else if(Base.TOPO in maps)"NZ Topo" else "Aerial"
    fun encode(maps:List<Base>)=maps.joinToString(","){it.name}
    fun decode(text:String?)=text?.split(",").orEmpty().let{names->ALL.filter{it.name in names}}.ifEmpty{null}
}
