package nz.ridgeline.nativeapp

/** Esri World Imagery with the ArcGIS Location Platform key (ESRI_API_KEY, compiled in).
 * The app keeps the public address everywhere (saved regions, caches, coverage, gap
 * imagery); only the request itself goes to the keyed host. Without a key: the public
 * address, as before. */
internal object EsriImagery {
    const val PUBLIC="https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/"
    const val KEYED="https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/"
    const val KEYED_ORIGIN="https://ibasemaps-api.arcgis.com/"
    /** Only a key's own characters: a stray newline or quote from the build would make every tile fail. */
    fun clean(key:String)=key.filter{(it.isLetterOrDigit()&&it.code<128)||it=='-'||it=='_'||it=='.'}
    val key=clean(BuildConfig.ESRI_API_KEY)
    /** Sent with keyed requests: the key's allowed referrer in ArcGIS, so a copied key
     * does not work on another website (a browser sends that site's own address). */
    const val REFERER="https://razorbackmaps.co.nz/"
    fun keyed(url:String,key:String=this.key)=key.isNotEmpty()&&url.startsWith(PUBLIC)
    /** The address to request for [url]: keyed when it is a World Imagery tile and a key is set. */
    fun network(url:String,key:String=this.key):String=
        if(!keyed(url,key))url else KEYED+url.substring(PUBLIC.length)+"?token="+key
    /** [url]'s request: its network address, with [REFERER] when keyed. */
    fun request(url:String):okhttp3.Request.Builder=okhttp3.Request.Builder().url(network(url)).apply{if(keyed(url))header("Referer",REFERER)}
}
