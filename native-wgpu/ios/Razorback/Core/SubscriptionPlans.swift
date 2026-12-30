import Foundation

/// The subscription's plans as the paywall shows them (SubscriptionPlans.kt), read from the
/// App Store's products as plain values, so they can be tested without StoreKit. Prices are
/// Apple's own text, in the buyer's currency; only the yearly plan's monthly figure is worked out.
enum SubscriptionPlans {
    /// App Store Connect: one subscription group with two auto-renewing products. The free
    /// trial is the yearly product's introductory offer (only for people who haven't had one).
    static let yearly = "razorback_maps_yearly"
    static let monthly = "razorback_maps_monthly"
    static let ids = [yearly, monthly]

    struct Period: Equatable {
        enum Unit { case day, week, month, year }
        let value: Int, unit: Unit
        init(_ value: Int, _ unit: Unit) { self.value = value; self.unit = unit }
        var months: Int { switch unit { case .year: return value * 12; case .month: return value; default: return 0 } }
        var days: Int { switch unit { case .year: return value * 365; case .month: return value * 30; case .week: return value * 7; case .day: return value } }
        /// "year", "month", "3 months", "week", "7 days".
        var words: String {
            let word: String
            switch unit { case .year: word = "year"; case .month: word = "month"; case .week: word = "week"; case .day: word = "day" }
            return value == 1 ? word : "\(value) \(word)s"
        }
    }
    /// An introductory offer: free ([price] 0) or a cheaper start, for [periods] of [period].
    struct Intro { let price: Decimal, displayPrice: String, period: Period, periods: Int }
    /// One App Store product, as the paywall needs it.
    struct Product { let id: String, displayPrice: String, price: Decimal, period: Period, intro: Intro? }

    struct Plan {
        let id: String
        let name: String
        /// Under the name: "7 days free", "NZ$2.99 for the first month", "Billed monthly".
        let detail: String
        /// "NZ$39.99/yr".
        let price: String
        /// The yearly plan's price a month: "NZ$3.33/month".
        let perMonth: String?
        let trialDays: Int
        let intro: String?
        let product: Product
        var button: String { trialDays > 0 ? "Start \(trialDays)-day free trial" : "Subscribe" }
        /// What Apple requires near the button: price, period, renewal, trial and cancelling.
        var terms: String {
            let every = "\(product.displayPrice) per \(product.period.words)"
            var s: String
            if trialDays > 0 { s = "Free for \(trialDays) days, then \(every). " }
            else if let i = intro { s = "\(i.prefix(1).uppercased() + i.dropFirst()), then \(every). " }
            else { s = "\(every). " }
            s += "Renews automatically unless cancelled at least 24 hours before the end of the "
            s += trialDays > 0 ? "trial or period. " : "period. "
            s += "Cancel anytime in your App Store settings."
            return s
        }
    }

    /// The plans to show, yearly first.
    static func plans(_ products: [Product]) -> [Plan] {
        products.sorted { rank($0.id) < rank($1.id) }.map(plan)
    }
    private static func rank(_ id: String) -> Int { ids.firstIndex(of: id) ?? ids.count }

    private static func plan(_ p: Product) -> Plan {
        var trialDays = 0, intro: String? = nil
        if let i = p.intro, i.price < p.price {
            if i.price == 0 { trialDays = i.period.days * max(1, i.periods) }
            else if i.periods <= 1 { intro = "\(i.displayPrice) for the first \(i.period.words)" }
            else { intro = "\(i.displayPrice) a \(i.period.words) for the first \(i.periods) \(i.period.words)s" }
        }
        let name = p.id == yearly ? "Yearly" : p.id == monthly ? "Monthly" : p.id
        let months = p.period.months
        let detail: String
        if trialDays > 0 { detail = "\(trialDays) days free" }
        else if let i = intro { detail = i.prefix(1).uppercased() + i.dropFirst() }
        else { detail = "Billed " + (months == 12 ? "yearly" : months == 1 ? "monthly" : "every \(p.period.words)") }
        let short = months == 12 ? "/yr" : months == 1 ? "/mo" : "/\(p.period.words)"
        let perMonth = months == 12 ? reprice(p.displayPrice, p.price / 12) + "/month" : nil
        return Plan(id: p.id, name: name, detail: detail, price: p.displayPrice + short, perMonth: perMonth, trialDays: trialDays, intro: intro, product: p)
    }

    /// "Save 52%": the yearly plan against twelve months of the monthly one (nil under 5%).
    static func saving(_ plans: [Plan]) -> Int? {
        guard let y = plans.first(where: { $0.product.period.months == 12 })?.product,
              let m = plans.first(where: { $0.product.period.months == 1 })?.product, m.price > 0 else { return nil }
        let ratio = NSDecimalNumber(decimal: y.price).doubleValue / (12 * NSDecimalNumber(decimal: m.price).doubleValue)
        let save = Int((1 - ratio) * 100)
        return save >= 5 ? save : nil
    }

    /// Apple's price text with another amount in it ("NZ$39.99" → "NZ$3.33"), keeping its
    /// currency sign and decimal mark. Rounded down to the cent.
    static func reprice(_ formatted: String, _ amount: Decimal) -> String {
        guard let range = formatted.range(of: "\\d[\\d.,\u{00a0}\u{202f} ]*\\d|\\d", options: .regularExpression) else { return formatted }
        let text = String(formatted[range])
        let decimal: Character? = text.range(of: "[.,]\\d{2}$", options: .regularExpression).map { text[$0.lowerBound] }
        let group = decimal == "," ? "." : ","
        let cents = Int(truncating: NSDecimalNumber(decimal: amount * 100).rounding(accordingToBehavior:
            NSDecimalNumberHandler(roundingMode: .down, scale: 0, raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false)))
        var digits = String(String(cents / 100).reversed()), grouped = ""
        while !digits.isEmpty { grouped += String(digits.prefix(3)); digits = String(digits.dropFirst(3)); if !digits.isEmpty { grouped += group } }
        let whole = String(grouped.reversed())
        let value = decimal.map { "\(whole)\($0)\(String(format: "%02d", cents % 100))" } ?? whole
        return formatted.replacingCharacters(in: range, with: value)
    }

    /// The paywall's look in test builds (screenshots): the planned prices.
    static func sample() -> [Plan] {
        plans([
            Product(id: yearly, displayPrice: "NZ$19.99", price: Decimal(string: "19.99")!, period: Period(1, .year),
                    intro: Intro(price: 0, displayPrice: "Free", period: Period(1, .week), periods: 1)),
            Product(id: monthly, displayPrice: "NZ$3.49", price: Decimal(string: "3.49")!, period: Period(1, .month),
                    intro: Intro(price: 0, displayPrice: "Free", period: Period(1, .week), periods: 1)),
        ])
    }
}

/// Whether the app opens without asking the App Store: until 30 days after the subscription was
/// last confirmed, or after the time paid for if that ends later (a renewal that falls due in
/// the middle of a long trip). Entitlement in SubscriptionPlans.kt. Out of signal on a trip the app keeps
/// working; a lapsed subscription is only found (and the paywall shown) once Apple can be asked.
enum Entitlement {
    static let offlineSeconds: TimeInterval = 30 * 86_400
    static func trusted(active: Bool, confirmedAt: TimeInterval, paidUntil: TimeInterval = 0, now: TimeInterval) -> Bool {
        active && now >= confirmedAt - 86_400 && now <= max(confirmedAt, paidUntil) + offlineSeconds
    }
}
