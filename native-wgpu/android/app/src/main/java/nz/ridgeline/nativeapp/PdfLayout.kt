package nz.ridgeline.nativeapp

import kotlin.math.*

/** One printable page: the framed map fills the page, oriented as it was on
 * screen (rotated maps print rotated). On the map: a north arrow, a scale bar,
 * an optional magnetic grid and the required source credit. No other text. */
internal object PdfLayout {
    /** Page size in points for a paper name, portrait or landscape. */
    fun pageSize(paper:String,landscape:Boolean):Pair<Int,Int>{
        val (w,h)=(RegionFrame.PAPER[paper]?:RegionFrame.PAPER.getValue("A4")).let{(it.first*72/25.4).roundToInt() to (it.second*72/25.4).roundToInt()}
        return if(landscape)h to w else w to h
    }
    /** A 1, 2 or 5 × 10ⁿ distance (km) that fits in [maxKm]. */
    fun scaleKm(maxKm:Double):Double{
        if(maxKm<=0||!maxKm.isFinite())return 0.0
        val p=10.0.pow(floor(log10(maxKm)));val d=maxKm/p
        return p*when{d>=5->5.0;d>=2->2.0;else->1.0}
    }
    fun attribution(base:MapSettings.Base)=when(base){
        MapSettings.Base.SATELLITE->"Esri World Imagery"
        else->"LINZ · CC BY 4.0"
    }
    /** The framed area as printed: centre (Mercator), width (Mercator units
     * along the frame), bearing (degrees, as the map was turned) and its width
     * in metres. [map] covers [plan]'s north-up box around it. */
    data class Frame(val cx:Double,val cy:Double,val width:Double,val height:Double,val bearing:Double,val widthMeters:Double)
    /** Writes the page to [out]: the map from [pieces] (JPEG files of [plan]'s map) under
     * the frame, then the north arrow, scale bar, optional magnetic grid and credit. */
    fun write(out:java.io.OutputStream,pieces:List<PrintMap.Piece>,plan:PrintMap.Plan,frame:Frame,paper:String,landscape:Boolean,credit:String,declination:Double?){
        val (w,h)=pageSize(paper,landscape);val wd=w.toDouble();val hd=h.toDouble()
        val page=PdfPage(w,h)
        val ink=0x233d34;val blue=0x185cc4;val paperColour=0xf2f0e8
        // Map: Mercator -> page about the frame centre, turned like the screen.
        // A paper frame has the page's shape; a custom one is fitted whole.
        val s=min(wd/frame.width,hd/frame.height)
        page.save();page.clipRect(0.0,0.0,wd,hd)
        page.fill(paperColour);page.rect(0.0,0.0,wd,hd);page.fillPath()
        page.save()
        page.translate(wd/2,hd/2);page.rotate(-frame.bearing);page.translate((plan.x0-frame.cx)*s,(plan.y0-frame.cy)*s)
        page.scale((plan.x1-plan.x0)/plan.width*s,(plan.y1-plan.y0)/plan.height*s)
        for(p in pieces){val c=p.chunk;page.image(PdfPage.Image(c.width,c.height,p.lossless){p.file.readBytes()},c.left.toDouble(),c.top.toDouble(),c.width.toDouble(),c.height.toDouble())}
        page.restore()
        val metersPerPt=frame.widthMeters/(frame.width*s)
        val km=scaleKm(frame.widthMeters/1000/4)
        // Magnetic grid: lines to magnetic north and across, one scale bar apart.
        if(declination!=null&&km>0){
            val step=km*1000/metersPerPt;val reach=hypot(wd,hd)
            page.save();page.rotate(declination-frame.bearing,wd/2,hd/2);page.stroke(blue,.6,170/255.0)
            var o=0.0
            while(o<=reach){
                for(x in listOf(wd/2+o,wd/2-o)){page.moveTo(x,hd/2-reach);page.lineTo(x,hd/2+reach)}
                for(y in listOf(hd/2+o,hd/2-o)){page.moveTo(wd/2-reach,y);page.lineTo(wd/2+reach,y)}
                o+=step
            }
            page.strokePath();page.restore()
        }
        page.restore()
        val backing=225/255.0
        // North arrow, top right: true north, and magnetic north with the grid.
        val nx=wd-34;val ny=40.0
        page.fill(0xffffff,backing);page.circle(nx,ny,24.0);page.fillPath()
        fun arrow(angle:Double,length:Double,color:Int,solid:Boolean){
            page.save();page.rotate(angle,nx,ny)
            if(solid)page.fill(color)else page.stroke(color,1.2)
            page.moveTo(nx,ny-length);page.lineTo(nx+length*.32,ny+length*.55);page.lineTo(nx,ny+length*.28);page.lineTo(nx-length*.32,ny+length*.55);page.close()
            if(solid)page.fillPath()else page.strokePath()
            page.restore()
        }
        if(declination!=null)arrow(declination-frame.bearing,15.0,blue,false)
        arrow(-frame.bearing,18.0,ink,true)
        page.save();page.rotate(-frame.bearing,nx,ny);page.text("N",10.0,ink,true,nx,ny-19.5,0);page.restore()
        if(declination!=null)page.text(String.format(java.util.Locale.ROOT,"MN %.0f°",abs(declination))+if(declination>=0)" E" else " W",7.0,blue,true,nx,ny+33,0)
        // Scale bar, bottom left, on the map.
        if(km>0){
            val len=km*1000/metersPerPt;val x=18.0;val y=hd-22
            page.fill(0xffffff,backing);page.roundRect(x-7,y-17,x+len+46,y+8,5.0);page.fillPath()
            page.save();page.stroke(ink,1.6)
            page.moveTo(x,y);page.lineTo(x+len,y);page.moveTo(x,y-5);page.lineTo(x,y);page.moveTo(x+len,y-5);page.lineTo(x+len,y);page.moveTo(x+len/2,y-3);page.lineTo(x+len/2,y)
            page.strokePath();page.restore()
            page.text(if(km>=1)"${km.roundToInt()} km" else "${(km*1000).roundToInt()} m",9.0,ink,true,x+len+6,y+1,-1)
        }
        // Source credit (required by the data licence), small, bottom right.
        val cw=PdfPage.textWidth(credit,6.5,false)
        page.fill(0xffffff,backing);page.roundRect(wd-14-cw,hd-17,wd-6,hd-6,3.0);page.fillPath()
        page.text(credit,6.5,0x464f4a,false,wd-10,hd-9,1)
        page.writeTo(out)
    }
}
