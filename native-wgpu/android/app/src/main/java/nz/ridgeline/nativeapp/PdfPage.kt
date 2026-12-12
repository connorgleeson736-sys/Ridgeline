package nz.ridgeline.nativeapp

import java.io.OutputStream
import kotlin.math.*

/** One PDF page, written directly: JPEG images embedded as they are (DCTDecode),
 * simple shapes and Helvetica text. Android's PdfDocument stores every image
 * losslessly, which made a 400 dpi map hundreds of megabytes; JPEG keeps it to
 * a few. Coordinates are points from the top left, y down (as a Canvas). */
internal class PdfPage(val width:Int,val height:Int){
    /** An image: its size in pixels and its file bytes, read when written. A JPEG file, or
     * when [lossless] RGB rows each led by PNG's "Up" filter byte, deflated (zlib): NZ Topo's
     * lines and small print stay exact. */
    class Image(val pixelWidth:Int,val pixelHeight:Int,val lossless:Boolean=false,val bytes:()->ByteArray)
    private val content=StringBuilder()
    private val images=ArrayList<Image>()
    private val states=LinkedHashMap<String,String>()
    init{op("1 0 0 -1 0 $height cm")} // y down from the top left

    private fun op(s:String){content.append(s).append('\n')}
    fun save()=op("q")
    fun restore()=op("Q")
    fun concat(a:Double,b:Double,c:Double,d:Double,e:Double,f:Double)=op("${n(a)} ${n(b)} ${n(c)} ${n(d)} ${n(e)} ${n(f)} cm")
    fun translate(x:Double,y:Double)=concat(1.0,0.0,0.0,1.0,x,y)
    fun scale(x:Double,y:Double)=concat(x,0.0,0.0,y,0.0,0.0)
    /** Clockwise by [degrees] on the page (as Canvas.rotate), about ([px], [py]). */
    fun rotate(degrees:Double,px:Double=0.0,py:Double=0.0){
        val r=Math.toRadians(degrees);val c=cos(r);val s=sin(r)
        translate(px,py);concat(c,s,-s,c,0.0,0.0);translate(-px,-py)
    }
    fun clipRect(x:Double,y:Double,w:Double,h:Double)=op("${n(x)} ${n(y)} ${n(w)} ${n(h)} re W n")
    fun fill(rgb:Int,alpha:Double=1.0){op("${colour(rgb)} rg");op("/${state("ca",alpha)} gs")}
    fun stroke(rgb:Int,width:Double,alpha:Double=1.0){op("${colour(rgb)} RG");op("${n(width)} w");op("/${state("CA",alpha)} gs")}
    fun moveTo(x:Double,y:Double)=op("${n(x)} ${n(y)} m")
    fun lineTo(x:Double,y:Double)=op("${n(x)} ${n(y)} l")
    fun curveTo(x1:Double,y1:Double,x2:Double,y2:Double,x:Double,y:Double)=op("${n(x1)} ${n(y1)} ${n(x2)} ${n(y2)} ${n(x)} ${n(y)} c")
    fun close()=op("h")
    fun fillPath()=op("f")
    fun strokePath()=op("S")
    fun rect(x:Double,y:Double,w:Double,h:Double)=op("${n(x)} ${n(y)} ${n(w)} ${n(h)} re")
    fun circle(cx:Double,cy:Double,r:Double){
        val k=r*.5523
        moveTo(cx+r,cy);curveTo(cx+r,cy+k,cx+k,cy+r,cx,cy+r);curveTo(cx-k,cy+r,cx-r,cy+k,cx-r,cy)
        curveTo(cx-r,cy-k,cx-k,cy-r,cx,cy-r);curveTo(cx+k,cy-r,cx+r,cy-k,cx+r,cy);close()
    }
    fun roundRect(l:Double,t:Double,r:Double,b:Double,radius:Double){
        val k=radius*.5523
        moveTo(l+radius,t);lineTo(r-radius,t);curveTo(r-radius+k,t,r,t+radius-k,r,t+radius)
        lineTo(r,b-radius);curveTo(r,b-radius+k,r-radius+k,b,r-radius,b)
        lineTo(l+radius,b);curveTo(l+radius-k,b,l,b-radius+k,l,b-radius)
        lineTo(l,t+radius);curveTo(l,t+radius-k,l+radius-k,t,l+radius,t);close()
    }
    /** [image] stretched over the rectangle, upright. */
    fun image(image:Image,x:Double,y:Double,w:Double,h:Double){
        images+=image
        save();concat(w,0.0,0.0,-h,x,y+h);op("/Im${images.size-1} Do");restore()
    }
    /** Text with its baseline at [y]; [align] -1 left, 0 centre, 1 right of [x]. */
    fun text(s:String,size:Double,rgb:Int,bold:Boolean,x:Double,y:Double,align:Int){
        val left=x-textWidth(s,size,bold)*(align+1)/2
        save();fill(rgb)
        op("BT /${if(bold)"F2" else "F1"} ${n(size)} Tf 1 0 0 -1 ${n(left)} ${n(y)} Tm (${escape(s)}) Tj ET")
        restore()
    }

