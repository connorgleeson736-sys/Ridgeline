package nz.ridgeline.nativeapp

/** Network transfers only; cache reads, decoding and uploads have separate caps. */
data class DownloadLimits(val moving:Int=15,val stationary:Int=20,val background:Int=2) {
    enum class Mode{MOVING,STATIONARY,BACKGROUND}
    fun normalized()=DownloadLimits(moving.coerceIn(1,MAX),stationary.coerceIn(1,MAX),background.coerceIn(1,MAX))
    fun value(mode:Mode)=when(mode){Mode.MOVING->moving;Mode.STATIONARY->stationary;Mode.BACKGROUND->background}
    fun with(mode:Mode,value:Int)=when(mode){Mode.MOVING->copy(moving=value);Mode.STATIONARY->copy(stationary=value);Mode.BACKGROUND->copy(background=value)}.normalized()
    companion object {
        const val MAX=50
        // Transport owns live admission. Both HTTP dispatchers accommodate the
        // largest permitted foreground + background setting without a second cap.
        const val HTTP_CAPACITY=MAX*2
        val DEFAULT=DownloadLimits()
        /** An offline download's files at once: it used to share [background]'s two, so nearly all
         * of its time went on waiting for answers. Fewer while the map moves, which goes first. */
        const val REGION=16
        const val REGION_MOVING=4
    }
}

/** How fast an offline download may ask for files. LINZ's standard keys allow 1,000 requests a
 * minute, for everything the app asks for: [PER_MINUTE] leaves the map room. A small download
 * goes at full speed ([BURST]); after that the rest of the minute's requests are spread over
 * it, so a large one keeps moving instead of stopping for half of every minute. */
internal object DownloadPace {
    const val PER_MINUTE=800
    const val BURST=300
    /** Whether another may start: [recent] started in the last minute, the first [ageMs] ago. */
    fun allows(recent:Long,ageMs:Long)=recent<BURST+(PER_MINUTE-BURST)*ageMs.coerceIn(0,60_000)/60_000
}
