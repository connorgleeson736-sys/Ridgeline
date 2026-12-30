package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

/** The ring round the hut whose page is open. */
class HutRingTest{
    private fun world(lon:Double,lat:Double)=VectorTile.Point((lon+180)/360,CameraMath.mercatorY(lat))
    private val page=world(170.0639,-43.7208)
    @Test fun theRingGoesRoundTheHutTheMapDraws(){
        val drawn=world(170.0645,-43.7210) // about 50 m away
        assertEquals(drawn,TopographyStyle.ringPlace(page,listOf(world(170.09,-43.70),drawn)))
        assertEquals(page,TopographyStyle.ringPlace(page,listOf(world(170.0670,-43.7208)))) // 250 m: another hut
        assertEquals(page,TopographyStyle.ringPlace(page,emptyList()))
    }
    @Test fun onlyThatHutsNameMovesClear(){
        fun name(p:VectorTile.Point,layer:String)=TopographyStyle.Label(p,"Hut",11f,0,1.0,key="$layer:Hut:${p.x}",gap=TopographyStyle.HUT_NAME_GAP)
        val far=world(170.09,-43.70)
        assertEquals(listOf(TopographyStyle.HUT_RING_GAP,TopographyStyle.HUT_NAME_GAP,TopographyStyle.HUT_NAME_GAP),
            TopographyStyle.clearOfRing(listOf(name(page,TopographyStyle.HUT_LABELS),name(far,TopographyStyle.HUT_LABELS),name(page,"nz-peaks")),page).map{it.gap})
    }
}
