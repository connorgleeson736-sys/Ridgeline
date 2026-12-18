import StoreKit
import UIKit

/// The app's subscription through the App Store (StoreKit 2; Subscription.kt on Android):
/// whether this Apple ID has one (asked at launch and on each return to the app), the plans
/// and prices to sell, buying and restoring. No accounts of our own: the App Store is the
/// record. The last confirmed subscription is kept for 30 days (Entitlement), so the app
/// opens out of signal; StoreKit's own cache usually answers offline too.
@MainActor
final class Subscription {
    /// true: open the app; false: the paywall.
    var onAccess: (Bool) -> Void = { _ in }
    /// The plans to sell (nil: they could not be loaded).
    var onPlans: ([SubscriptionPlans.Plan]?) -> Void = { _ in }
    /// A line for the paywall (nil clears it).
    var onNote: (String?) -> Void = { _ in }

    static let offline = "Can't reach the App Store. Check your connection and try again."
    static let pending = "Your purchase is pending. The app opens once the App Store confirms it."

    private nonisolated var defaults: UserDefaults { .standard }
    private var products: [String: Product] = [:]
    private var updates: Task<Void, Never>?

    init() {
        // Renewals, refunds, Ask to Buy approvals and purchases made on another device.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
    }

    /// Opens without asking the App Store (a subscription confirmed in the last 30 days).
    nonisolated func trusted() -> Bool {
        Entitlement.trusted(active: defaults.bool(forKey: "subscriptionActive"), confirmedAt: defaults.double(forKey: "subscriptionConfirmedAt"), now: Date().timeIntervalSince1970)
    }

    /// For Settings: the plan's name (Yearly, Monthly), or nil without a subscription.
    nonisolated func plan() -> String? {
        guard defaults.bool(forKey: "subscriptionActive") else { return nil }
        switch defaults.string(forKey: "subscriptionProduct") {
        case SubscriptionPlans.yearly: return "Yearly"
        case SubscriptionPlans.monthly: return "Monthly"
        default: return "Active"
        }
    }

    /// The subscription this Apple ID has now (nil: none). StoreKit answers from its own
    /// record on the iPhone, kept up to date while there is signal.
    private func current() async -> String? {
        var found: String? = nil
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, SubscriptionPlans.ids.contains(t.productID), t.revocationDate == nil else { continue }
            if let end = t.expirationDate, end < Date() { continue }
            found = t.productID
        }
        return found
    }

    private func remember(_ product: String?) {
        defaults.set(product != nil, forKey: "subscriptionActive")
        if let p = product { defaults.set(Date().timeIntervalSince1970, forKey: "subscriptionConfirmedAt"); defaults.set(p, forKey: "subscriptionProduct") }
        else { defaults.removeObject(forKey: "subscriptionProduct") }
    }

    /// Asks the App Store whether this Apple ID subscribes; [restore]: the paywall's button
    /// (it syncs with the App Store first, and says what it found).
    func refresh(restore: Bool = false) async {
        if restore {
            do { try await AppStore.sync() } catch {
                if trusted() { onAccess(true) } else { onNote(Subscription.offline) }
                return
            }
        }
        let answer = await current()
        remember(answer)
        if restore && answer == nil { onNote("No subscription found for the Apple ID on this iPhone.") }
        onAccess(answer != nil)
    }

    /// The plans and prices from the App Store (in the buyer's currency, the offers they can take).
    func loadPlans() async {
        do {
            let found = try await Product.products(for: SubscriptionPlans.ids)
            var list: [SubscriptionPlans.Product] = []
            for p in found {
                guard let sub = p.subscription else { continue }
                products[p.id] = p
                var intro: SubscriptionPlans.Intro? = nil
                if let o = sub.introductoryOffer, await sub.isEligibleForIntroOffer {
                    intro = SubscriptionPlans.Intro(price: o.price, displayPrice: o.displayPrice, period: Subscription.period(o.period), periods: max(1, o.periodCount))
                }
                list.append(SubscriptionPlans.Product(id: p.id, displayPrice: p.displayPrice, price: p.price, period: Subscription.period(sub.subscriptionPeriod), intro: intro))
            }
            let plans = SubscriptionPlans.plans(list)
            onPlans(plans.isEmpty ? nil : plans)
        } catch { onPlans(nil) }
    }

    private static func period(_ p: Product.SubscriptionPeriod) -> SubscriptionPlans.Period {
        switch p.unit {
        case .day: return .init(p.value, .day)
        case .week: return .init(p.value, .week)
        case .month: return .init(p.value, .month)
        case .year: return .init(p.value, .year)
        @unknown default: return .init(p.value, .month)
        }
    }

    /// The App Store's purchase sheet for [plan].
    func buy(_ plan: SubscriptionPlans.Plan) async {
        guard let product = products[plan.id] else { await loadPlans(); return }
        onNote(nil)
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let t) = result else { onNote("The purchase couldn't be verified. Please try again."); return }
                await t.finish()
                remember(t.productID); onAccess(true)
            case .pending: onNote(Subscription.pending)
            case .userCancelled: break
            @unknown default: break
            }
        } catch { onNote("The purchase couldn't be completed. Please try again.") }
    }

    /// The App Store's own page for this subscription (change plan, cancel), over the app.
    nonisolated static func manage(from view: UIView?) {
        Task { @MainActor in
            guard let scene = view?.window?.windowScene else { return }
            do { try await AppStore.showManageSubscriptions(in: scene) }
            catch { if let url = URL(string: "https://apps.apple.com/account/subscriptions") { await UIApplication.shared.open(url) } }
        }
    }
}
