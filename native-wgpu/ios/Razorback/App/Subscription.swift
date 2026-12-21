import Network
import StoreKit
import UIKit

/// The app's subscription through the App Store (StoreKit 2; Subscription.kt on Android):
/// whether this Apple ID has one (asked at launch and on each return to the app), the plans
/// and prices to sell, buying and restoring. No accounts of our own: the App Store is the
/// record. The last confirmed subscription is kept for 30 days past the time paid for
/// (Entitlement), so the app opens out of signal; StoreKit's own cache usually answers offline too.
@MainActor
final class Subscription {
    /// true: open the app; false: the paywall.
    var onAccess: (Bool) -> Void = { _ in }
    /// The plans to sell (nil: they could not be loaded).
    var onPlans: ([SubscriptionPlans.Plan]?) -> Void = { _ in }
    /// A line for the paywall (nil clears it).
    var onNote: (String?) -> Void = { _ in }
    /// true while a purchase or restore is with the App Store (the paywall's buttons wait).
    var onBusy: (Bool) -> Void = { _ in }

    static let offline = "Can't reach the App Store. Check your connection and try again."
    static let pending = "Your purchase is pending. The app opens once the App Store confirms it."

    private nonisolated var defaults: UserDefaults { .standard }
    private var products: [String: Product] = [:]
    private var updates: Task<Void, Never>?
    private let network = NWPathMonitor()
    /// A purchase or restore under way: further taps are ignored, not queued (queued
    /// purchases each showed Apple's "You're currently subscribed" once the first went through).
    private var busy = false { didSet { onBusy(busy) } }
    /// When this iPhone last saw a purchase go through: for a few minutes a check that finds
    /// nothing (StoreKit's record still catching up) doesn't bring the paywall back.
    private var purchasedAt: Date?

    init() {
        network.start(queue: .main)
        // Renewals, refunds, Ask to Buy approvals and purchases made on another device.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let t) = result else { continue }
                await t.finish()
                // A subscription that is live now opens the app from the transaction itself.
                if SubscriptionPlans.ids.contains(t.productID), t.revocationDate == nil, (t.expirationDate ?? .distantFuture) > Date() {
                    await self?.granted(t.productID, until: t.expirationDate)
                } else {
                    // A refund ends it now, not at the paid-up date.
                    if t.revocationDate != nil { UserDefaults.standard.removeObject(forKey: "subscriptionPaidUntil") }
                    await self?.refresh()
                }
            }
        }
    }

    /// Opens without asking the App Store (a subscription confirmed or paid for in the last 30 days).
    nonisolated func trusted() -> Bool {
        Entitlement.trusted(active: defaults.bool(forKey: "subscriptionActive"), confirmedAt: defaults.double(forKey: "subscriptionConfirmedAt"), paidUntil: defaults.double(forKey: "subscriptionPaidUntil"), now: Date().timeIntervalSince1970)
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
            if let end = t.expirationDate { defaults.set(end.timeIntervalSince1970, forKey: "subscriptionPaidUntil") }
        }
        return found
    }

    /// The last confirmed subscription is paid for until a date still to come: a check that
    /// finds nothing then (no signal, StoreKit's record not on this iPhone yet) keeps the app open.
    private func paidUp() -> Bool {
        defaults.bool(forKey: "subscriptionActive") && defaults.double(forKey: "subscriptionPaidUntil") > Date().timeIntervalSince1970
    }

    /// The App Store answers now.
    private func reachable() async -> Bool {
        guard let found = try? await Product.products(for: SubscriptionPlans.ids), !found.isEmpty else { return false }
        return network.currentPath.status == .satisfied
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
            if busy { return }
            busy = true; defer { busy = false }
            do { try await AppStore.sync() } catch {
                // Apple ID sign-in closed: nothing to say (it isn't a connection problem).
                if let e = error as? StoreKitError, case .userCancelled = e { return }
                if trusted() { onAccess(true) } else { onNote(Subscription.offline) }
                return
            }
        }
        var answer = await current()
        if answer == nil, let at = purchasedAt, Date().timeIntervalSince(at) < 600 { onAccess(true); return }
        if answer == nil && !restore && paidUp() { onAccess(true); return }
        // The time paid for has run out by this iPhone's record: only the App Store knows
        // whether it renewed, so out of signal the app stays open until it can be asked.
        if answer == nil && !restore && trusted() {
            if await !reachable() { onAccess(true); return }
            answer = await current()
        }
        remember(answer)
        if restore && answer == nil { onNote("No subscription found for the Apple ID on this iPhone.") }
        onAccess(answer != nil)
    }

    /// A subscription confirmed by the App Store: remembered, and the app opens.
    private func granted(_ product: String, until end: Date? = nil) {
        if let end = end { defaults.set(end.timeIntervalSince1970, forKey: "subscriptionPaidUntil") }
        purchasedAt = Date(); remember(product); onNote(nil); onAccess(true)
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
        if busy { return }
        guard let product = products[plan.id] else { await loadPlans(); return }
        busy = true; defer { busy = false }
        onNote(nil)
        // Already subscribed (on this Apple ID): open the app rather than buy again.
        if let have = await current() { granted(have); return }
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let t) = result else { onNote("The purchase couldn't be verified. Please try again."); return }
                await t.finish()
                granted(t.productID, until: t.expirationDate)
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
