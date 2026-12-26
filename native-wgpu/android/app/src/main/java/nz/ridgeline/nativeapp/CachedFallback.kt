package nz.ridgeline.nativeapp

internal object CachedFallback {
    /** The coarser tile to draw where [target] cannot be had (offline, or finer than a saved
     * region holds): the nearest ancestor [saved] says is on the phone, else the parent (one
     * level up; the next failure climbs again). Null at zoom 0. */
    fun standIn(target:GpuUploadQueue.Id,saved:(GpuUploadQueue.Id)->Boolean):GpuUploadQueue.Id? {
        if(target.z<=0)return null
        val parent=GpuUploadQueue.Id(target.z-1,target.x/2,target.y/2)
        var id=parent
        while(true){if(saved(id))return id;if(id.z==0)return parent;id=GpuUploadQueue.Id(id.z-1,id.x/2,id.y/2)}
    }
    /** [standIns] still needed: each kept while a [wanted] tile lies under it. */
    fun <K> neededStandIns(standIns:Map<K,Int>,wanted:Collection<K>,id:(K)->GpuUploadQueue.Id,sameKind:(K,K)->Boolean):Map<K,Int> =
        standIns.filter{(s,_)->val a=id(s);wanted.any{w->sameKind(s,w)&&id(w).let{b->b.z>a.z&&a.contains(b)}}}
    /** Walk keys, not cached payloads: at most 22 lookups, no I/O or preparation. */
    fun <T:Any> nearest(target:GpuUploadQueue.Id,lookup:(GpuUploadQueue.Id)->T?):Pair<GpuUploadQueue.Id,T>? {
        var id=target
        while(id.z>0){
            id=GpuUploadQueue.Id(id.z-1,id.x/2,id.y/2)
            lookup(id)?.let{return id to it}
        }
        return null
    }
}
