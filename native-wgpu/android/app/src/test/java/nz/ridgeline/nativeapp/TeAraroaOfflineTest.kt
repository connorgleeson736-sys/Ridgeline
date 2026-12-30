package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test
import java.io.File

/** Te Araroa offline downloads: the corridor along chosen sections, and saved alerts. */
class TeAraroaOfflineTest {
    private val assets=File(System.getProperty("ridgeline.assets")?:"src/main/assets","te-araroa")
    private val d=TeAraroa.parse(File(assets,"te-araroa.json").readText())
    @Test fun aSectionsCorridorIsDetailedNearTheTrailAndOverviewAroundIt(){
        val s=d.bySlug.getValue("cape-reinga-to-ahipara")
        val cells=TeAraroaOffline.cells(d,listOf(s),2)
        assertTrue(cells.values.any{it==2});assertTrue(cells.values.any{it==0})
        // Every point of the line is in a detailed cell.
        val line=d.line(s)
        for(p in line.filterIndexed{i,_->i%20==0}){
            val x=Math.floor((p.longitude+180)/360*PaintedArea.GRID).toInt();val y=Math.floor(CameraMath.mercatorY(p.latitude)*PaintedArea.GRID).toInt()
            assertEquals(2,cells[PaintedArea.key(x,y)])
        }
        // The overview band is wider than the detailed one (4 km against 1 km each side).
        assertTrue(cells.values.count{it==0}>cells.values.count{it==2})
    }
    @Test fun bypassesBesideTheChosenSectionsComeToo(){
        val opt=d.options.first();val main=d.mains.first{s->minOf(opt.to,s.to)-maxOf(opt.from,s.from)>.3}
        assertTrue(TeAraroaOffline.withBypasses(d,listOf(main)).any{it.slug==opt.slug})
        // Walking order: the next five from a section, southbound and northbound.
        val second=d.mains.sortedBy{it.from}[1]
        assertEquals(5,TeAraroaOffline.following(d,second,5,false).size)
        assertEquals(second.slug,TeAraroaOffline.following(d,second,5,true).first().slug)
        assertTrue(TeAraroaOffline.following(d,second,5,true).size<=2)
    }
    @Test fun anIslandFitsOneDownloadAtOverview(){
        for(island in listOf("NI","SI")){
            val sections=TeAraroaOffline.withBypasses(d,TeAraroaOffline.island(d,island))
            val tiles=PaintedArea.tilesOf(TeAraroaOffline.cells(d,sections,1)).size
            println("Te Araroa $island at zoom 14: $tiles tiles, ${sections.size} sections and bypasses")
            assertTrue("$island: $tiles tiles",tiles<=TileLoader.MAX_PAINTED_TILES)
        }
        val whole=PaintedArea.tilesOf(TeAraroaOffline.cells(d,TeAraroaOffline.withBypasses(d,d.mains),1)).size
        println("Te Araroa whole trail at zoom 14: $whole tiles")
    }
    @Test fun trustSectionDataIsKeptAsItsAlertsOnly(){
        val full="""{"data":{"track":{"points":[1,2,3]},"alerts":[{"title":"Shut","status":"Closure","fromKm":"5","toKm":null,"description":"<p>Bridge out</p>"}]}}"""
        val kept=TeAraroa.Alert.trustAlertsOnly(full)!!
        assertFalse(kept.contains("points"))
        assertEquals(TeAraroa.Alert.parseTrust(full).map{it.title},TeAraroa.Alert.parseTrust(kept).map{it.title})
        assertTrue(TeAraroa.Alert.parseTrust(TeAraroa.Alert.trustAlertsOnly("""{"data":{}}""")!!).isEmpty())
    }
    @Test fun liveDataIsSavedWithItsDate(){
        val dir=kotlin.io.path.createTempDirectory().toFile()
        val s=LiveSnapshots(dir)
        assertNull(s.load("https://example.org/a"))
        s.save("https://example.org/a","[1]");s.save("https://example.org/b","[2]")
        assertEquals("[1]",s.load("https://example.org/a")!!.first);assertEquals("[2]",s.load("https://example.org/b")!!.first)
        assertTrue(System.currentTimeMillis()-s.load("https://example.org/a")!!.second<60_000)
        dir.deleteRecursively()
    }
    @Test fun fromOneSectionToAnotherInWalkingOrder(){
        val order=d.mains.sortedBy{it.from}
        val a=order[3];val b=order[7]
        assertEquals(order.subList(3,8).map{it.slug},TeAraroaOffline.range(d,a,b,false).map{it.slug})
        // Chosen the other way round, the same stretch.
        assertEquals(order.subList(3,8).map{it.slug}.toSet(),TeAraroaOffline.range(d,b,a,false).map{it.slug}.toSet())
        assertEquals(listOf(a.slug),TeAraroaOffline.range(d,a,a,true).map{it.slug})
    }
    @Test fun anIslandAtMaximumDetailIsSplitIntoPartsThatEachFit(){
        val limit=TileLoader.MAX_PAINTED_TILES
        for(island in listOf("NI","SI")){
            val mains=TeAraroaOffline.island(d,island)
            val parts=TeAraroaOffline.parts(d,mains,4,limit)
            println("Te Araroa $island at maximum detail: ${parts.size} parts, ${parts.map{TeAraroaOffline.tiles(d,it,4)}} tiles")
            assertTrue("$island needs more than one part",parts.size>1)
            // Every section once, in order, and each part within one download.
            assertEquals(mains.map{it.slug},parts.flatten().map{it.slug})
            for(part in parts)assertTrue(TeAraroaOffline.tiles(d,part,4)<=limit)
        }
        // Small enough: one part, as before.
        val few=TeAraroaOffline.island(d,"SI").take(2)
        assertEquals(1,TeAraroaOffline.parts(d,few,4,limit).size)
    }
    @Test fun theTrailAsLegsBetweenFoodStops(){
        val legs=TeAraroaOffline.legs(d);assertEquals(listOf(1,3,4),TeAraroaOffline.CHOICES)
        for(l in legs)println("${l.island} ${l.from} → ${l.to}: ${l.length.toInt()} km, ${"%.1f".format(l.days.first)}–${"%.1f".format(l.days.second)} days, ${l.sections.size} sections")
        // The whole trail, in order, without gaps, Cape Reinga to Bluff.
        assertEquals(0.0,legs.first().start,.001);assertEquals(d.total,legs.last().end,.001)
        // Each leg starts where the one before ends (but for the ferry across Cook Strait).
        for(i in 1 until legs.size)if(legs[i].island==legs[i-1].island)assertEquals(legs[i-1].end,legs[i].start,.001)
        assertEquals("Wellington",legs.last{it.island=="NI"}.to);assertEquals("Ship Cove",legs.first{it.island=="SI"}.from)
        // North Island legs, then South Island legs; none crosses between them.
        assertEquals(legs.map{it.island},legs.map{it.island}.sorted())
        // Carries of a day or two are joined (only an island's single short stretch may stay short).
        val short=legs.filter{it.days.second<=TeAraroaOffline.SHORT_LEG_DAYS}
        assertTrue("short legs: ${short.map{it.from+" → "+it.to}}",short.size<=2)
        println("Largest leg at maximum detail: ${legs.maxOf{TeAraroaOffline.legTiles(d,listOf(it),4)}} tiles")
        // Each leg fits one download even at maximum detail, and its line follows the trail.
        for(l in legs){assertTrue(TeAraroaOffline.legTiles(d,listOf(l),4)<=TileLoader.MAX_PAINTED_TILES);assertTrue(TeAraroaOffline.legLine(d,l).size>=2)}
        // An island at maximum detail: parts of whole legs, each within one download.
        val si=legs.filter{it.island=="SI"}
        val parts=TeAraroaOffline.legParts(d,si,4,TileLoader.MAX_PAINTED_TILES)
        assertTrue(parts.size>1);assertEquals(si.map{it.key},parts.flatten().map{it.key})
        for(p in parts)assertTrue(TeAraroaOffline.legTiles(d,p,4)<=TileLoader.MAX_PAINTED_TILES)
    }
}

