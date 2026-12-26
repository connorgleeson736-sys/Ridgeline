package nz.ridgeline.nativeapp

import kotlin.math.*

/** Round numbers for a graph's axes: 1, 2, 2.5 or 5 times a power of ten apart. */
internal object Axis{
    fun step(range:Double,n:Int):Double{val raw=range/n;val p=10.0.pow(floor(log10(max(1e-9,raw))));val f=raw/p;return (if(f<=1)1.0 else if(f<=2)2.0 else if(f<=2.5)2.5 else if(f<=5)5.0 else 10.0)*p}
    /** The round values within [lo]..[hi], about [n] of them. */
    fun ticks(lo:Double,hi:Double,n:Int):List<Double>{
        if(!(hi>lo)||n<1)return emptyList()
        val s=step(hi-lo,n);val first=ceil(lo/s-1e-9).toLong();val last=floor(hi/s+1e-9).toLong()
        return (first..last).map{it*s}
    }
    /** A distance for ticks [step] metres apart: as many decimals as the step needs, no more. */
    fun kilometres(d:Double,step:Double)=String.format(java.util.Locale.ROOT,if(step%1000==0.0)"%.0f" else if(step%100==0.0)"%.1f" else "%.2f",d/1000)
}
