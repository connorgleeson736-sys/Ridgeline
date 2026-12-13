import Foundation

/// A walk's weather, as on the website (src/js/map/weather.js) and the Android app
/// (Weather.kt): MetService's watches and warnings where its line runs (red, first in its
/// alerts box), and a day-by-day forecast at its heights (a folded Weather section). Both come
/// through the site's relays (/api/metservice: MetService's CAP feed, CC BY 4.0;
/// /api/weather: MET Norway, CC BY 4.0).
enum Weather {
    static let site = "https://razorbackmaps.co.nz"

    // ---- MetService's watches and warnings (CAP) ----
    struct Warning {
        let event: String, headline: String, onset: Double, expires: Double
        let description: String, instruction: String, web: String
        let polygons: [[Coordinate]]
    }
    private static func decode(_ s: String?) -> String {
        var t = s ?? ""
        t = t.replacingOccurrences(of: "<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&#39;", with: "'")
        if let re = try? NSRegularExpression(pattern: "&#(\\d+);") {
            let ns = t as NSString
            var out = "", last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                if let n = Int(ns.substring(with: m.range(at: 1))), let u = Unicode.Scalar(n) { out += String(Character(u)) }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last); t = out
        }
        return t.replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func all(_ xml: String, _ name: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "<(?:[\\w-]+:)?\(name)\\b[^>]*>([\\s\\S]*?)</(?:[\\w-]+:)?\(name)>") else { return [] }
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }
    private static func tag(_ xml: String, _ name: String) -> String { decode(all(xml, name).first) }
    private static func time(_ s: String) -> Double {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (f.date(from: s)?.timeIntervalSince1970 ?? 0) * 1000
    }
    /// A CAP alert; nil when not current (cancelled, a test) or without an area.
    static func parseCap(_ xml: String) -> Warning? {
        guard xml.range(of: "<(?:[\\w-]+:)?alert\\b", options: .regularExpression) != nil else { return nil }
        if ["test", "exercise", "draft"].contains(tag(xml, "status").lowercased()) || tag(xml, "msgType").lowercased() == "cancel" { return nil }
        let infos = all(xml, "info")
        guard let info = infos.first(where: { (tag($0, "language").isEmpty ? "en" : tag($0, "language")).lowercased().hasPrefix("en") }) ?? infos.first else { return nil }
        var polygons: [[Coordinate]] = []
        for a in all(info, "area") {
            for poly in all(a, "polygon") {
                let ring = decode(poly).split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).compactMap { pair -> Coordinate? in
                    let v = pair.split(separator: ",").compactMap { Double($0) }
                    return v.count == 2 && v.allSatisfy({ $0.isFinite }) ? Coordinate(v[1], v[0]) : nil
                }
                if ring.count >= 3 { polygons.append(ring) }
            }
        }
        if polygons.isEmpty { return nil }
        let onset = tag(info, "onset").isEmpty ? tag(info, "effective") : tag(info, "onset")
        return Warning(event: tag(info, "event"), headline: tag(info, "headline"), onset: time(onset), expires: time(tag(info, "expires")),
                       description: tag(info, "description"), instruction: tag(info, "instruction"), web: tag(info, "web"), polygons: polygons)
    }
    private static func inRing(_ ring: [Coordinate], _ p: Coordinate) -> Bool {
        var inside = false, j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude) && p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude { inside.toggle() }
            j = i
        }
        return inside
    }
    /// The current warnings whose areas [line] enters, soonest first.
    static func alertsOn(_ warnings: [Warning], _ line: [Coordinate], now: Double = Date().timeIntervalSince1970 * 1000) -> [Warning] {
        if line.isEmpty { return [] }
        let step = max(1, line.count / 300)
        let pts = line.enumerated().filter { $0.offset % step == 0 || $0.offset == line.count - 1 }.map { $0.element }
        return warnings.filter { w in (w.expires == 0 || w.expires > now) && w.polygons.contains { r in pts.contains { inRing(r, $0) } } }.sorted { $0.onset < $1.onset }
    }
    private static var feed: [Warning]?, feedAt = 0.0
    /// MetService's current warnings (read at most every 10 minutes); nil when unreadable.
    static func warnings(_ callback: @escaping ([Warning]?) -> Void) {
        let now = Date().timeIntervalSince1970
        if let f = feed, now - feedAt < 600 { callback(f); return }
        get("\(site)/api/metservice") { data in
            let list: [Warning]? = data.flatMap { d in
                (try? JSONSerialization.jsonObject(with: d) as? [String: Any]).flatMap { $0["alerts"] as? [String] }?.compactMap(parseCap)
            }
            DispatchQueue.main.async { if let l = list { feed = l; feedAt = Date().timeIntervalSince1970 }; callback(list) }
        }
    }
    private static let nz = TimeZone(identifier: "Pacific/Auckland") ?? .current
    private static func clock(_ t: Double) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = nz; f.dateFormat = "EEE h:mm a"
        return f.string(from: Date(timeIntervalSince1970: t / 1000)).replacingOccurrences(of: ":00", with: "").replacingOccurrences(of: "AM", with: "am").replacingOccurrences(of: "PM", with: "pm")
    }
    /// "Thu 3 pm – Fri 9 am" (New Zealand time), or "Until …".
    static func span(_ w: Warning) -> String { w.onset > 0 && w.expires > 0 ? "\(clock(w.onset)) – \(clock(w.expires))" : w.expires > 0 ? "Until \(clock(w.expires))" : "" }
    static func title(_ w: Warning) -> String { w.event.isEmpty ? "Weather warning" : w.event.prefix(1).uppercased() + w.event.dropFirst().lowercased() }
    static func link(_ w: Warning) -> String { w.web.hasPrefix("https://") ? w.web : "https://www.metservice.com/warnings/home" }
    /// DOC or trail alerts that stop or endanger a walk: red, as MetService's warnings.
    static func major(_ text: String) -> Bool {
        text.range(of: "\\b(clos(ed|ure|ing)|inaccessible|impassable|evacuat|unsafe|danger|do not (walk|cross|enter|attempt)|washed out|swept away|missing bridge|bridge (is )?out)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // ---- The forecast ----
    struct Day { let t: Double; let lo: Int; let hi: Int; let rain: Int; let wind: Int; let from: String; let look: String }
    private static let compass = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    /// The relayed rows ([time, °C, wind m/s, from °, rain mm, hours, symbol]) as New Zealand days.
    static func days(_ rows: [[Any]], now: Double = Date().timeIntervalSince1970 * 1000) -> [Day] {
        final class Acc { let t: Double; var lo = Double.infinity, hi = -Double.infinity, rain = 0.0, wind = 0.0; var from: Double?; var symbols: [String] = []; var night: String?; var n = 0; init(_ t: Double) { self.t = t } }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = nz
        var order: [String] = [], out: [String: Acc] = [:]
        for r in rows {
            guard r.count >= 7, let ts = r[0] as? String else { continue }
            let t = time(ts); if t == 0 || t < now - 3_600_000 { continue }
            let date = Date(timeIntervalSince1970: t / 1000)
            let c = cal.dateComponents([.year, .month, .day, .hour], from: date)
            let key = "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)", h = c.hour ?? 12
            let d: Acc; if let e = out[key] { d = e } else { d = Acc(t); out[key] = d; order.append(key) }
            d.n += 1
            func num(_ i: Int) -> Double? { (r[i] as? NSNumber).map { $0.doubleValue }.flatMap { $0.isFinite ? $0 : nil } }
            if let v = num(1) { d.lo = min(d.lo, v); d.hi = max(d.hi, v) }
            if let v = num(4) { d.rain += v }
            if let w = num(2), w * 3.6 >= d.wind { d.wind = w * 3.6; d.from = num(3) }
            let symbol = r[6] as? String ?? ""
            if !symbol.isEmpty && (6...18).contains(h) { d.symbols.append(symbol) } else if !symbol.isEmpty && d.symbols.isEmpty { d.night = symbol }
        }
        return order.compactMap { out[$0] }.filter { $0.n >= 3 && $0.hi.isFinite }.map { d in
            let syms = d.symbols.isEmpty ? [d.night ?? ""] : d.symbols
            func has(_ p: String) -> Bool { syms.contains { $0.range(of: p, options: .regularExpression) != nil } }
            let cloudy = syms.filter { $0.range(of: "cloudy|fog", options: .regularExpression) != nil && !$0.contains("partly") }.count
            let look = has("thunder") ? "storm" : d.rain >= 1 && has("snow|sleet") ? "snow" : d.rain >= 1 ? "rain"
                : Double(cloudy) > Double(syms.count) / 2 ? "cloud" : has("partly|cloudy|fog") ? "part" : "sun"
            return Day(t: d.t, lo: Int(d.lo.rounded()), hi: Int(d.hi.rounded()), rain: Int(d.rain.rounded()), wind: Int((d.wind / 5).rounded()) * 5,
                       from: d.from.map { compass[Int(($0 / 45).rounded()) % 8] } ?? "", look: look)
        }
    }
    private static var forecasts: [String: (Double, [Day])] = [:]
    /// The forecast at [p] and height [alt] (m) as days; nil when unreadable.
    static func forecast(_ p: Coordinate, _ alt: Double, _ callback: @escaping ([Day]?) -> Void) {
        let lat = String(format: "%.3f", p.latitude), lon = String(format: "%.3f", p.longitude)
        let key = "\(lat),\(lon),\(Int((alt / 10).rounded()) * 10)"
        if let hit = forecasts[key], Date().timeIntervalSince1970 - hit.0 < 1800 { callback(hit.1); return }
        get("\(site)/api/weather?lat=\(lat)&lon=\(lon)&alt=\(Int(alt.rounded()))") { data in
            let list: [Day]? = data.flatMap { d in (try? JSONSerialization.jsonObject(with: d) as? [String: Any]).flatMap { $0["rows"] as? [[Any]] }.map { days($0) } }
            DispatchQueue.main.async { if let l = list { forecasts[key] = (Date().timeIntervalSince1970, l) }; callback(list) }
        }
    }
    struct Height { let name: String; let h: Double; let p: Coordinate }
    /// The heights to offer: the highest point, and the lowest (and a middle) when the walk climbs far.
    static func heights(_ samples: [NativeGeo.ProfilePoint]) -> [Height] {
        let known = samples.filter { $0.height != nil }
        guard let hi = known.max(by: { $0.height! < $1.height! }), let lo = known.min(by: { $0.height! < $1.height! }) else { return [] }
        let top = hi.height!, bottom = lo.height!
        if top - bottom < 400 { return [Height(name: "Highest", h: top, p: hi.point)] }
        var out = [Height(name: "Low", h: bottom, p: lo.point)]
        if top - bottom >= 900, let m = known.min(by: { abs($0.height! - (top + bottom) / 2) < abs($1.height! - (top + bottom) / 2) }) {
            out.append(Height(name: "Middle", h: m.height!, p: m.point))
        }
        out.append(Height(name: "High", h: top, p: hi.point))
        return out
    }
    static let looks = ["sun": "Sunny", "part": "Partly cloudy", "cloud": "Cloudy", "rain": "Rain", "snow": "Snow", "storm": "Thunderstorms"]
    static let icons = ["sun": "☀️", "part": "⛅", "cloud": "☁️", "rain": "🌧️", "snow": "🌨️", "storm": "⛈️"]
    /// "Today" for today's first row, else the weekday.
    static func dayName(_ t: Double, _ i: Int) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = nz
        let date = Date(timeIntervalSince1970: t / 1000)
        if i == 0 && cal.isDate(date, inSameDayAs: Date()) { return "Today" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = nz; f.dateFormat = "EEEE"
        return f.string(from: date)
    }

    private static func get(_ url: String, _ done: @escaping (Data?) -> Void) {
        guard let u = URL(string: url) else { done(nil); return }
        var r = URLRequest(url: u, timeoutInterval: 15); r.setValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: r) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            done(ok ? data : nil)
        }.resume()
    }
}
