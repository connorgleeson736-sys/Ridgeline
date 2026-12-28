package nz.ridgeline.nativeapp

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/** Explicit offline downloads are durable and separate from the evictable HTTP cache. */
class OfflineStore(context:Context,name:String="offline-v1.sqlite"):SQLiteOpenHelper(context.applicationContext,name,null,2){
    /** [overlays]: NZ Topo and mapped overlays were included (regions saved before
     * 0.1.34 did not record it; they used the default, included). */
    data class Metadata(val bounds:TileLoader.Bounds,val zoom:Int,val basemap:String,val overlays:Boolean=true,
        /** Painted cells ([PaintedArea.encode]); null for a rectangular region. */
        val cells:String?=null,
        /** More imagery saved with it (base names: the region holds several maps). */
        val also:List<String> = emptyList(),
        /** NZ Topo saved with an aerial or satellite map (null: as [overlays], older regions). */
        val topo:Boolean?=null,
        /** When it was saved (or its edit made), ms since 1970; null for regions saved before dates were kept. */
        val saved:Long?=null,
        /** The cells painted along a track or route ([PaintedArea.encode]), so an edit still knows the line. */
        val line:String?=null,
        /** The saved region this one is an edit of: it takes that one's place once complete
         * (kept so a stopped edit, resumed later, still replaces it). */
        val replaces:String?=null)
    data class Region(val id:String,val name:String,val status:String,val bytes:Long,val resources:Int,val metadata:Metadata?=null)
    private fun encode(meta:Metadata)=org.json.JSONObject().put("west",meta.bounds.west).put("south",meta.bounds.south).put("east",meta.bounds.east).put("north",meta.bounds.north).put("zoom",meta.zoom).put("basemap",meta.basemap).put("overlays",meta.overlays).apply{if(meta.cells!=null)put("cells",meta.cells);if(meta.also.isNotEmpty())put("also",org.json.JSONArray(meta.also));if(meta.topo!=null)put("topo",meta.topo);if(meta.saved!=null)put("saved",meta.saved);if(meta.line!=null)put("line",meta.line);if(meta.replaces!=null)put("replaces",meta.replaces)}.toString()
    private fun decode(text:String?):Metadata?=runCatching{val j=org.json.JSONObject(text?:return null);val bounds=TileLoader.Bounds(j.getDouble("west"),j.getDouble("south"),j.getDouble("east"),j.getDouble("north"));require(bounds.west>=165&&bounds.east<=180&&bounds.south>=-49&&bounds.north<=-33&&bounds.west<bounds.east&&bounds.south<bounds.north);Metadata(bounds,j.getInt("zoom").coerceIn(8,19),j.optString("basemap","LINZ"),j.optBoolean("overlays",true),j.optString("cells","").ifEmpty{null},
        j.optJSONArray("also")?.let{a->(0 until a.length()).map{a.getString(it)}}.orEmpty(),if(j.has("topo"))j.getBoolean("topo")else null,if(j.has("saved"))j.getLong("saved")else null,j.optString("line","").ifEmpty{null},j.optString("replaces","").ifEmpty{null})}.getOrNull()
    private companion object{
        /** A deleted region's status until its files are erased ([sweep]). */
        const val DELETED="Deleted"
        /** Files erased in one transaction. */
        const val SWEEP=100
    }
    private val resourceState=AtomicInteger(-1)
    private val readHandle=PublishedReadHandle(this,{readableDatabase},{!it.isReadOnly})
    init{setWriteAheadLoggingEnabled(true)}
    private fun hasResources():Boolean {
        val known=resourceState.get()
        if(known>=0)return known==1 // WAL readers must not take the writer's application monitor.
        val found=readHandle.get().rawQuery("SELECT 1 FROM resources LIMIT 1",null).use{if(it.moveToFirst())1 else 0}
        // Never overwrite a writer's committed availability with an older WAL snapshot.
        resourceState.compareAndSet(-1,found)
        return resourceState.get()==1
    }
    override fun onCreate(db:SQLiteDatabase){
        db.execSQL("CREATE TABLE regions(id TEXT PRIMARY KEY,name TEXT NOT NULL,status TEXT NOT NULL,metadata TEXT)")
        db.execSQL("CREATE TABLE resources(key TEXT PRIMARY KEY,body BLOB NOT NULL)")
        db.execSQL("CREATE TABLE membership(region TEXT NOT NULL,key TEXT NOT NULL,PRIMARY KEY(region,key))")
        db.execSQL("CREATE INDEX membership_key ON membership(key)")
    }
    override fun onUpgrade(db:SQLiteDatabase,old:Int,new:Int){check(old==1&&new==2){"Unsupported offline schema"};db.execSQL("ALTER TABLE regions ADD COLUMN metadata TEXT")}
    /** A stored file's key: its address without the API key ([storedUrl]). */
    private fun key(url:String):String=digest(storedUrl(url))
    private fun digest(url:String):String {
        val digest=MessageDigest.getInstance("SHA-256").digest(url.toByteArray());val hex="0123456789abcdef"
        return buildString(64){for(byte in digest){val n=byte.toInt() and 255;append(hex[n ushr 4]);append(hex[n and 15])}}
    }
    // A download the app was closed during: interrupted, keeping how far it got ("Downloading · 41%").
    override fun onOpen(db:SQLiteDatabase){super.onOpen(db);if(!db.isReadOnly)db.execSQL("UPDATE regions SET status='Partial · interrupted'||substr(status,12) WHERE status LIKE 'Downloading%'")}

