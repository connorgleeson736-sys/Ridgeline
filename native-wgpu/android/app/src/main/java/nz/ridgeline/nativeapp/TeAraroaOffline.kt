package nz.ridgeline.nativeapp

/** A Te Araroa offline download: the map along chosen sections, as a painted
 * region (PaintedArea cells). A band [DETAIL_HALF_METERS] either side of each
 * section's line (and the bypasses beside them) at the chosen detail, and a wider
 * band [OVERVIEW_HALF_METERS] at the coarsest detail around it, for the towns, roads
 * and side trips near the trail. Pure Kotlin, unit tested. */
internal object TeAraroaOffline {
    /** The details offered along the trail: without Maximum, at which one long leg is over 100,000 tiles. */
    val CHOICES=PaintedArea.CHOICES.filter{PaintedArea.DETAILS[it]<=17}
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
    /** A stretch of the trail between food stops (TeAraroa.carries), southbound km
     * [start] to [end]; carries of a day or two are joined with the next, so each is
     * a worthwhile download. Never crosses from one island to the other. */
    class Leg(val from:String,val to:String,val start:Double,val end:Double,val days:Pair<Double,Double>,val island:String,val sections:List<TeAraroa.Section>){
        val length get()=end-start
        val key get()="$island:${start.toInt()}-${end.toInt()}"
    }
    /** Carries of at most this many days (the longer estimate) join the next. */
    const val SHORT_LEG_DAYS=2.0
    /** The trail as legs between food stops, southbound, from Cape Reinga to Bluff. */
    fun legs(d:TeAraroa):List<Leg>{
        // The islands' own ends too (the North Island's at Wellington, the South Island's from
        // Ship Cove): no leg crosses Cook Strait, and none spans the ferry.
        val niEnd=d.mains.filter{it.island.equals("NI",true)}.maxOfOrNull{it.to}
        val siStart=d.mains.filter{it.island.equals("SI",true)}.minOfOrNull{it.from}
        val ends=ArrayList<Pair<Double,String>>();ends+=0.0 to "Cape Reinga"
        fun add(km:Double,name:String){if(km-ends.last().first>=.5&&d.total-km>=.5)ends+=km to name}
        for(s in d.stops.filter{it.onTrail}.sortedBy{it.km}){
            if(niEnd!=null&&siStart!=null&&s.km>niEnd-.5&&ends.last().first<niEnd-.5){add(niEnd,"Wellington");add(siStart,"Ship Cove")}
            if(niEnd!=null&&siStart!=null&&s.km>niEnd-.5&&s.km<siStart+.5)continue
            add(s.km,s.name)}
        ends+=d.total to "Bluff"
        fun island(a:Double,b:Double):String{val m=(a+b)/2
            return (d.mains.firstOrNull{m>=it.from&&m<=it.to}?:d.mains.minByOrNull{minOf(kotlin.math.abs(it.from-m),kotlin.math.abs(it.to-m))})?.island?.uppercase()?:"NI"}
        fun leg(a:Pair<Double,String>,b:Pair<Double,String>,isl:String)=Leg(a.second,b.second,a.first,b.first,d.days(a.first,b.first),isl,
            d.mains.filter{minOf(b.first,it.to)-maxOf(a.first,it.from)>.3}.sortedBy{it.from})
        val out=ArrayList<Leg>()
        var start=ends[0];var startIsland=island(ends[0].first,ends[1].first)
        for(i in 1 until ends.size){
            val end=ends[i];val next=ends.getOrNull(i+1)
            if(niEnd!=null&&siStart!=null&&start.first>=niEnd-.5&&end.first<=siStart+.5&&siStart-niEnd>.5){start=end;next?.let{startIsland=island(end.first,it.first)};continue}
            val current=leg(start,end,startIsland)
            val nextIsland=next?.let{island(end.first,it.first)}
            // Long enough, the last one, or the next stretch is on the other island: a leg ends here.
            if(current.days.second>SHORT_LEG_DAYS||next==null||nextIsland!=startIsland){
                out+=current;start=end;if(nextIsland!=null)startIsland=nextIsland}
        }
        // A short last stretch of an island joins the one before it.
        val merged=ArrayList<Leg>()
        for(l in out){val prev=merged.lastOrNull()
            if(prev!=null&&prev.island==l.island&&l.days.second<=SHORT_LEG_DAYS)merged[merged.size-1]=leg(prev.start to prev.from,l.end to l.to,prev.island)else merged+=l}
        // The South Island's trail starts at Ship Cove (its km follow straight on from Wellington's).
        val first=merged.indexOfFirst{it.island=="SI"}
        if(first>=0&&merged[first].from!="Ship Cove")merged[first]=merged[first].let{Leg("Ship Cove",it.to,it.start,it.end,it.days,it.island,it.sections)}
        return merged
    }
    /** The trail line along [leg] (the parts of its sections between its ends). */
    fun legLine(d:TeAraroa,leg:Leg):List<Coordinate>{
        val out=ArrayList<Coordinate>()
        for(s in leg.sections){val line=d.line(s);if(line.size<2||s.to<=s.from)continue
            val f0=((maxOf(leg.start,s.from)-s.from)/(s.to-s.from)).coerceIn(0.0,1.0);val f1=((minOf(leg.end,s.to)-s.from)/(s.to-s.from)).coerceIn(0.0,1.0)
            if(f1>f0)out+=slice(line,f0,f1)}
        return out
    }
    /** The part of [line] from fraction [f0] to [f1] of its length. */
    fun slice(line:List<Coordinate>,f0:Double,f1:Double):List<Coordinate>{
        val cum=DoubleArray(line.size)
        for(i in 1 until line.size){val a=line[i-1];val b=line[i];val k=kotlin.math.cos(Math.toRadians((a.latitude+b.latitude)/2))
            cum[i]=cum[i-1]+kotlin.math.hypot((b.longitude-a.longitude)*k,b.latitude-a.latitude)}
        val total=cum.last();if(total<=0)return line
        fun at(t:Double):Coordinate{val target=t*total;var i=1;while(i<line.size-1&&cum[i]<target)i++
            val span=cum[i]-cum[i-1];val f=if(span>0)(target-cum[i-1])/span else 0.0;val a=line[i-1];val b=line[i]
            return Coordinate(a.longitude+(b.longitude-a.longitude)*f,a.latitude+(b.latitude-a.latitude)*f)}
        val inner=line.indices.filter{cum[it]>f0*total&&cum[it]<f1*total}.map{line[it]}
        return listOf(at(f0))+inner+listOf(at(f1))
    }
    /** The bypasses (options) beside [legs]. */
    fun legBypasses(d:TeAraroa,legs:List<Leg>)=d.options.filter{o->legs.any{l->minOf(o.to,l.end)-maxOf(o.from,l.start)>.3}}
    /** Cells to download along [legs]: overview band first, the detail band over it. */
    fun legCells(d:TeAraroa,legs:List<Leg>,detail:Int):Map<Int,Int>{
        val area=PaintedArea()
        val lines=legs.map{legLine(d,it)}.filter{it.size>=2}+legBypasses(d,legs).flatMap{d.lines(it)}.filter{it.size>=2}
        for(l in lines)area.corridor(l,OVERVIEW_HALF_METERS,0)
        for(l in lines)area.corridor(l,DETAIL_HALF_METERS,detail.coerceIn(1,PaintedArea.DETAILS.size-1))
        return area.snapshot()
    }
    fun legTiles(d:TeAraroa,legs:List<Leg>,detail:Int)=PaintedArea.tilesOf(legCells(d,legs,detail)).size
    /** [legs] (in order) split into consecutive parts that each fit one download. */
    fun legParts(d:TeAraroa,legs:List<Leg>,detail:Int,limit:Int):List<List<Leg>>{
        if(legs.isEmpty())return emptyList()
        if(legTiles(d,legs,detail)<=limit)return listOf(legs)
        val out=ArrayList<List<Leg>>();var group=ArrayList<Leg>()
        for(l in legs){val trial=group+l
            if(group.isNotEmpty()&&legTiles(d,trial,detail)>limit){out.add(group);group=arrayListOf(l)}else group=ArrayList(trial)}
        if(group.isNotEmpty())out.add(group)
        return out
    }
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
