package nz.ridgeline.nativeapp

import kotlin.math.*

/** Walks that share a path, drawn once along it. DOC keeps a line per walk, so a Great
 * Walk, its sections and the circuits through it lie over one another (about 28% of all of
 * them); drawn dashed, each filled the others' gaps and the track looked solid. The
 * website's shared-lines.js. */
internal object SharedLines{
    /** Metres: within [NEAR] of a line already drawn is the same path, until [LEAVE] from it. */
    private const val NEAR=30.0;private const val LEAVE=45.0;private const val STEP=25.0
    /** A shorter shared stretch (a crossing) stays; a shorter stretch between two shared ones goes. */
    private const val MIN_CUT=150.0;private const val MIN_KEEP=60.0
    /** Grid cells of about 55 m in New Zealand. */
    private const val CELLS=524288.0

    private class Sample(val x:Double,val y:Double,val d:Double,val point:VectorTile.Point,val vertex:Boolean){var shared=false}

    /** The stretches of [lines]' paths to draw, each path first cut to the tile by [clip].
     * The longest walk keeps a shared path. */
    fun drawnOnce(lines:List<DocWalks.Line>,clip:(List<VectorTile.Point>)->List<List<VectorTile.Point>>):List<List<VectorTile.Point>>{
        val grid=HashMap<Long,ArrayList<Sample>>();val out=ArrayList<List<VectorTile.Point>>()
        fun key(x:Int,y:Int)=(x.toLong() shl 32) or y.toLong()
        for(line in lines.sortedWith(compareByDescending<DocWalks.Line>{it.meters}.thenBy{it.guid}))for(whole in line.paths)for(path in clip(whole)){
            if(path.size<2)continue
            val unit=DocWalks.worldMeters(1.0,path[0].y);val samples=sample(path,unit);val n=ceil(LEAVE*unit*CELLS).toInt()
            var on=false
            for(p in samples){
                val cx=floor(p.x*CELLS).toInt();val cy=floor(p.y*CELLS).toInt();var best=Double.MAX_VALUE
                for(i in cx-n..cx+n)for(j in cy-n..cy+n)grid[key(i,j)]?.let{for(q in it)best=min(best,hypot(q.x-p.x,q.y-p.y))}
                on=best/unit<=(if(on)LEAVE else NEAR);p.shared=on
            }
            out+=cut(path,samples)
            for(p in samples)if(!p.shared)grid.getOrPut(key(floor(p.x*CELLS).toInt(),floor(p.y*CELLS).toInt())){ArrayList()}.add(p)
        }
        return out
    }
    /** Points every [STEP] metres or less along [path], its own among them. */
    private fun sample(path:List<VectorTile.Point>,unit:Double):List<Sample>{
        val out=ArrayList<Sample>();var d=0.0
        for((i,p) in path.withIndex()){
            if(i>0){
                val a=path[i-1];val m=hypot(p.x-a.x,p.y-a.y)/unit;val n=ceil(m/STEP).toInt()
                for(k in 1 until n){val t=k.toDouble()/n;val q=VectorTile.Point(a.x+(p.x-a.x)*t,a.y+(p.y-a.y)*t);out+=Sample(q.x,q.y,d+m*t,q,false)}
                d+=m
            }
            out+=Sample(p.x,p.y,d,p,true)
        }
        return out
    }
    private class Run(val from:Int,var to:Int,val shared:Boolean)
    private fun runs(samples:List<Sample>):List<Run>{
        val out=ArrayList<Run>()
        for((i,p) in samples.withIndex()){val last=out.lastOrNull();if(last!=null&&last.shared==p.shared)last.to=i else out+=Run(i,i,p.shared)}
        return out
    }
    /** [path] without its shared stretches (itself when it has none). */
    private fun cut(path:List<VectorTile.Point>,samples:List<Sample>):List<List<VectorTile.Point>>{
        fun flip(shared:Boolean,shorter:Double){
            val all=runs(samples);if(all.size<2)return
            for(r in all)if(r.shared==shared&&samples[r.to].d-samples[r.from].d<shorter)for(i in r.from..r.to)samples[i].shared=!shared
        }
        flip(true,MIN_CUT);flip(false,MIN_KEEP)
        val all=runs(samples)
        if(all.size==1)return if(all[0].shared)emptyList()else listOf(path)
        return all.filter{!it.shared}.map{r->
            // One point into the shared stretch on each side, so the lines meet.
            val from=max(0,r.from-1);val to=min(samples.lastIndex,r.to+1)
            (from..to).filter{it==from||it==to||samples[it].vertex}.map{samples[it].point}
        }.filter{it.size>1}
    }
}
