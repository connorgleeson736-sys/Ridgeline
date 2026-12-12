package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

/** Label candidates when a tilted view's tiles hold more names than the renderer
 * takes (TopographyStyle.candidates): the names near the camera must survive the
 * cut at every rotation, not only when the distant tiles happen to be sparse. */
class LabelCandidatesTest {
    private val pose=CameraPose(longitude=171.56,latitude=-42.94,zoom=12.0,bearing=0f,pitch=70f)
    private val cx=(pose.longitude+180)/360;private val cy=CameraMath.mercatorY(pose.latitude)
    /** One screen (1080 px at 2.75 px per dp) in Mercator units at the pose's zoom. */
    private val screen=1080/2.75/(512.0*Math.pow(2.0,pose.zoom))
    private fun label(key:String,dx:Double,dy:Double,priority:Double=30.0)=
        TopographyStyle.Label(VectorTile.Point(cx+dx*screen,cy+dy*screen),key,12f,0,priority,key=key)
    private fun candidates(labels:List<TopographyStyle.Label>,bearing:Float=0f)=
        TopographyStyle.candidates(labels,pose.copy(bearing=bearing),1080,2340,2.75)

    @Test fun nearNamesSurviveManyDistantOnes(){
        // 20 names on screen, 600 equally important ones 4-8 screens away (towards a
        // tilted view's horizon) whose keys sort first: the old cut kept only those.
        val near=(0 until 20).map{label("z-near-$it",(it%5-2)*.2,(it/5-2)*.2)}
        val far=(0 until 600).map{label("a-far-$it",4+(it%30)*.13,-4-(it/30)*.2)}
        val chosen=candidates(far+near)
        assertEquals(TopographyStyle.MAX_CANDIDATES,chosen.size)
        assertTrue("every name near the camera is a candidate",chosen.containsAll(near))
    }

    @Test fun moreImportantNamesStillComeFirstWithinReach(){
        // Within reach, importance decides; distance only breaks ties.
        val important=(0 until 300).map{label("p-$it",1.5+(it%20)*.02,(it/20)*.05,priority=10.0)}
        val minor=(0 until 400).map{label("q-$it",(it%20)*.02,(it/20)*.05,priority=50.0)}
        val chosen=candidates(minor+important).toSet()
        assertTrue(chosen.containsAll(important))
        assertEquals(TopographyStyle.MAX_CANDIDATES-important.size,chosen.count{it in minor})
    }

    @Test fun sameCandidatesAtEveryBearing(){
        val labels=(0 until 900).map{val a=it*.37;val r=.2+(it%60)*.1;label("n-$it",r*Math.cos(a),r*Math.sin(a),priority=(it%3)*10.0)}
        val north=candidates(labels,0f)
        for(bearing in listOf(37f,90f,-135f,180f,271f))assertEquals("bearing $bearing",north,candidates(labels,bearing))
    }

    @Test fun underTheLimitNothingChanges(){
        // Fewer names than the limit: all of them, in the fixed (priority, key) order.
        val labels=(0 until 50).map{label("k-${49-it}",it*.5,0.0,priority=(it%4).toDouble())}
        val chosen=candidates(labels+labels.take(5))
        assertEquals(labels.sortedWith(compareBy<TopographyStyle.Label>{it.priority}.thenBy{it.key}),chosen)
    }

    @Test fun keptInFixedOrderForTheAtlas(){
        val labels=(0 until 700).map{label("m-$it",(it%40)*.15,(it/40)*.15,priority=(it%5).toDouble())}
        val chosen=candidates(labels)
        assertEquals(chosen.sortedWith(compareBy<TopographyStyle.Label>{it.priority}.thenBy{it.key}),chosen)
    }
}
