package nz.ridgeline.nativeapp

import org.junit.Assert.*
import org.junit.Test

class PdfPageTest {
    @Test fun writesAValidSinglePageWithJpegImagesAsTheyAre(){
        val jpeg=byteArrayOf(0xff.toByte(),0xd8.toByte(),1,2,3,0xff.toByte(),0xd9.toByte())
        val page=PdfPage(595,842)
        page.save();page.clipRect(0.0,0.0,595.0,842.0);page.rotate(-12.5,297.5,421.0)
        page.image(PdfPage.Image(3,2){jpeg},0.0,0.0,595.0,842.0);page.restore()
        page.fill(0xffffff,.88);page.circle(50.0,50.0,10.0);page.fillPath()
        page.text("MN 23° E (x)",7.0,0x185cc4,true,100.0,100.0,0)
        val out=java.io.ByteArrayOutputStream();page.writeTo(out)
        val bytes=out.toByteArray();val text=String(bytes,Charsets.ISO_8859_1)
        assertTrue(text.startsWith("%PDF-1.4"))
        assertTrue(text.contains("/Filter /DCTDecode"));assertTrue(text.contains("/MediaBox [0 0 595 842]"))
        // The JPEG is embedded byte for byte.
        assertTrue(text.contains(String(jpeg,Charsets.ISO_8859_1)))
        // Text: WinAnsi degree sign, escaped brackets.
        assertTrue(text.contains("(MN 23\u00b0 E \\(x\\)) Tj"))
        // Every cross-reference offset points at its object.
        val xref=text.substringAfterLast("startxref\n").substringBefore("\n").toInt()
        assertTrue(text.startsWith("xref",xref))
        val entries=text.substring(xref).lines().drop(3).takeWhile{it.endsWith(" n ")}
        assertEquals(8,entries.size)
        entries.forEachIndexed{i,e->assertTrue(e,text.startsWith("${i+1} 0 obj",e.substring(0,10).toInt()))}
        assertTrue(text.trimEnd().endsWith("%%EOF"))
    }
    @Test fun numbersAndWidths(){
        assertEquals("0",PdfPage.n(-0.00001));assertEquals("1.5",PdfPage.n(1.5));assertEquals("-2",PdfPage.n(-2.0))
        assertEquals(10*.722,PdfPage.textWidth("N",10.0,true),1e-9)
        assertEquals(PdfPage.textWidth("5 km",9.0,true),9*(556+278+556+889)/1000.0,1e-9)
    }
}
