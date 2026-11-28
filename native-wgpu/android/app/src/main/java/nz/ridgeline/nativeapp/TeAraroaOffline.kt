package nz.ridgeline.nativeapp

/** A Te Araroa offline download: the map along chosen sections, as a painted
 * region (PaintedArea cells). A band [DETAIL_HALF_METERS] either side of each
 * section's line (and the bypasses beside them) at the chosen detail, and a wider
 * band [OVERVIEW_HALF_METERS] at overview detail around it, for the towns, roads
 * and side trips near the trail. Pure Kotlin, unit tested. */
internal object TeAraroaOffline {
    const val DETAIL_HALF_METERS=1_000.0
    const val OVERVIEW_HALF_METERS=4_000.0
    /** The sections chosen and the bypasses (alternatives) alongside them. */
    fun withBypasses(d:TeAraroa,sections:List<TeAraroa.Section>):List<TeAraroa.Section>{
        val mains=sections.filter{!it.alternative}
        val beside=d.options.filter{o->mains.any{s->minOf(o.to,s.to)-maxOf(o.from,s.from)>.3}}
        return (sections+beside).distinctBy{it.slug}
    }
    /** Cells to download: overview band first, the detail band over it. */
    fun cells(d:TeAraroa,sections:List<TeAraroa.Section>,detail:Int):Map<Int,Int>{
        val area=PaintedArea()
        val lines=sections.flatMap{d.lines(it)}.filter{it.size>=2}
        for(l in lines)area.corridor(l,OVERVIEW_HALF_METERS,0)
        for(l in lines)area.corridor(l,DETAIL_HALF_METERS,detail.coerceIn(1,PaintedArea.DETAILS.size-1))
        return area.snapshot()
    }
    /** Walking order [from] a section: it and the next [count]-1 main sections. */
    fun following(d:TeAraroa,from:TeAraroa.Section,count:Int,nobo:Boolean):List<TeAraroa.Section>{
        val order=d.walking(d.mains.sortedBy{it.from},nobo)
        val start=order.indexOfFirst{it.slug==from.slug}
        if(start<0)return listOf(from)
        return order.subList(start,minOf(order.size,start+count))
    }
    fun island(d:TeAraroa,island:String)=d.mains.filter{it.island.equals(island,true)}.sortedBy{it.from}
    /** The main sections from [first] to [last] inclusive, in walking order (either may come first). */
    fun range(d:TeAraroa,first:TeAraroa.Section,last:TeAraroa.Section,nobo:Boolean):List<TeAraroa.Section>{
        val order=d.walking(d.mains.sortedBy{it.from},nobo)
        val a=order.indexOfFirst{it.slug==first.slug};val b=order.indexOfFirst{it.slug==last.slug}
        if(a<0||b<0)return listOf(first,last).distinctBy{it.slug}
        return order.subList(minOf(a,b),maxOf(a,b)+1)
    }
    /** Tiles one download of [mains] (with their bypasses) at [detail] would hold. */
    fun tiles(d:TeAraroa,mains:List<TeAraroa.Section>,detail:Int)=PaintedArea.tilesOf(cells(d,withBypasses(d,mains),detail)).size
    /** [mains] (in order) split into consecutive parts that each fit one download
     * ([limit] tiles): a whole island at maximum detail is several downloads, one
     * after another, instead of "too large". A section that alone is over the limit
     * is a part of its own (its download refuses it; the caller says so). */
    fun parts(d:TeAraroa,mains:List<TeAraroa.Section>,detail:Int,limit:Int):List<List<TeAraroa.Section>>{
        if(mains.isEmpty())return emptyList()
        if(tiles(d,mains,detail)<=limit)return listOf(mains)
        val out=ArrayList<List<TeAraroa.Section>>();var group=ArrayList<TeAraroa.Section>()
        for(s in mains){
            val trial=group+s
            if(group.isNotEmpty()&&tiles(d,trial,detail)>limit){out.add(group);group=arrayListOf(s)}else group=ArrayList(trial)
        }
        if(group.isNotEmpty())out.add(group)
        return out
    }
}
