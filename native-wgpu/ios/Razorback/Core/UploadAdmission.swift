import Foundation

/// How many tile uploads a frame takes (UploadAdmission.kt). Actual upload cost feeds
/// the next decision; GPU backlog gates submission independently because submission
/// time is not GPU execution time. Times in nanoseconds.
final class UploadAdmission {
    enum Kind: Int { case combined = 0, geometry = 1, image = 2 }
    static let IDLE_ALLOWANCE: Int64 = 4_000_000
    private var costs: [Double] = [2_000_000, 250_000, 1_750_000]
    private var renderCost = 2_000_000.0
    private var lastMovingImage = Int64.min / 2
    /// While the camera is still, a frame only presents refinement: there is no motion
    /// whose cadence an upload could disturb, so the full idle allowance applies.
    func allowance(_ gesturing: Bool, _ frameNanos: Int64 = 16_666_667, _ lateness: Int64 = 0, stationary: Bool = false) -> Int64 {
        if stationary && !gesturing { return UploadAdmission.IDLE_ALLOWANCE }
        let slack = max(0, Int64(Double(frameNanos) - renderCost - Double(max(0, lateness)) - 2_000_000))
        return min(gesturing ? 2_000_000 : UploadAdmission.IDLE_ALLOWANCE, slack)
    }
    func allows(_ kind: Kind, _ elapsed: Int64, _ count: Int, _ bytes: Int, _ nextBytes: Int, _ allowance: Int64, _ backlog: Int, urgent: Bool = false, starvedIdle: Bool = false) -> Bool {
        backlog < 2 && count < 4 && bytes + nextBytes <= 650 * 1024 &&
            (count == 0 && (urgent || starvedIdle) || allowance > 0 && Double(elapsed) + costs[kind.rawValue] <= Double(allowance))
    }
    func uploaded(_ kind: Kind, _ nanos: Int64) { costs[kind.rawValue] = costs[kind.rawValue] * 0.5 + Double(max(1, nanos)) * 0.5 }
    func rendered(_ nanos: Int64) { renderCost = renderCost * 0.8 + Double(max(1, nanos)) * 0.2 }
    /// Minimum refinement while the camera moves or a gesture is active: terrain up to two
    /// a frame within 2 ms of upload time; imagery one a frame within 4 ms, or where one
    /// costs more, one every 100 ms. GPU backlog, 4 uploads and 650 KiB a frame always apply.
    func movementMinimum(_ kind: Kind, _ elapsed: Int64, _ count: Int, _ bytes: Int, _ nextBytes: Int, _ backlog: Int, _ geometryThisFrame: Int, _ imagesThisFrame: Int, _ now: Int64) -> Bool {
        if backlog >= 2 || count >= 4 || bytes + nextBytes > 650 * 1024 { return false }
        let cost = costs[kind.rawValue]
        if kind == .geometry { return geometryThisFrame < 2 && Double(elapsed) + cost <= 2_000_000 }
        return imagesThisFrame == 0 && (Double(elapsed) + cost <= 4_000_000 || now - lastMovingImage >= 100_000_000)
    }
    func movementUploaded(_ kind: Kind, _ now: Int64) { if kind != .geometry { lastMovingImage = now } }
}
