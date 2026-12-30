package nz.ridgeline.nativeapp

/** Saving mobile data (Map layers > Advanced): what is held back on a metered connection
 * (mobile data, a phone's hotspot). The map in view keeps its full detail. */
internal object DataSaver{
    /** A download with at least this much to fetch asks before it uses mobile data (MB). */
    const val ASK_MIB=25.0
    /** Tiles kept on the phone are used this long past their date without asking for newer ones. */
    const val STALE_DAYS=60
    /** The answer to "download now, or wait for Wi-Fi?". */
    enum class Choice{NOW,WIFI}
    /** [on]: the app's switch; [system]: the phone's own Data Saver. */
    fun saving(on:Boolean,system:Boolean,metered:Boolean)=metered&&(on||system)
    /** Whether a download with [leftMib] to go waits: until it is answered, or for Wi-Fi. */
    fun holds(metered:Boolean,choice:Choice?,leftMib:Double)=metered&&when(choice){Choice.NOW->false;Choice.WIFI->true;null->leftMib>=ASK_MIB}
    /** Map tiles only: the weather, avalanche danger and DOC's pages are always asked for anew. */
    fun tile(url:String)=TILES.any{url.startsWith(it)}
    private val TILES=listOf("https://basemaps.linz.govt.nz/v1/tiles/","https://services.arcgisonline.com/","https://ibasemaps-api.arcgis.com/")
}
