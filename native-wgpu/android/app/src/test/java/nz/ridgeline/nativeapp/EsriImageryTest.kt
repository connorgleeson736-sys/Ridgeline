package nz.ridgeline.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Test

class EsriImageryTest {
    private val tile="https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/16/300/700"
    @Test fun keyedOnlyForImageryWithAKey() {
        assertEquals("https://ibasemaps-api.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/16/300/700?token=AAPTk-1_x.y",EsriImagery.network(tile,"AAPTk-1_x.y"))
        assertEquals(tile,EsriImagery.network(tile,""))
        for(u in listOf("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/2/3.webp?api=k","https://services1.arcgis.com/x/ArcGIS/rest/services/DOC/FeatureServer/0/query"))
            assertEquals(u,EsriImagery.network(u,"k"))
    }
    @Test fun refererOnlyWhenKeyed() {
        assertEquals(true,EsriImagery.keyed(tile,"k"));assertEquals(false,EsriImagery.keyed(tile,""))
        assertEquals(false,EsriImagery.keyed("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/2/3.webp","k"))
    }
    @Test fun rejections() {
        for(s in listOf(401,403,498,499))assertEquals(true,EsriImagery.rejection(s,"image/jpeg"))
        assertEquals(true,EsriImagery.rejection(200,"application/json;charset=UTF-8"))
        assertEquals(false,EsriImagery.rejection(200,"image/jpeg"));assertEquals(false,EsriImagery.rejection(404,"text/html"))
    }
    @Test fun cleansStrayCharacters() { assertEquals("AAPTk-1_x.y",EsriImagery.clean(" AAPTk-1_x.y\n\"")) }
}
