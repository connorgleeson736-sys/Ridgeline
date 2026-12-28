package nz.ridgeline.nativeapp

import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

class OfflinePrefetchTest {
 private class Server(private val answerMs:Long=20):TileBackend{
  val timer=Executors.newScheduledThreadPool(2);val requests=ConcurrentHashMap<String,Int>();val active=AtomicInteger();val maximum=AtomicInteger()
  @Volatile var failing:String?=null
  override fun local(key:ResourceKey):TileBody?=null
  override fun network(key:ResourceKey,done:(Result<TileBody>)->Unit):()->Unit{
   requests.merge(key.url,1,Int::plus);val running=active.incrementAndGet();maximum.updateAndGet{maxOf(it,running)}
   val task=timer.schedule({active.decrementAndGet();done(if(key.url==failing)Result.failure(java.io.IOException("no signal"))else Result.success(TileBody(key.url.toByteArray(),200,Long.MAX_VALUE)))},answerMs,TimeUnit.MILLISECONDS)
   return{if(task.cancel(false))active.decrementAndGet()}
  }
 }
 private fun tiles(n:Int)=List(n){i->List(3){ResourceKey("https://fixture.invalid/tile/$i/source/$it",false)}}
 private fun take(window:OfflinePrefetch,tiles:List<List<ResourceKey>>){
  for(i in tiles.indices){val lease=window.advance(i,tiles.size){tiles[it]}
   for(key in tiles[i])assertArrayEquals(key.url.toByteArray(),lease.acquire(key).get(2,TimeUnit.SECONDS).bytes)}
 }
 @Test fun aDownloadHasItsOwnTransfersAndFetchesEachFileOnce(){
  val server=Server();val transport=TileTransport(server,0);val window=OfflinePrefetch(transport)
  try{
   transport.region(true);val all=tiles(40);take(window,all)
   assertEquals(120,server.requests.size);assertTrue(server.requests.values.all{it==1})
   assertEquals(DownloadLimits.REGION,server.maximum.get())
   window.close();assertEquals(0L,transport.stats()["backgroundActive"])
   try{window.advance(0,all.size){all[it]};fail("Canceled download window cannot restart")}catch(_:PreparationAborted){}
  }finally{window.close();transport.close();server.timer.shutdownNow()}
 }
 @Test fun withNoDownloadBackgroundWorkKeepsToItsOwnLimit(){
  val server=Server();val transport=TileTransport(server,0);val window=OfflinePrefetch(transport)
  try{take(window,tiles(5));assertEquals(DownloadLimits.DEFAULT.background,server.maximum.get())}
  finally{window.close();transport.close();server.timer.shutdownNow()}
 }
 @Test fun theMapGoesFirst(){
  val server=Server(60);val transport=TileTransport(server,0);val window=OfflinePrefetch(transport)
  try{
   transport.region(true);transport.movement(true);val all=tiles(40);window.advance(0,all.size){all[it]};Thread.sleep(30)
   assertEquals(DownloadLimits.REGION_MOVING,server.maximum.get())
   // The map's own tiles start at once beside a full download.
   val map=transport.consumer(0);val key=ResourceKey("https://fixture.invalid/map",false)
   map.acquire(key);Thread.sleep(30);assertEquals(1,server.requests[key.url]);map.close()
  }finally{window.close();transport.close();server.timer.shutdownNow()}
 }
 @Test fun aFailedFileIsAskedForAgainAfterAReset(){
  val server=Server();val transport=TileTransport(server,0);val window=OfflinePrefetch(transport);val all=tiles(3)
  try{
   transport.region(true);server.failing=all[0][0].url
   try{take(window,all);fail("The failure must show")}catch(_:ExecutionException){}
   server.failing=null;window.reset();take(window,all)
  }finally{window.close();transport.close();server.timer.shutdownNow()}
 }
 @Test fun paceIsQuickAtFirstThenSpreadOverTheMinute(){
  assertTrue(DownloadPace.allows(999,0));assertFalse(DownloadPace.allows(1000,0))
  assertTrue(DownloadPace.allows(3499,30_000));assertFalse(DownloadPace.allows(3500,30_000))
  assertFalse(DownloadPace.allows(DownloadPace.PER_MINUTE.toLong(),90_000))
  // Ten simulated minutes, ready to ask 200 times a second: never over the limit in any minute,
  // never still for more than a few seconds, and close to the limit overall.
  val starts=java.util.ArrayDeque<Long>();var total=0;var last=0L;var still=0L
  for(now in 0L until 600_000L step 5){
   while(starts.isNotEmpty()&&now-starts.first>60_000)starts.removeFirst()
   if(DownloadPace.allows(starts.size.toLong(),if(starts.isEmpty())0 else now-starts.first)){still=maxOf(still,now-last);last=now;starts.addLast(now);total++}
   assertTrue(starts.size<=DownloadPace.PER_MINUTE)
  }
  println("pace: $total in ten minutes, longest wait $still ms");assertTrue(total>=57000);assertTrue(still<5000)
 }
}
