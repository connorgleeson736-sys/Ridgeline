import ActivityKit
import AppIntents
import Foundation

/// The recording's Live Activity (the Lock Screen's card, and the Dynamic Island): what the
/// app (LiveCard) tells the card (RazorbackCard) to show. In both targets.
@available(iOS 16.1, *)
struct RecordingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The hut or end ahead and what is left to it, or "Recording" and the grid reference.
        var title: String, note: String
        /// Heights as 0–100 (RecordingCard), walked up to [done].
        var graph: [Int], done: Double
        var paused: Bool
        /// The clock runs by itself from [started]; paused, it stands at [elapsed].
        var started: Date, elapsed: String
        var distance: String, climbed: String, height: String
        // Optional: a card put up by a version without them still reads.
        /// A route is being followed: the graph's part ahead is in red, else the walk so far.
        var following: Bool?
        /// The map may show (nil: the Lock Screen may not say where you are), rather than the graph.
        var showsMap: Bool?
        /// The map's file (CardFiles), and how far it shows; [missing]: no NZ Topo on the phone here.
        var map: String?, span: String?, missing: Bool?
        /// The zoom button is in the map's right corner, off the route.
        var zoomRight: Bool?
    }
    /// The card's links into the app. No scheme is registered: iOS hands an activity's own links
    /// to its app, and no other app can open them.
    static let open = URL(string: "razorback-card://open")!
    static let pause = URL(string: "razorback-card://pause")!
    static let resume = URL(string: "razorback-card://resume")!
    static let swap = URL(string: "razorback-card://swap")!
    static let zoom = URL(string: "razorback-card://zoom")!
}

/// The card's Pause, without opening the app (iOS 17; before that, a link that opens it). It
/// runs in the app, which is awake while it records. Resume opens the app: iOS only lets an
/// app allowed location "while using" start GPS from in front.
@available(iOS 17.0, *)
struct PauseRecording: LiveActivityIntent {
    static var title: LocalizedStringResource = "Pause recording"
    static var isDiscoverable: Bool { false }
    func perform() async throws -> some IntentResult {
        #if !CARD_EXTENSION
        await LiveCard.shared.pauseFromCard()
        #endif
        return .result()
    }
}

/// The card's map or its elevation, without opening the app (iOS 17; before that, a link).
@available(iOS 17.0, *)
struct SwapCard: LiveActivityIntent {
    static var title: LocalizedStringResource = "Map or elevation"
    static var isDiscoverable: Bool { false }
    func perform() async throws -> some IntentResult {
        #if !CARD_EXTENSION
        await LiveCard.shared.swapFromCard()
        #endif
        return .result()
    }
}

/// How far the card's map shows: the next of CardMap's steps.
@available(iOS 17.0, *)
struct ZoomCard: LiveActivityIntent {
    static var title: LocalizedStringResource = "Zoom the map"
    static var isDiscoverable: Bool { false }
    func perform() async throws -> some IntentResult {
        #if !CARD_EXTENSION
        await LiveCard.shared.zoomFromCard()
        #endif
        return .result()
    }
}
