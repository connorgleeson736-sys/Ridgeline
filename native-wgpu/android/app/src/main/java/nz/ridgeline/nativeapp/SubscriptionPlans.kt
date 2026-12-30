package nz.ridgeline.nativeapp

/** The subscription's plans as the paywall shows them, read from Google Play's offers and
 * pricing phases (plain values here, so they can be tested without Play). Prices are Google's
 * own text, in the buyer's currency; only the yearly plan's monthly figure is worked out. */
internal object SubscriptionPlans {
    /** Play Console: one subscription with two auto-renewing base plans. A free trial (or an
     * introductory price) is an offer on a base plan; Play only returns offers the buyer can take. */
    const val PRODUCT="razorback_maps"
    const val YEARLY="yearly"
    const val MONTHLY="monthly"

    /** One pricing phase (ProductDetails.PricingPhase): price, ISO 8601 period, cycles (0: until cancelled). */
    data class Phase(val priceMicros:Long,val formatted:String,val currency:String,val period:String,val cycles:Int)
    /** A base plan (offerId null) or an offer on it, with its phases in order. */
    data class Offer(val basePlan:String,val offerId:String?,val token:String,val phases:List<Phase>)
    data class Plan(
        val basePlan:String,
        /** The offer bought (Play's offer token). */
        val token:String,
        val name:String,
        /** Under the name: "7 days free", "NZ$2.99 for the first month", "Billed monthly". */
        val detail:String,
        /** "NZ$39.99/yr". */
        val price:String,
        /** The yearly plan's price a month: "NZ$3.33/month". */
        val perMonth:String?,
        val trialDays:Int,
        /** An introductory price (not free): "NZ$2.99 for the first month". */
        val intro:String?,
        val recurring:Phase,
    ){
        val button get()=if(trialDays>0)"Start $trialDays-day free trial" else "Subscribe"
        /** What Google Play requires near the button: price, period, renewal, trial and cancelling. */
        val terms get()=buildString{
            val every="${recurring.formatted} per ${unit(recurring.period)}"
            when{
                trialDays>0->append("Free for $trialDays days, then $every. ")
                intro!=null->append("${intro.replaceFirstChar{it.uppercase()}}, then $every. ")
                else->append("$every. ")
            }
            append("Renews automatically until cancelled. Cancel anytime in Google Play")
            append(if(trialDays>0)" before the trial ends and you won't be charged." else ".")
        }
    }

    /** The plans to show, yearly first: for each base plan, its best offer the buyer can take
     * (a free trial or a cheaper start) or else the base plan itself. */
    fun plans(offers:List<Offer>):List<Plan>{
        val byPlan=offers.filter{it.phases.isNotEmpty()}.groupBy{it.basePlan}
        val order=listOf(YEARLY,MONTHLY)
        return byPlan.keys.sortedBy{order.indexOf(it).let{i->if(i<0)order.size else i}}.mapNotNull{plan->
            val all=byPlan.getValue(plan)
            val chosen=all.filter{it.offerId!=null&&opening(it)!=null}.maxByOrNull{o->opening(o)!!.let{(free,_)->if(free)1_000_000L else 0L}+days(o.phases.first().period)}
                ?:all.firstOrNull{it.offerId==null}?:all.first()
            plan(chosen)
        }
    }

    /** A first phase cheaper than the recurring one: (free, phase), else null. */
    private fun opening(o:Offer):Pair<Boolean,Phase>?{
        if(o.phases.size<2)return null
        val first=o.phases.first();val last=o.phases.last()
        return if(first.priceMicros<last.priceMicros)Pair(first.priceMicros==0L,first)else null
    }

    private fun plan(o:Offer):Plan{
        val recurring=o.phases.last()
        val open=opening(o)
        val trialDays=if(open?.first==true)open.second.let{days(it.period)*maxOf(1,it.cycles)}else 0
        val intro=if(open!=null&&!open.first)open.second.let{p->
            if(p.cycles<=1)"${p.formatted} for the first ${unit(p.period)}" else "${p.formatted} a ${unit(p.period)} for the first ${p.cycles} ${unit(p.period)}s"}else null
        val name=when(o.basePlan){YEARLY->"Yearly";MONTHLY->"Monthly";else->o.basePlan.replaceFirstChar{it.uppercase()}}
        val yearly=months(recurring.period)==12
        val detail=when{
            trialDays>0->"$trialDays days free"
            intro!=null->intro.replaceFirstChar{it.uppercase()}
            else->"Billed ${when(months(recurring.period)){12->"yearly";1->"monthly";else->"every ${unit(recurring.period)}"}}"
        }
        val short=when(months(recurring.period)){12->"/yr";1->"/mo";else->"/${unit(recurring.period)}"}
        return Plan(o.basePlan,o.token,name,detail,recurring.formatted+short,
            if(yearly)reprice(recurring.formatted,recurring.priceMicros/12)+"/month" else null,trialDays,intro,recurring)
    }

    /** "Save 52%": the yearly plan against twelve months of the monthly one (null under 5%). */
    fun saving(plans:List<Plan>):Int?{
        val y=plans.firstOrNull{months(it.recurring.period)==12}?.recurring?:return null
        val m=plans.firstOrNull{months(it.recurring.period)==1}?.recurring?:return null
        if(y.currency!=m.currency||m.priceMicros<=0)return null
        val save=((1.0-y.priceMicros.toDouble()/(12.0*m.priceMicros))*100).toInt()
        return if(save>=5)save else null
    }