    /** The finished file. */
    fun writeTo(out:OutputStream){
        var offset=0L;val offsets=ArrayList<Long>()
        fun raw(b:ByteArray){out.write(b);offset+=b.size}
        fun str(s:String)=raw(s.toByteArray(Charsets.ISO_8859_1))
        fun obj(body:String){offsets+=offset;str("${offsets.size} 0 obj\n$body\nendobj\n")}
        str("%PDF-1.4\n");raw(byteArrayOf('%'.code.toByte(),0xe2.toByte(),0xe3.toByte(),0xcf.toByte(),0xd3.toByte(),'\n'.code.toByte()))
        val first=8 // images follow the seven fixed objects
        val xobjects=images.indices.joinToString(" "){"/Im$it ${first+it} 0 R"}
        val gs=states.entries.joinToString(" "){"/${it.value} << /Type /ExtGState ${it.key} >>"}
        obj("<< /Type /Catalog /Pages 2 0 R >>")
        obj("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        obj("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $width $height] /Contents 6 0 R /Resources << /Font << /F1 4 0 R /F2 5 0 R >> /ExtGState << $gs >> /XObject << $xobjects >> >> >>")
        obj("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        obj("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
        val stream=content.toString().toByteArray(Charsets.ISO_8859_1)
        offsets+=offset;str("6 0 obj\n<< /Length ${stream.size} >>\nstream\n");raw(stream);str("\nendstream\nendobj\n")
        obj("<< /Producer (Razorback Maps) >>")
        for((i,image)in images.withIndex()){
            val bytes=image.bytes()
            offsets+=offset
            str("${first+i} 0 obj\n<< /Type /XObject /Subtype /Image /Width ${image.pixelWidth} /Height ${image.pixelHeight} /ColorSpace /DeviceRGB /BitsPerComponent 8 ${if(image.lossless)"/Filter /FlateDecode /DecodeParms << /Predictor 12 /Colors 3 /BitsPerComponent 8 /Columns ${image.pixelWidth} >>" else "/Filter /DCTDecode"} /Interpolate true /Length ${bytes.size} >>\nstream\n")
            raw(bytes);str("\nendstream\nendobj\n")
        }
        val xref=offset
        str("xref\n0 ${offsets.size+1}\n0000000000 65535 f \n")
        for(o in offsets)str(String.format(java.util.Locale.ROOT,"%010d 00000 n \n",o))
        str("trailer\n<< /Size ${offsets.size+1} /Root 1 0 R /Info 7 0 R >>\nstartxref\n$xref\n%%EOF\n")
        out.flush()
    }

    private fun state(key:String,alpha:Double):String{val k="/$key ${n(alpha.coerceIn(0.0,1.0))}";return states.getOrPut(k){"G${states.size}"}}
    private fun colour(rgb:Int)="${n((rgb shr 16 and 255)/255.0)} ${n((rgb shr 8 and 255)/255.0)} ${n((rgb and 255)/255.0)}"
    companion object{
        fun n(v:Double):String{
            if(!v.isFinite())return "0"
            val s=String.format(java.util.Locale.ROOT,"%.4f",v).trimEnd('0').trimEnd('.')
            return if(s=="-0"||s.isEmpty())"0" else s
        }
        /** WinAnsi bytes for [s] in a PDF string: ( ) \ escaped; others outside it become "?". */
        fun escape(s:String)=buildString{
            for(ch in s)when{
                ch=='('||ch==')'||ch=='\\'->append('\\').append(ch)
                ch.code in 32..126||ch.code in 160..255->append(ch)
                else->append('?')
            }
        }
        // Helvetica and Helvetica-Bold advance widths (1/1000 em) for alignment.
        private const val CHARS=" .0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz°·"
        private val REGULAR=intArrayOf(278,278,556,556,556,556,556,556,556,556,556,556,
            667,667,722,722,667,611,778,722,278,500,667,556,833,722,778,667,778,722,667,611,722,667,944,667,667,611,
            556,556,500,556,556,278,556,556,222,222,500,222,833,556,556,556,556,333,500,278,556,500,722,500,500,500,400,278)
        private val BOLD=intArrayOf(278,278,556,556,556,556,556,556,556,556,556,556,
            722,722,722,722,667,611,778,722,278,556,722,611,833,722,778,667,778,722,667,611,722,667,944,667,667,611,
            556,611,556,611,556,333,611,611,278,278,556,278,889,611,611,611,611,389,556,333,611,556,778,556,556,500,400,278)
        fun textWidth(s:String,size:Double,bold:Boolean):Double{
            val widths=if(bold)BOLD else REGULAR
            return s.sumOf{c->CHARS.indexOf(c).let{if(it>=0)widths[it]else 556}}*size/1000
        }
    }
}
