import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// RecordingTest, ported: a recording's times and heights, its GPX, and round axis numbers.
final class RecordingTests: XCTestCase {
    private func at(_ i: Int) -> Coordinate { Coordinate(170.10 + Double(i) * 0.001, -43.70) } // about 80 m a step
    private func fix(_ i: Int, _ seconds: Int64, height: Double? = 700, gap: Bool = false) -> TrackFix {
        TrackFix(point: at(i), altitude: height, time: 1_700_000_000_000 + seconds * 1000, accuracy: 5, gap: gap)
    }
    private func log(_ fixes: [TrackFix], _ elapsed: Int64 = 600_000) -> TrackLog {
        TrackLog(started: 1_700_000_000_000, elapsed: elapsed, fixes: fixes, mark: TrackLog.markOf(fixes.map { $0.point }))
    }
    func testTheDrawnLineStaysShortAndTrue() {
        let fixes = (0..<5000).map { i in TrackFix(point: Coordinate(170.1 + Double(i) * 0.00005, -43.7 + sin(Double(i) / 40) * 0.0005), altitude: nil, time: Int64(1000 + i), accuracy: 5, gap: false) }
        var line = RecordedLine(), drawn: [Coordinate] = []
        for n in stride(from: 1, through: fixes.count, by: 7) { drawn = line.of(Array(fixes[0..<n])) }
        drawn = line.of(fixes)
        XCTAssertLessThan(drawn.count, 1900)
        XCTAssertEqual(fixes.first!.point, drawn.first); XCTAssertEqual(fixes.last!.point, drawn.last)
        func length(_ l: [Coordinate]) -> Double { zip(l, l.dropFirst()).reduce(0) { $0 + FieldGeo.meters($1.0, $1.1) } }
        XCTAssertEqual(length(fixes.map { $0.point }), length(drawn), accuracy: length(drawn) * 0.02)
        XCTAssertEqual([at(0), at(1)], line.of([fix(0, 0), fix(1, 60)])) // a new recording starts again
    }
    func testMovingTimeLeavesOutRests() {
        let l = log([fix(0, 0), fix(1, 60), fix(2, 120), fix(3, 1320), fix(4, 1380)], 1_380_000)
        XCTAssertEqual(180_000, l.moving); XCTAssertEqual(4 * FieldGeo.meters(at(0), at(1)), l.distance, accuracy: 0.5)
        XCTAssertEqual("1 h 01 min", TrackLog.time(3_660_000)); XCTAssertEqual("48 min", TrackLog.time(48 * 60_000))
    }
    func testSpeedIsEvenAndNeverAcrossAPause() throws {
        let step = FieldGeo.meters(at(0), at(1))
        // 80 m a minute; a 20-minute rest over one step; a pause; then 80 m in 10 s.
        let s = TrackLog.speeds([fix(0, 0), fix(1, 60), fix(2, 1260), fix(3, 1320), fix(9, 1400, gap: true), fix(10, 1410)])
        let expected: [Double] = [step / 60, 2 * step / 1260, step / 10, step / 10]
        for (i, want) in zip([0, 1, 4, 5], expected) { XCTAssertEqual(want, try XCTUnwrap(s[i]), accuracy: 0.01) }
        XCTAssertNil(TrackLog.speeds([fix(0, 0), fix(1, 60, gap: true)])[1])
        // A fix a second at 1.5 m/s, the GPS a little out along the way: still about 1.5.
        let noisy: [TrackFix] = (0...300).map { (i: Int) -> TrackFix in
            let along: Double = Double(i) * 1.5 + (i % 4 < 2 ? 0.3 : -0.3)
            return TrackFix(point: Coordinate(170.1, -43.7 + along / 111_195), altitude: 700, time: Int64(i) * 1000, accuracy: 5)
        }
        for v in TrackLog.speeds(noisy)[20..<280] { XCTAssertEqual(1.5, try XCTUnwrap(v), accuracy: 0.12) }
        let p = TrackLog.profile(noisy)
        XCTAssertEqual(try XCTUnwrap(p[50].speed), try XCTUnwrap(NativeGeo.profileAt(p, p[50].distance)?.speed), accuracy: 0.001)
    }
    func testThePauseIsNotWalked() {
        let l = log([fix(0, 0), fix(1, 60), fix(5, 90, gap: true), fix(6, 150)])
        XCTAssertEqual(120_000, l.moving); XCTAssertEqual(2 * FieldGeo.meters(at(0), at(1)), l.distance, accuracy: 0.5)
    }
    func testFileKeepsEverythingAndSkipsACutOffLine() throws {
        let l = log([fix(0, 0), fix(1, 60, height: nil), fix(2, 120, gap: true)])
        let back = try XCTUnwrap(TrackLog.decode(l.encode() + "170.1,-43."))
        XCTAssertEqual(3, back.fixes.count); XCTAssertNil(back.fixes[1].altitude); XCTAssertTrue(back.fixes[2].gap)
        XCTAssertEqual(l.fixes[2].time, back.fixes[2].time); XCTAssertEqual(l.elapsed, back.elapsed)
        XCTAssertTrue(back.matches(l.fixes.map { $0.point })); XCTAssertFalse(back.matches([at(0), at(1)]))
        XCTAssertNil(TrackLog.decode("170.1,-43.7,,1,5"))
    }
    func testGpxHasHeightsTimesAndASegmentAStretch() throws {
        let l = log([fix(0, 0), fix(1, 60), fix(2, 120, gap: true), fix(3, 180)])
        let text = String(decoding: l.gpx("A & B"), as: UTF8.self)
        XCTAssertTrue(text.contains("<ele>700.0</ele><time>2023-11-14T22:13:20Z</time>"), text)
        XCTAssertEqual(3, text.components(separatedBy: "<trkseg>").count); XCTAssertTrue(text.contains("A &amp; B"))
        let back = try GpxCodec.decode(Data(text.utf8), "x.gpx")
        XCTAssertEqual("A & B", back.name); XCTAssertEqual(l.fixes.map { $0.point }, back.points)
    }
    func testTheProfileKeepsTheRecordingsHeightsAndTimes() throws {
        let step = FieldGeo.meters(at(0), at(1))
        let l = log([fix(0, 0, height: 700), fix(1, 60, height: 701), fix(3, 600, height: 703, gap: true), fix(4, 660, height: 704)])
        // While recording: what was walked, without the way across the pause.
        let live = TrackLog.profile(l.fixes)
        XCTAssertEqual(2 * step, live.last!.distance, accuracy: 0.5); XCTAssertEqual(704, live.last!.height!, accuracy: 0.01)
        // Saved: along the route's own line, pause and all.
        let saved = try XCTUnwrap(l.profile(1000))
        XCTAssertEqual(1000, saved.last!.distance, accuracy: 0.001); XCTAssertEqual(l.fixes.map { $0.time }, saved.map { $0.time! })
        let half = try XCTUnwrap(NativeGeo.profileAt(saved, saved[1].distance / 2))
        XCTAssertEqual(Double(l.fixes[0].time + 30_000), Double(half.time!), accuracy: 2); XCTAssertEqual(700.5, half.height!, accuracy: 0.01)
        XCTAssertNil(log([fix(0, 0, height: nil), fix(1, 60, height: nil), fix(2, 120)]).profile(100))
    }
    func testHeightsAreEvenedOutButASlopeStaysOne() {
        // 2 m a fix, climbing 1 in 5, the GPS a metre out either way.
        let fixes: [TrackFix] = (0...200).map { (i: Int) -> TrackFix in
            let latitude: Double = -43.7 + Double(i) * 0.000018, wander: Double = i % 2 == 0 ? 1 : -1
            let height: Double = 500 + Double(i) * 0.4 + wander
            return TrackFix(point: Coordinate(170.1, latitude), altitude: height, time: Int64(1000 * i), accuracy: 5, gap: false)
        }
        let p = TrackLog.profile(fixes)
        XCTAssertEqual(501, p.first!.height!, accuracy: 0.01)
        for i in 20...180 { XCTAssertEqual(500 + Double(i) * 0.4, p[i].height!, accuracy: 0.2) }
        XCTAssertEqual(80, TrackLog(started: 0, elapsed: 1, fixes: fixes, mark: 0).ascent, accuracy: 6)
    }
    func testClimbsCountOnceTheyAreReal() {
        let l = log([fix(0, 0, height: 700), fix(1, 60, height: 703), fix(2, 120, height: 710), fix(3, 180, height: 708), fix(4, 240, height: 700)])
        XCTAssertEqual(10, l.ascent, accuracy: 0.001); XCTAssertEqual(10, l.descent, accuracy: 0.001); XCTAssertEqual(710, l.highest)
    }
    func testAnEditedLineKeepsWhatWasRecordedThere() throws {
        let l = log([fix(0, 0), fix(1, 60), fix(2, 120, height: 702)]), moved = Coordinate(170.1015, -43.701)
        let text = String(decoding: try XCTUnwrap(l.gpx("Walk", [at(0), moved, at(2)])), as: UTF8.self)
        XCTAssertEqual(3, text.components(separatedBy: "<time>").count); XCTAssertTrue(text.contains("<ele>702.0</ele><time>2023-11-14T22:15:20Z</time>"), text)
        XCTAssertFalse(String(decoding: try XCTUnwrap(l.gpx("Back", [at(2), at(1), at(0)])), as: UTF8.self).contains("<time>")); XCTAssertNil(l.gpx("Elsewhere", [moved]))
    }
    func testPaceReads() { XCTAssertEqual("12:30 /km", TrackLog.pace(1000 / 750.0)) }
    func testAxisNumbersAreRound() {
        XCTAssertEqual([0, 1000, 2000, 3000], Axis.ticks(0, 3940, 4)); XCTAssertEqual([2000, 2250, 2500], Axis.ticks(1900, 2510, 3).filter { $0 >= 2000 })
        XCTAssertEqual("1.5", Axis.kilometres(1500, 500)); XCTAssertEqual("2", Axis.kilometres(2000, 1000)); XCTAssertEqual("0.25", Axis.kilometres(250, 250))
        XCTAssertTrue(Axis.ticks(5, 5, 3).isEmpty)
    }
    func testDownloadsWaitOutWhatPasses() {
        XCTAssertTrue(DownloadPace.allows(999, 0)); XCTAssertFalse(DownloadPace.allows(1000, 0))
        XCTAssertTrue(DownloadPace.allows(3499, 30)); XCTAssertFalse(DownloadPace.allows(3500, 30)); XCTAssertFalse(DownloadPace.allows(DownloadPace.PER_MINUTE, 90))
        XCTAssertEqual(30, DownloadRetry.wait(status: 429, network: false, 0)); XCTAssertEqual(300, DownloadRetry.wait(status: 429, network: false, 9))
        XCTAssertNil(DownloadRetry.wait(status: 404, network: false, 0)); XCTAssertNil(DownloadRetry.wait(status: 403, network: false, 0))
        XCTAssertEqual(3, DownloadRetry.wait(status: 503, network: false, 0)); XCTAssertNil(DownloadRetry.wait(status: 503, network: false, 5))
        XCTAssertEqual(60, DownloadRetry.wait(status: nil, network: true, 20)); XCTAssertNil(DownloadRetry.wait(status: nil, network: true, 65))
        XCTAssertNil(DownloadRetry.wait(status: nil, network: false, 2))
    }
    func testRoughFixesDoNotMoveTheDot() {
        XCTAssertFalse(LocationRules.better(5, 900, 1)); XCTAssertTrue(LocationRules.better(900, 5, 1)); XCTAssertTrue(LocationRules.better(5, 900, 20))
        XCTAssertTrue(LocationRules.better(5, 12, 1)); XCTAssertFalse(LocationRules.better(5, 5, -1))
    }
}
