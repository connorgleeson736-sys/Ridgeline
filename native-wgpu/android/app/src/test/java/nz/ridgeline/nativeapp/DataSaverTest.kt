package nz.ridgeline.nativeapp
import org.junit.Assert.*
import org.junit.Test
class DataSaverTest{
    @Test fun savesOnlyOnMeteredConnections(){
        assertTrue(DataSaver.saving(true,false,true));assertTrue(DataSaver.saving(false,true,true))
        assertFalse(DataSaver.saving(true,true,false));assertFalse(DataSaver.saving(false,false,true))
    }
    @Test fun largeDownloadsAskOnMobileData(){
        assertTrue(DataSaver.holds(true,null,300.0));assertFalse(DataSaver.holds(true,null,10.0));assertFalse(DataSaver.holds(false,null,300.0))
        assertFalse(DataSaver.holds(true,DataSaver.Choice.NOW,300.0))
        assertTrue(DataSaver.holds(true,DataSaver.Choice.WIFI,1.0));assertFalse(DataSaver.holds(false,DataSaver.Choice.WIFI,300.0))
    }
    @Test fun onlyTilesAreUsedPastTheirDate(){
        assertTrue(DataSaver.tile("https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/1/1/1.webp?api=x"))
        assertFalse(DataSaver.tile("https://www.doc.govt.nz/api/alerts/guid/x"));assertFalse(DataSaver.tile("https://api.open-meteo.com/v1/forecast"))
    }
}
