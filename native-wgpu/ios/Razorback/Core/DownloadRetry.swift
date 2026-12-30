import Foundation

/// Which failures a download waits out, and for how long (DownloadKeeper.kt's DownloadRetry).
enum DownloadRetry {
    /// Seconds before the next try after [tries] failed ones, or nil: trying again will not help.
    /// [status]: the server's answer; nil with [network] when none came (no signal, a timeout).
    static func wait(status: Int?, network: Bool, _ tries: Int) -> Double? {
        switch status {
        // Too many requests: the server's own pace.
        case 429?: return tries < 10 ? Double(min(300, 30 << min(tries, 4))) : nil
        case 0?, 408?, 500?, 502?, 503?, 504?: return tries < 5 ? Double(min(60, 3 << tries)) : nil
        case .some: return nil
        // No signal, a dropped connection, a timeout: up to about an hour of waiting.
        case nil: return network ? (tries < 65 ? Double(min(60, 3 << min(tries, 5))) : nil) : (tries < 2 ? 2 : nil)
        }
    }
}
/// Which of two position reports to believe, and when the map has left them (LocationRules).
enum LocationRules {
    /// Seconds a fix is shown before whatever comes next replaces it.
    static let STALE = 12.0
    /// [next] over [last] (accuracy in metres, [age] in seconds between them): a rough position
    /// does not pull the dot off a recent good one.
    static func better(_ last: Double, _ next: Double, _ age: Double) -> Bool { age >= 0 && (age > STALE || next <= max(15, last * 1.3)) }
    /// The map no longer sits on the location: moved this far off (points on screen).
    static let LEFT = 36.0
}