    fun read(url:String):ByteArray?{
        if(resourceState.get()==0||!hasResources())return null
        fun find(k:String)=readHandle.get().query("resources",arrayOf("body"),"key=?",arrayOf(k),null,null,null).use{if(it.moveToFirst())it.getBlob(0)else null}
        // Files saved before keys left out the API key were keyed by the whole address.
        return find(key(url))?:if(storedUrl(url)!=url)find(digest(url))else null
    }
    @Synchronized fun begin(name:String,metadata:Metadata?=null):String {
        val id=UUID.randomUUID().toString();val db=writableDatabase;readHandle.publish(db);db.insertOrThrow("regions",null,ContentValues().apply{put("id",id);put("name",name);put("status","Downloading");if(metadata!=null)put("metadata",encode(metadata))});return id
    }
    @Synchronized fun keep(region:String,url:String,body:ByteArray){
        val key=key(url);val db=writableDatabase;readHandle.publish(db);db.beginTransaction()
        try{
            db.insertWithOnConflict("resources",null,ContentValues().apply{put("key",key);put("body",body)},SQLiteDatabase.CONFLICT_IGNORE)
            db.insertWithOnConflict("membership",null,ContentValues().apply{put("region",region);put("key",key)},SQLiteDatabase.CONFLICT_IGNORE)
            db.setTransactionSuccessful()
        }finally{db.endTransaction()}
        resourceState.set(1) // Publish only after the durable transaction has committed.
    }
    /** Several downloaded files in one transaction (far fewer commits on slow storage). */
    @Synchronized fun keepAll(region:String,rows:List<Pair<String,ByteArray>>){
        if(rows.isEmpty())return
        val db=writableDatabase;readHandle.publish(db);db.beginTransaction()
        try{
            for((url,body)in rows){val key=key(url)
                db.insertWithOnConflict("resources",null,ContentValues().apply{put("key",key);put("body",body)},SQLiteDatabase.CONFLICT_IGNORE)
                db.insertWithOnConflict("membership",null,ContentValues().apply{put("region",region);put("key",key)},SQLiteDatabase.CONFLICT_IGNORE)}
            db.setTransactionSuccessful()
        }finally{db.endTransaction()}
        resourceState.set(1)
    }
    /** Stored keys of [urls] (as [read] finds them). */
    fun keysOf(urls:Collection<String>)=urls.map{key(it)}
    /** Which of [keys] are already stored (in any region). */
    fun existing(keys:Collection<String>):Set<String>{
        if(keys.isEmpty()||resourceState.get()==0||!hasResources())return emptySet()
        val out=HashSet<String>()
        for(chunk in keys.distinct().chunked(400)){
            readHandle.get().rawQuery("SELECT key FROM resources WHERE key IN (${chunk.joinToString(","){"?"}})",chunk.toTypedArray()).use{while(it.moveToNext())out+=it.getString(0)}}
        return out
    }
    /** Stored files (by key) joining [region] without being written again. */
    @Synchronized fun join(region:String,keys:Collection<String>){
        if(keys.isEmpty())return
        val db=writableDatabase;db.beginTransaction()
        try{for(k in keys)db.insertWithOnConflict("membership",null,ContentValues().apply{put("region",region);put("key",k)},SQLiteDatabase.CONFLICT_IGNORE);db.setTransactionSuccessful()}
        finally{db.endTransaction()}
    }
    @Synchronized fun rename(id:String,name:String){writableDatabase.update("regions",ContentValues().apply{put("name",name)},"id=?",arrayOf(id))}
    /** Continue an existing region in place (its stored files are reused). */
    @Synchronized fun reopen(id:String):String{status(id,"Downloading");return id}
    /** The region's metadata, changed by [edit]. */
    @Synchronized fun updateMetadata(id:String,edit:(Metadata)->Metadata){
        val meta=metadataOf(id)?:return
        writableDatabase.update("regions",ContentValues().apply{put("metadata",encode(edit(meta)))},"id=?",arrayOf(id))
    }
    @Synchronized fun status(id:String,status:String){writableDatabase.update("regions",ContentValues().apply{put("status",status)},"id=? AND status<>?",arrayOf(id,DELETED))}
    fun metadataOf(id:String):Metadata? = decode(readHandle.get().rawQuery("SELECT metadata FROM regions WHERE id=? AND status<>?",arrayOf(id,DELETED)).use{if(it.moveToFirst())it.getString(0)else null})
    /** Saved regions' metadata only (no size sums over every stored tile). */
    fun metadata():List<Metadata> = readHandle.get().rawQuery("SELECT metadata FROM regions WHERE status<>?",arrayOf(DELETED)).use{c->buildList{while(c.moveToNext())decode(c.getString(0))?.let{add(it)}}}
    fun regions():List<Region> = readHandle.get().rawQuery("SELECT r.id,r.name,r.status,COALESCE(SUM(length(b.body)),0),COUNT(m.key),r.metadata FROM regions r LEFT JOIN membership m ON m.region=r.id LEFT JOIN resources b ON b.key=m.key WHERE r.status<>? GROUP BY r.id ORDER BY r.rowid DESC",arrayOf(DELETED)).use{c->buildList{while(c.moveToNext())add(Region(c.getString(0),c.getString(1),c.getString(2),c.getLong(3),c.getInt(4),decode(c.getString(5))))}}
    /** An edited region [new] takes the place of [old]: map files only [old] used go; its
     * text files (a Te Araroa download's huts, DOC pages: JSON or HTML, which an edit does
     * not fetch again) move to [new]. Images and vector tiles are binary, never text. */
    @Synchronized fun replace(old:String,new:String){
        val db=writableDatabase;db.beginTransaction()
        try{
            // The edit was itself deleted while it downloaded: the region it was of stays.
            if(!db.rawQuery("SELECT 1 FROM regions WHERE id=? AND status<>?",arrayOf(new,DELETED)).use{it.moveToFirst()})return
            db.execSQL("INSERT OR IGNORE INTO membership(region,key) SELECT ?,m.key FROM membership m JOIN resources r ON r.key=m.key WHERE m.region=? AND hex(substr(r.body,1,1)) IN ('7B','5B','3C','20','09','0A','0D','EF')",arrayOf(new,old))
            db.delete("membership","region=?",arrayOf(old));db.delete("regions","id=?",arrayOf(old))
            db.execSQL("DELETE FROM resources WHERE NOT EXISTS(SELECT 1 FROM membership m WHERE m.key=resources.key)")
            db.setTransactionSuccessful()
        }finally{db.endTransaction()}
    }
    /** Deletes a region at once: only its row is marked, and it is listed and drawn no more.
     * Its files go in [sweep], as erasing thousands takes a while. */
    @Synchronized fun delete(id:String){writableDatabase.update("regions",ContentValues().apply{put("status",DELETED)},"id=?",arrayOf(id))}
    /** Erases deleted regions' files that no other region uses, a few at a time so that the map
     * can still read and write; what an app closed part way leaves goes next time. Never
     * alongside a download, which counts on the files it finds staying (TileLoader.downloadJobs). */
    fun sweep(){
        val ids=readHandle.get().rawQuery("SELECT id FROM regions WHERE status=?",arrayOf(DELETED)).use{c->buildList{while(c.moveToNext())add(c.getString(0))}}
        for(id in ids)while(sweepSome(id)){}
    }
    @Synchronized private fun sweepSome(id:String):Boolean{
        val db=writableDatabase;db.beginTransaction()
        try{
            val keys=db.rawQuery("SELECT key FROM membership WHERE region=? LIMIT $SWEEP",arrayOf(id)).use{c->buildList{while(c.moveToNext())add(c.getString(0))}}
            for(k in keys){
                db.delete("membership","region=? AND key=?",arrayOf(id,k))
                db.delete("resources","key=? AND NOT EXISTS(SELECT 1 FROM membership m WHERE m.key=resources.key)",arrayOf(k))
            }
            if(keys.isEmpty())db.delete("regions","id=? AND status=?",arrayOf(id,DELETED))
            db.setTransactionSuccessful();return keys.isNotEmpty()
        }finally{db.endTransaction()}
    }
    @Synchronized override fun close(){readHandle.clear();super.close()}
}
/** A file's address as stored offline: without its API key (LINZ's "api=" parameter),
 * so a new key (a rotated or build-time LINZ_API_KEY) still finds the regions saved
 * with an earlier one. Downloads were keyed by the whole address, key included, and
 * all went missing offline when the app's key changed. */
internal fun storedUrl(url:String):String=url.replace(Regex("([?&])api=[^&#]*&?"),"$1").trimEnd('?','&')
