package nz.ridgeline.nativeapp

/** Asks for the files of a download's next tiles side by side, while each tile's own steps take
 * them in order. As many tiles ahead as make [FILES] files, so one slow answer holds nothing
 * up. Foreground priorities still own HTTP admission.
 * Reuse the lease when consuming bytes, including with a zero RAM-cache budget. */
internal class OfflinePrefetch(private val transport:TileTransport,private val files:Int=FILES,private val tiles:Int=TILES):AutoCloseable {
    private class Ahead(val lease:TileTransport.Consumer,val files:Int)
    private val ahead=HashMap<Int,Ahead>()
    private var closed=false
    /** The lease of tile [index] of [count], with those after it asked for. [inputs]: a tile's
     * files, asked once per tile (after a [reset], again). */
    @Synchronized fun advance(index:Int,count:Int,inputs:(Int)->List<ResourceKey>):TileTransport.Consumer {
        if(closed)throw PreparationAborted()
        require(index in 0 until count)
        for(key in ahead.keys.filter{it<index||it>=index+tiles})ahead.remove(key)?.lease?.release(true)
        var asked=0;var at=index
        while(at<count&&at<index+tiles&&(at==index||asked<files)){
            // Nearer tiles first: a later tile's priority number is higher.
            val priority=1000+(at-index)*10
            val row=ahead.getOrPut(at){val keys=inputs(at).distinct();val lease=transport.consumer(priority,true)
                for(key in keys)lease.acquire(key)
                Ahead(lease,keys.size)}
            row.lease.promote(priority,true);asked+=row.files;at++
        }
        return ahead.getValue(index).lease
    }
    /** Lets go of every request, so the next [advance] asks again: a lease keeps the answer it
     * got, a failure included, and a retry through it could only fail the same way. */
    @Synchronized fun reset(){for(row in ahead.values)row.lease.release(true);ahead.clear()}
    @Synchronized override fun close(){if(closed)return;closed=true;reset()}
    companion object{
        /** Files asked for ahead: over twice [DownloadLimits.REGION]. */
        const val FILES=40
        const val TILES=32
    }
}