    /** Months in an ISO 8601 period (P1Y, P3M); 0 for weeks and days. */
    fun months(period:String):Int{
        val m=Regex("^P(?:(\\d+)Y)?(?:(\\d+)M)?(?:(\\d+)W)?(?:(\\d+)D)?$").find(period)?:return 0
        return (m.groupValues[1].toIntOrNull()?:0)*12+(m.groupValues[2].toIntOrNull()?:0)
    }
    /** Days in an ISO 8601 period (a month as 30, a year as 365). */
    fun days(period:String):Int{
        val m=Regex("^P(?:(\\d+)Y)?(?:(\\d+)M)?(?:(\\d+)W)?(?:(\\d+)D)?$").find(period)?:return 0
        val g=m.groupValues.drop(1).map{it.toIntOrNull()?:0}
        return g[0]*365+g[1]*30+g[2]*7+g[3]
    }
    /** "year", "month", "3 months", "week", "7 days". */
    fun unit(period:String):String{
        val m=Regex("^P(?:(\\d+)Y)?(?:(\\d+)M)?(?:(\\d+)W)?(?:(\\d+)D)?$").find(period)?:return period
        val g=m.groupValues.drop(1).map{it.toIntOrNull()?:0}
        fun one(n:Int,word:String)=if(n==1)word else "$n ${word}s"
        return when{g[0]>0->one(g[0],"year");g[1]>0->one(g[1],"month");g[2]>0->one(g[2],"week");else->one(g[3],"day")}
    }

    /** Google's price text with another amount in it ("NZ$39.99" → "NZ$3.33"), keeping its
     * currency sign and decimal mark. Rounded down to the cent. */
    fun reprice(formatted:String,micros:Long):String{
        val number=Regex("\\d[\\d.,\\u00a0\\u202f ]*\\d|\\d").find(formatted)?:return formatted
        val text=number.value
        val decimal=Regex("[.,](\\d{2})$").find(text)?.value?.first()
        val group=if(decimal==',')'.' else ','
        val cents=micros/10_000
        val whole=(cents/100).toString().reversed().chunked(3).joinToString(group.toString()).reversed()
        val amount=if(decimal!=null)"$whole$decimal${(cents%100).toString().padStart(2,'0')}" else (micros/1_000_000).toString()
        return formatted.replaceRange(number.range,amount)
    }

    /** The paywall's look in test builds (screenshots): the planned prices. */
    fun sample()=plans(listOf(
        Offer(YEARLY,null,"preview-yearly",listOf(Phase(19_990_000,"NZ$19.99","NZD","P1Y",0))),
        Offer(YEARLY,"trial","preview-trial",listOf(Phase(0,"Free","NZD","P1W",1),Phase(19_990_000,"NZ$19.99","NZD","P1Y",0))),
        Offer(MONTHLY,null,"preview-monthly",listOf(Phase(3_490_000,"NZ$3.49","NZD","P1M",0))),
        Offer(MONTHLY,"monthly-trial","preview-monthly-trial",listOf(Phase(0,"Free","NZD","P1W",1),Phase(3_490_000,"NZ$3.49","NZD","P1M",0)))))
}

/** Whether the app opens without asking Google Play: a subscription Google confirmed in the
 * last 30 days, or whose paid time ended in them (a renewal due mid-trip). Out of signal on a trip the app keeps working; a lapsed subscription is
 * only found (and the paywall shown) once Google Play can be asked. */
internal object Entitlement {
    const val OFFLINE_MILLIS=30L*86_400_000L
    /** [paidUntil]: the end of the time paid for when Google Play last confirmed it (0: not known). */
    data class Stored(val active:Boolean,val confirmedAt:Long,val paidUntil:Long=0)
    fun trusted(s:Stored,now:Long)=s.active&&now>=s.confirmedAt-86_400_000L&&now<=maxOf(s.confirmedAt,s.paidUntil)+OFFLINE_MILLIS
    /** The end of the billing period [confirmedAt] fell in, for a plan bought at [purchasedAt]:
     * paid for, so the app stays open out of signal until then (a long trip, a yearly plan). A
     * plan not known (bought on another phone) counts as monthly. */
    fun paidUntil(purchasedAt:Long,confirmedAt:Long,yearly:Boolean):Long{
        if(purchasedAt<=0||purchasedAt>confirmedAt)return 0
        val c=java.util.Calendar.getInstance(java.util.TimeZone.getTimeZone("UTC"));var n=0
        while(n<2400){n++;c.timeInMillis=purchasedAt;c.add(if(yearly)java.util.Calendar.YEAR else java.util.Calendar.MONTH,n);if(c.timeInMillis>confirmedAt)return c.timeInMillis}
        return 0
    }
    /** Google Play's purchases (products, state 1 = purchased): one of ours, paid for. */
    fun active(purchases:List<Pair<List<String>,Int>>)=purchases.any{(products,state)->state==1&&SubscriptionPlans.PRODUCT in products}
}
