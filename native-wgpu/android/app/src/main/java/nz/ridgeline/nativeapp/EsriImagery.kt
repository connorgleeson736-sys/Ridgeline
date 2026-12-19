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
    /** Set once Esri refuses the key (expired, revoked or restricted): the rest of this run
     * uses the public address, so an old install never loses the imagery when its key ends. */
    @Volatile var refused=false;private set
    val active get()=if(refused)"" else key
    /** Esri's refusal of a key: an auth status, or an error document where a tile was expected. */
    fun rejection(status:Int,contentType:String?)=status==401||status==403||status==498||status==499||
        (status in 200..299&&contentType?.contains("json",ignoreCase=true)==true)
    fun refuse(){if(!refused){refused=true;android.util.Log.w("Razorback","Esri refused the key: World Imagery uses the public address for this run")}}
    /** Sent with keyed requests: the key's allowed referrer in ArcGIS, so a copied key
     * does not work on another website (a browser sends that site's own address). */
    const val REFERER="https://razorbackmaps.co.nz/"
    fun keyed(url:String,key:String=active)=key.isNotEmpty()&&url.startsWith(PUBLIC)
    /** The address to request for [url]: keyed when it is a World Imagery tile and a key is set. */
    fun network(url:String,key:String=active):String=
        if(!keyed(url,key))url else KEYED+url.substring(PUBLIC.length)+"?token="+key
    /** Capture mode (debuggable builds, CaptureMode's noesri): World Imagery is not fetched, so
     * filmed footage shows LINZ imagery only. */
    @Volatile var blocked=false
    /** [url]'s request: its network address, with [REFERER] when keyed. */
    fun request(url:String):okhttp3.Request.Builder=if(blocked&&url.startsWith(PUBLIC))okhttp3.Request.Builder().url("http://127.0.0.1:9/esri-blocked")
        else okhttp3.Request.Builder().url(network(url)).apply{if(keyed(url))header("Referer",REFERER)}
}
