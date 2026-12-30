package nz.ridgeline.nativeapp

import nz.ridgeline.nativeapp.SubscriptionPlans.Offer
import nz.ridgeline.nativeapp.SubscriptionPlans.Phase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubscriptionPlansTest {
    private val year=Phase(39_990_000,"NZ$39.99","NZD","P1Y",0)
    private val month=Phase(6_990_000,"NZ$6.99","NZD","P1M",0)

    @Test fun aTrialOnBothPlans() {
        val plans=SubscriptionPlans.sample()
        assertEquals(listOf("yearly","monthly"),plans.map{it.basePlan})
        val y=plans[0];val m=plans[1]
        assertEquals("preview-trial",y.token);assertEquals(7,y.trialDays);assertEquals("7 days free",y.detail)
        assertEquals("NZ$19.99/yr",y.price);assertEquals("NZ$1.66/month",y.perMonth)
        assertEquals("Start 7-day free trial",y.button)
        assertEquals("Free for 7 days, then NZ$19.99 per year. Renews automatically until cancelled. Cancel anytime in Google Play before the trial ends and you won't be charged.",y.terms)
        assertEquals("NZ$3.49/mo",m.price);assertEquals("7 days free",m.detail);assertNull(m.perMonth);assertEquals("Start 7-day free trial",m.button)
        assertEquals("Free for 7 days, then NZ$3.49 per month. Renews automatically until cancelled. Cancel anytime in Google Play before the trial ends and you won't be charged.",m.terms)
        assertEquals(52,SubscriptionPlans.saving(plans))
    }
    @Test fun noTrialOfferMeansTheBasePlan() {
        val plans=SubscriptionPlans.plans(listOf(Offer("monthly",null,"m",listOf(month)),Offer("yearly",null,"y",listOf(year))))
        assertEquals(listOf("y","m"),plans.map{it.token});assertEquals(0,plans[0].trialDays);assertEquals("Billed yearly",plans[0].detail);assertEquals("Subscribe",plans[0].button)
        assertEquals("NZ$6.99 per month. Renews automatically until cancelled. Cancel anytime in Google Play.",plans[1].terms)
    }
    @Test fun introductoryPriceShown() {
        val intro=Offer("monthly","intro","i",listOf(Phase(2_990_000,"NZ$2.99","NZD","P1M",1),month))
        val m=SubscriptionPlans.plans(listOf(Offer("monthly",null,"m",listOf(month)),intro)).single()
        assertEquals("i",m.token);assertEquals("NZ$2.99 for the first month",m.intro);assertEquals("NZ$2.99 for the first month",m.detail)
        assertEquals("NZ$2.99 for the first month, then NZ$6.99 per month. Renews automatically until cancelled. Cancel anytime in Google Play.",m.terms)
        val three=SubscriptionPlans.plans(listOf(Offer("monthly","x","x",listOf(Phase(2_990_000,"NZ$2.99","NZD","P1M",3),month)))).single()
        assertEquals("NZ$2.99 a month for the first 3 months",three.intro)
    }
    @Test fun trialPreferredOverIntroAndPeriodsRead() {
        val plans=SubscriptionPlans.plans(listOf(
            Offer("yearly","intro","i",listOf(Phase(29_990_000,"NZ$29.99","NZD","P1Y",1),year)),
            Offer("yearly","trial","t",listOf(Phase(0,"Free","NZD","P7D",1),year))))
        assertEquals("t",plans.single().token);assertEquals(7,plans.single().trialDays)
        assertEquals(14,SubscriptionPlans.days("P2W"));assertEquals(12,SubscriptionPlans.months("P1Y"));assertEquals("3 months",SubscriptionPlans.unit("P3M"))
    }
    @Test fun repriceKeepsCurrencyText() {
        assertEquals("NZ$3.33",SubscriptionPlans.reprice("NZ$39.99",3_332_500))
        assertEquals("3,33 €",SubscriptionPlans.reprice("39,99 €",3_332_500))
        assertEquals("$1,234.50",SubscriptionPlans.reprice("$9,999.00",1_234_500_000))
        assertEquals("¥333",SubscriptionPlans.reprice("¥4000",333_000_000))
    }
    @Test fun savingNeedsBothPlans() {
        assertNull(SubscriptionPlans.saving(SubscriptionPlans.plans(listOf(Offer("yearly",null,"y",listOf(year))))))
    }
    @Test fun entitlementOfflineAllowance() {
        val now=1_800_000_000_000L
        assertTrue(Entitlement.trusted(Entitlement.Stored(true,now-29L*86_400_000L),now))
        assertFalse(Entitlement.trusted(Entitlement.Stored(true,now-31L*86_400_000L),now))
        // Paid for until later (a yearly plan, a renewal falling due on a trip): 30 days from then.
        assertTrue(Entitlement.trusted(Entitlement.Stored(true,now-50L*86_400_000L,now-29L*86_400_000L),now))
        assertFalse(Entitlement.trusted(Entitlement.Stored(true,now-60L*86_400_000L,now-31L*86_400_000L),now))
        assertFalse(Entitlement.trusted(Entitlement.Stored(false,now),now))
        // A clock set far back is not trusted.
        assertFalse(Entitlement.trusted(Entitlement.Stored(true,now+5L*86_400_000L),now))
        assertTrue(Entitlement.active(listOf(listOf("razorback_maps") to 1)))
        assertFalse(Entitlement.active(listOf(listOf("razorback_maps") to 2)))
        assertFalse(Entitlement.active(listOf(listOf("other") to 1)))
    }
}
