package nz.ridgeline.nativeapp
import org.junit.Assert.*
import org.junit.Test
class CachedFallbackTest {
    @Test fun zoomJumpFindsClosestPreparedAncestorWithoutPreparingAnything(){
        val p=GpuUploadQueue.Id(12,3983,2600)
        val c=GpuUploadQueue.Id(16,p.x*16+3,p.y*16+5)
        val near=GpuUploadQueue.Id(14,c.x/4,c.y/4)
        val cache=mapOf(p to "coarse",near to "near")
        assertEquals(near to "near",CachedFallback.nearest(c){cache[it]})
        assertEquals(p to "coarse",CachedFallback.nearest(c){if(it==p)"coarse"else null})
        assertNull(CachedFallback.nearest(c){if(it==c)"exact, not an ancestor"else null})
        assertNull(CachedFallback.nearest(GpuUploadQueue.Id(0,0,0)){"not reached"})
    }
    // A region saved to zoom 17 (Maximum), viewed where the map wants zoom 19.
    private val leaf=GpuUploadQueue.Id(19,505_000,328_000)
    private fun up(id:GpuUploadQueue.Id,levels:Int)=GpuUploadQueue.Id(id.z-levels,id.x shr levels,id.y shr levels)
    @Test fun theBackdropCountedAsCoverageSoSavedDetailWasNeverAskedFor(){
        // The bug: with the zoom 10 backdrop resident, the leaf's own parent (zoom 18,
        // a planned fallback) counts as covered (ancestors allowed) and is skipped; offline
        // nothing finer than zoom 10 was drawn. A stand-in is checked sharp instead.
        val backdrop=up(leaf,9)
        assertTrue(ResidentCoverage.complete(up(leaf,1),setOf(backdrop),allowAncestors=true))
        assertFalse(ResidentCoverage.complete(up(leaf,2),setOf(backdrop),allowAncestors=false))
    }
    @Test fun standInIsTheNearestSavedAncestor(){
        val saved17=up(leaf,2)
        assertEquals(saved17,CachedFallback.standIn(leaf){it==saved17||it==up(leaf,6)})
        // Nothing saved: one level up (a later failure climbs again).
        assertEquals(up(leaf,1),CachedFallback.standIn(leaf){false})
        assertNull(CachedFallback.standIn(GpuUploadQueue.Id(0,0,0)){true})
    }
    @Test fun standInsLastWhileATileUnderThemIsWanted(){
        val s=up(leaf,2);val elsewhere=GpuUploadQueue.Id(17,1,1)
        val standIns=mapOf(s to 3,elsewhere to 5)
        val kept=CachedFallback.neededStandIns(standIns,listOf(leaf,s),{it},{_,_->true})
        assertEquals(mapOf(s to 3),kept)
        assertTrue(CachedFallback.neededStandIns(standIns,listOf(s),{it},{_,_->true}).isEmpty())
    }
}
