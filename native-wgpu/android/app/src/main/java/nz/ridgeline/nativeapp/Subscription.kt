package nz.ridgeline.nativeapp

import android.app.Activity
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams

/** The app's subscription through Google Play Billing: whether this Google account has one
 * (Google Play asked at launch and on each return to the app), the plans and prices to sell,
 * buying, acknowledging and restoring. No accounts of our own: Google Play is the record.
 * The last confirmed subscription is kept for 30 days past the time paid for (Entitlement), so the app opens out of
 * signal; Play's own cache usually answers offline too. */
internal class Subscription(
    private val activity:Activity,
    /** true: open the app; false: the paywall. */
    private val onAccess:(Boolean)->Unit,
    /** The plans to sell (null: they could not be loaded). */
    private val onPlans:(List<SubscriptionPlans.Plan>?)->Unit,
    /** A line for the paywall (null clears it). */
    private val onNote:(String?)->Unit,
):PurchasesUpdatedListener{
    private val prefs=activity.getSharedPreferences("subscription",0)
    private val client=BillingClient.newBuilder(activity).setListener(this)
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .enableAutoServiceReconnection().build()
    private val waiting=ArrayList<Pair<()->Unit,()->Unit>>()
    private var connecting=false
    private var details:ProductDetails?=null
    private var closed=false

    private val stored get()=Entitlement.Stored(prefs.getBoolean("active",false),prefs.getLong("confirmedAt",0),prefs.getLong("paidUntil",0))
    /** Opens without asking Google Play (a subscription confirmed or paid for in the last 30 days). */
    fun trusted()=Entitlement.trusted(stored,System.currentTimeMillis())

    /** For Settings: the plan's name (Yearly, Monthly), "Active" when it isn't known
     * (restored, or bought on another phone), or null without a subscription. */
    fun plan():String?{
        if(!prefs.getBoolean("active",false))return null
        return when(prefs.getString("basePlan",null)){SubscriptionPlans.YEARLY->"Yearly";SubscriptionPlans.MONTHLY->"Monthly";else->"Active"}
    }
    /** The plan the purchase sheet was opened for, kept once Google Play confirms it. */
    private var buying:String?=null
    /** The purchase sheet is opening or open: further taps are ignored (a second launch failed
     * with an error note while the first sheet was still coming up). */
    private var launching=false
    /** When this phone last saw a purchase go through: for a few minutes a check that finds
     * nothing (Google Play's record catching up as the sheet closes) doesn't bring the paywall back. */
    private var purchasedAt=0L
    private fun justBought()=System.currentTimeMillis()-purchasedAt<600_000L

    private fun ui(action:()->Unit)=activity.runOnUiThread{if(!closed&&!activity.isFinishing)action()}

    /** Runs [action] once Google Play is connected, or [failed] if it cannot be. */
    private fun connected(action:()->Unit,failed:()->Unit){
        if(client.isReady){action();return}
        waiting.add(action to failed)
        if(connecting)return
        connecting=true
        runCatching{client.startConnection(object:BillingClientStateListener{
            override fun onBillingSetupFinished(result:BillingResult){ui{
                connecting=false;val ok=result.responseCode==BillingResponseCode.OK
                val all=ArrayList(waiting);waiting.clear();all.forEach{(go,fail)->if(ok)go()else fail()}}}
            // Callers still waiting are answered (offline), not left waiting for a reconnection.
            override fun onBillingServiceDisconnected(){ui{connecting=false;val all=ArrayList(waiting);waiting.clear();all.forEach{it.second()}}}
        })}.onFailure{connecting=false;val all=ArrayList(waiting);waiting.clear();all.forEach{it.second()}}
    }

    /** Asks Google Play whether this account subscribes; [restore]: the paywall's button (it says what it found). */
    fun refresh(restore:Boolean=false){
        // Back in the app (or Restore): any purchase sheet has closed, so taps work again
        // even if Google Play never answered the last one.
        launching=false
        connected({
            client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.SUBS).build()){result,purchases->ui{
                if(result.responseCode==BillingResponseCode.OK){
                    handle(purchases)
                    val active=Entitlement.active(purchases.map{it.products to it.purchaseState})
                    if(!active&&justBought()){onAccess(true);return@ui}
                    // Google Play's own copy on the phone drops a plan whose renewal falls due out
                    // of signal: only a check made with a connection ends it.
                    if(!active&&!restore&&!online()&&trusted()){onAccess(true);return@ui}
                    remember(active,purchases)
                    if(restore&&!active)onNote(if(purchases.any{it.purchaseState==Purchase.PurchaseState.PENDING})PENDING else "No subscription found for the Google account on this phone.")
                    onAccess(active)
                }else unanswered(restore)
            }}
        },{unanswered(restore)})
    }

    private fun online()=runCatching{val c=activity.getSystemService(android.net.ConnectivityManager::class.java)
        c.getNetworkCapabilities(c.activeNetwork)?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED)==true}.getOrDefault(true)

    /** Google Play could not be asked: the last confirmed subscription decides (Entitlement). */
    private fun unanswered(restore:Boolean){
        val open=trusted()||justBought()
        if(!open&&restore)onNote(OFFLINE)
        onAccess(open)
    }

    private fun remember(active:Boolean,purchases:List<Purchase>){
        val edit=prefs.edit().putBoolean("active",active)
        if(active)edit.putLong("confirmedAt",System.currentTimeMillis())else edit.remove("basePlan")
        val bought=purchases.filter{it.purchaseState==Purchase.PurchaseState.PURCHASED&&SubscriptionPlans.PRODUCT in it.products}.maxOfOrNull{it.purchaseTime}
        val yearly=(buying?:prefs.getString("basePlan",null))==SubscriptionPlans.YEARLY
        if(active&&bought!=null)edit.putLong("paidUntil",Entitlement.paidUntil(bought,System.currentTimeMillis(),yearly))else if(!active)edit.remove("paidUntil")
        edit.apply()
    }

    /** The plans and prices from Google Play (in the buyer's currency, the offers they can take). */
    fun loadPlans(){
        connected({
            val product=QueryProductDetailsParams.Product.newBuilder().setProductId(SubscriptionPlans.PRODUCT).setProductType(BillingClient.ProductType.SUBS).build()
            client.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(listOf(product)).build()){result,found->ui{
                val d=found.productDetailsList.firstOrNull()
                if(result.responseCode!=BillingResponseCode.OK||d==null){onPlans(null);return@ui}
                details=d
                val offers=d.subscriptionOfferDetails.orEmpty().map{o->SubscriptionPlans.Offer(o.basePlanId,o.offerId,o.offerToken,
                    o.pricingPhases.pricingPhaseList.map{p->SubscriptionPlans.Phase(p.priceAmountMicros,p.formattedPrice,p.priceCurrencyCode,p.billingPeriod,p.billingCycleCount)})}
                val plans=SubscriptionPlans.plans(offers)
                onPlans(plans.ifEmpty{null})
            }}
        },{onPlans(null)})
    }

    /** Google Play's purchase sheet for [plan]. */
    fun buy(plan:SubscriptionPlans.Plan){
        if(launching)return
        val d=details?:run{loadPlans();return}
        onNote(null);buying=plan.basePlan;launching=true
        val params=BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(
            BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(d).setOfferToken(plan.token).build())).build()
        connected({val r=client.launchBillingFlow(activity,params)
            if(r.responseCode!=BillingResponseCode.OK){launching=false;if(r.responseCode==BillingResponseCode.ITEM_ALREADY_OWNED)refresh(true)else if(r.responseCode!=BillingResponseCode.USER_CANCELED)onNote(failure(r.responseCode))}},
            {launching=false;onNote(OFFLINE)})
    }

    override fun onPurchasesUpdated(result:BillingResult,purchases:MutableList<Purchase>?){ui{
        launching=false
        when(result.responseCode){
            BillingResponseCode.OK->{
                val list=purchases.orEmpty();handle(list)
                if(Entitlement.active(list.map{it.products to it.purchaseState})){purchasedAt=System.currentTimeMillis();remember(true,list);buying?.let{prefs.edit().putString("basePlan",it).apply()};onNote(null);onAccess(true)}
                else if(list.any{it.purchaseState==Purchase.PurchaseState.PENDING})onNote(PENDING)
            }
            BillingResponseCode.USER_CANCELED->{}
            BillingResponseCode.ITEM_ALREADY_OWNED->refresh(true)
            else->onNote(failure(result.responseCode))
        }
    }}

    /** Purchases must be acknowledged within 3 days or Google Play refunds them. */
    private fun handle(purchases:List<Purchase>){
        for(p in purchases)if(p.purchaseState==Purchase.PurchaseState.PURCHASED&&!p.isAcknowledged)
            client.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(p.purchaseToken).build()){}
    }

    private fun failure(code:Int)=when(code){
        BillingResponseCode.NETWORK_ERROR,BillingResponseCode.SERVICE_UNAVAILABLE,BillingResponseCode.SERVICE_DISCONNECTED,BillingResponseCode.SERVICE_TIMEOUT->OFFLINE
        BillingResponseCode.BILLING_UNAVAILABLE->"Google Play billing isn't available on this phone or account."
        else->"The purchase couldn't be completed. Please try again."
    }

    fun close(){closed=true;runCatching{client.endConnection()}}

    companion object{
        /** Google Play's page for this app's subscription (change plan, cancel). */
        fun manage(activity:Activity){
            val url="https://play.google.com/store/account/subscriptions?sku=${SubscriptionPlans.PRODUCT}&package=${activity.packageName}"
            runCatching{activity.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse(url)))}
        }
        const val OFFLINE="Can't reach Google Play. Check your connection and try again."
        const val PENDING="Your purchase is pending. The app opens once Google Play confirms the payment."
    }
}
