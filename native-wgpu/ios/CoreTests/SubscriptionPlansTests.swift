import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// SubscriptionPlansTest, ported: the paywall's plans from the App Store's products.
final class SubscriptionPlansTests: XCTestCase {
    func testSamplePlans() {
        let plans = SubscriptionPlans.sample()
        XCTAssertEqual(plans.map(\.name), ["Yearly", "Monthly"])
        let y = plans[0]
        XCTAssertEqual(y.trialDays, 7)
        XCTAssertEqual(y.detail, "7 days free")
        XCTAssertEqual(y.price, "NZ$19.99/yr")
        XCTAssertEqual(y.perMonth, "NZ$1.66/month")
        XCTAssertEqual(y.button, "Start 7-day free trial")
        XCTAssertTrue(y.terms.hasPrefix("Free for 7 days, then NZ$19.99 per year. "))
        let m = plans[1]
        XCTAssertEqual(m.detail, "7 days free")
        XCTAssertEqual(m.price, "NZ$3.49/mo")
        XCTAssertNil(m.perMonth)
        XCTAssertEqual(m.button, "Start 7-day free trial")
        XCTAssertEqual(SubscriptionPlans.saving(plans), 52)
    }
    func testIntroductoryPrice() {
        let p = SubscriptionPlans.Product(id: SubscriptionPlans.monthly, displayPrice: "NZ$6.99", price: Decimal(string: "6.99")!, period: .init(1, .month),
                                          intro: .init(price: Decimal(string: "2.99")!, displayPrice: "NZ$2.99", period: .init(1, .month), periods: 1))
        let plan = SubscriptionPlans.plans([p])[0]
        XCTAssertEqual(plan.trialDays, 0)
        XCTAssertEqual(plan.detail, "NZ$2.99 for the first month")
        XCTAssertTrue(plan.terms.hasPrefix("NZ$2.99 for the first month, then NZ$6.99 per month. "))
    }
    func testReprice() {
        XCTAssertEqual(SubscriptionPlans.reprice("NZ$39.99", Decimal(string: "3.3325")!), "NZ$3.33")
        XCTAssertEqual(SubscriptionPlans.reprice("39,99 €", Decimal(string: "3.3325")!), "3,33 €")
        XCTAssertEqual(SubscriptionPlans.reprice("¥4800", Decimal(400)), "¥400")
        XCTAssertEqual(SubscriptionPlans.reprice("$1,299.00", Decimal(string: "1234.5")!), "$1,234.50")
    }
    func testEntitlement() {
        let day: TimeInterval = 86_400, now: TimeInterval = 1_000 * day
        XCTAssertTrue(Entitlement.trusted(active: true, confirmedAt: now - 29 * day, now: now))
        XCTAssertFalse(Entitlement.trusted(active: true, confirmedAt: now - 31 * day, now: now))
        // Paid for until later (a yearly plan, a renewal falling due on a trip): 30 days from then.
        XCTAssertTrue(Entitlement.trusted(active: true, confirmedAt: now - 200 * day, paidUntil: now + 100 * day, now: now))
        XCTAssertTrue(Entitlement.trusted(active: true, confirmedAt: now - 50 * day, paidUntil: now - 29 * day, now: now))
        XCTAssertFalse(Entitlement.trusted(active: true, confirmedAt: now - 60 * day, paidUntil: now - 31 * day, now: now))
        XCTAssertFalse(Entitlement.trusted(active: false, confirmedAt: now, now: now))
        // The clock set back past the confirmation: not trusted.
        XCTAssertFalse(Entitlement.trusted(active: true, confirmedAt: now + 2 * day, now: now))
    }
}
