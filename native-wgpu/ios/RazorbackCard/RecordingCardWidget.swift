import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RazorbackCardBundle: WidgetBundle {
    var body: some Widget { RecordingCardWidget() }
}

/// The walk being recorded, on the Lock Screen and in the Dynamic Island: what is left of the
/// route, an NZ Topo map or its elevation (what is ahead in red) and the walk's figures.
struct RecordingCardWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivity.self) { context in
            Group {
                if let map = context.state.picture { MapCard(state: context.state, map: map) } else { GraphCard(state: context.state) }
            }
            .foregroundColor(.white)
            .activityBackgroundTint(Color(red: 0.07, green: 0.08, blue: 0.09).opacity(0.86))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(RecordingActivity.open)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Kea(size: 34, corner: 9).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) { PauseButton(state: context.state).padding(.trailing, 4) }
                DynamicIslandExpandedRegion(.center) { Heading(state: context.state) }
                DynamicIslandExpandedRegion(.bottom) {
                    // The opened island is at most 160 pt high, with round corners.
                    if let map = context.state.picture {
                        HStack(spacing: 10) {
                            MapPicture(state: context.state, map: map).frame(height: 84).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            FourFigures(state: context.state).frame(width: 112)
                        }.padding(.horizontal, 6)
                    } else {
                        VStack(spacing: 1) {
                            if !context.state.graph.isEmpty { Elevation(state: context.state).frame(height: 24) }
                            Figures(state: context.state, small: true)
                        }.padding(.horizontal, 10)
                    }
                }
            } compactLeading: { Kea(size: 22, corner: 6)
            } compactTrailing: {
                Text(context.state.distance).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundColor(context.state.paused ? .gray : .orange)
            } minimal: { Kea(size: 22, corner: 6) }
            .widgetURL(RecordingActivity.open)
        }
    }
}

private let red = Color(red: 0.91, green: 0.25, blue: 0.17)

private extension RecordingActivity.ContentState {
    /// The map, where it is chosen and drawn.
    var picture: UIImage? { showsMap == true ? map.flatMap(CardFiles.map).flatMap { UIImage(contentsOfFile: $0.path) } : nil }
}

/// The map as large as the card's 160 points allow, edge to edge, with the figures beside it.
private struct MapCard: View {
    let state: RecordingActivity.ContentState, map: UIImage
    var body: some View {
        HStack(spacing: 0) {
            MapPicture(state: state, map: map).frame(height: CardFiles.height).clipped()
            VStack(alignment: .leading, spacing: 0) {
                // Little room for words: the button already says it is paused.
                Text(state.title == "Recording paused" ? "Paused" : state.title).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                if !state.note.isEmpty { Text(state.note.replacingOccurrences(of: "Paused · ", with: "")).font(.system(size: 12)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.7) }
                Spacer(minLength: 2)
                FourFigures(state: state)
                Spacer(minLength: 4)
                HStack(spacing: 7) {
                    SwapButton { capsule("mountain.2.fill", Color.white.opacity(0.18)) }.accessibilityLabel("Show the elevation")
                    PauseButton(state: state, wide: true)
                }
            }
            .padding(.leading, 11).padding(.trailing, 12).padding(.vertical, 11)
            .frame(width: CardFiles.figures, height: CardFiles.height, alignment: .leading)
        }
    }
}

private struct GraphCard: View {
    let state: RecordingActivity.ContentState
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 10) {
                Kea(size: 34, corner: 9); Heading(state: state)
                if state.showsMap != nil && state.missing != true {
                    SwapButton { Image(systemName: "map.fill").font(.system(size: 15, weight: .bold)).foregroundColor(.white).frame(width: 36, height: 36).background(Circle().fill(Color.white.opacity(0.18))) }
                        .accessibilityLabel("Show the map")
                }
                PauseButton(state: state)
            }
            if !state.graph.isEmpty {
                Elevation(state: state).frame(height: 48).overlay(alignment: .topLeading) {
                    if state.missing == true { Text("No NZ Topo map saved here").font(.system(size: 11)).opacity(0.75).padding(.leading, 6) }
                }
            }
            Figures(state: state)
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
    }
}

/// The app's picture of the map, filling its space, with the zoom button on it.
private struct MapPicture: View {
    let state: RecordingActivity.ContentState, map: UIImage
    @Environment(\.isLuminanceReduced) private var dimmed
    var body: some View {
        Color.clear
            .overlay(Image(uiImage: map).resizable().aspectRatio(contentMode: .fill).opacity(dimmed ? 0.5 : 1))
            .clipped()
            .accessibilityElement().accessibilityLabel("Map of where you are")
            .overlay(alignment: state.zoomRight == true ? .bottomTrailing : .bottomLeading) {
                ZoomButton {
                    HStack(spacing: 4) { Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .bold)); Text(state.span ?? "").font(.system(size: 13, weight: .semibold)) }
                        .foregroundColor(Color(white: 0.13)).padding(.horizontal, 10).frame(height: 32)
                        .background(Capsule().fill(Color.white.opacity(0.94)).shadow(color: .black.opacity(0.3), radius: 1.5))
                }
                .accessibilityLabel("Map shows \(state.span ?? ""). Change").padding(7)
            }
    }
}

/// The card's own buttons act on it (iOS 17), or before that open the app to.
private struct SwapButton<L: View>: View {
    @ViewBuilder let label: () -> L
    var body: some View {
        if #available(iOS 17.0, *) { Button(intent: SwapCard(), label: label).buttonStyle(.plain) } else { Link(destination: RecordingActivity.swap, label: label) }
    }
}
private struct ZoomButton<L: View>: View {
    @ViewBuilder let label: () -> L
    var body: some View {
        if #available(iOS 17.0, *) { Button(intent: ZoomCard(), label: label).buttonStyle(.plain) } else { Link(destination: RecordingActivity.zoom, label: label) }
    }
}
private func capsule(_ symbol: String, _ colour: Color) -> some View {
    Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundColor(.white).frame(maxWidth: .infinity).frame(height: 34).background(Capsule().fill(colour))
}

private struct Kea: View {
    let size: CGFloat, corner: CGFloat
    var body: some View {
        Image("Kea").resizable().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)).accessibilityHidden(true)
    }
}

private struct Heading: View {
    let state: RecordingActivity.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(state.title).font(.system(size: 16, weight: .bold)).lineLimit(1)
            if !state.note.isEmpty { Text(state.note).font(.system(size: 13)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.8) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Pause on the card itself (iOS 17), else by opening the app; Resume always opens it.
private struct PauseButton: View {
    let state: RecordingActivity.ContentState
    var wide = false
    var body: some View {
        if state.paused { Link(destination: RecordingActivity.resume) { round("play.fill") }.accessibilityLabel("Resume recording") }
        else if #available(iOS 17.0, *) { Button(intent: PauseRecording()) { round("pause.fill") }.buttonStyle(.plain).accessibilityLabel("Pause recording") }
        else { Link(destination: RecordingActivity.pause) { round("pause.fill") }.accessibilityLabel("Pause recording") }
    }
    @ViewBuilder private func round(_ symbol: String) -> some View {
        if wide { capsule(symbol, red) }
        else { Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundColor(.white).frame(width: 36, height: 36).background(Circle().fill(red)) }
    }
}

private struct Figures: View {
    let state: RecordingActivity.ContentState
    var small = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            figure("Time") { Clock(state: state) }
            figure("Distance") { Text(state.distance) }
            figure("Climbed") { Text(state.climbed) }
            figure("Height") { Text(state.height) }
        }
    }
    private func figure<V: View>(_ label: String, @ViewBuilder _ value: @escaping () -> V) -> some View { Figure(label: label, small: small, value: value) }
}
private struct Figure<V: View>: View {
    let label: String
    var small = false
    @ViewBuilder let value: () -> V
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: small ? 10.5 : 11.5)).opacity(0.7).lineLimit(1)
            value().font(.system(size: small ? 13.5 : 15, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
private struct Clock: View {
    let state: RecordingActivity.ContentState
    var body: some View {
        if state.paused { Text(state.elapsed) }
        else { Text(timerInterval: state.started...state.started.addingTimeInterval(30 * 86_400), countsDown: false) }
    }
}
/// The figures two by two, beside the map.
private struct FourFigures: View {
    let state: RecordingActivity.ContentState
    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) { Figure(label: "Time", small: true) { Clock(state: state) }; Figure(label: "Distance", small: true) { Text(state.distance) } }
            HStack(spacing: 6) { Figure(label: "Climbed", small: true) { Text(state.climbed) }; Figure(label: "Height", small: true) { Text(state.height) } }
        }
    }
}

private struct Elevation: View {
    let state: RecordingActivity.ContentState
    var body: some View {
        Canvas { context, size in
            let heights = state.graph.map { CGFloat($0) }, last = heights.count - 1
            guard last > 0 else { return }
            let side: CGFloat = 6.5, top: CGFloat = 7, foot = size.height - 6
            func x(_ i: CGFloat) -> CGFloat { side + (size.width - 2 * side) * i / CGFloat(last) }
            func y(_ v: CGFloat) -> CGFloat { foot - (foot - top) * v / 100 }
            func value(_ i: CGFloat) -> CGFloat {
                let a = min(max(Int(i), 0), last), b = min(a + 1, last)
                return heights[a] + (heights[b] - heights[a]) * (i - CGFloat(a))
            }
            let at = CGFloat(min(max(state.done, 0), 1)) * CGFloat(last)
            func draw(_ from: CGFloat, _ to: CGFloat, _ line: Color, _ fill: Color, _ width: CGFloat) {
                if to - from < 0.01 { return }
                var path = Path()
                path.move(to: CGPoint(x: x(from), y: y(value(from))))
                for i in 0...last where CGFloat(i) > from && CGFloat(i) < to { path.addLine(to: CGPoint(x: x(CGFloat(i)), y: y(heights[i]))) }
                path.addLine(to: CGPoint(x: x(to), y: y(value(to))))
                var under = path
                under.addLine(to: CGPoint(x: x(to), y: size.height)); under.addLine(to: CGPoint(x: x(from), y: size.height)); under.closeSubpath()
                context.fill(under, with: .color(fill))
                context.stroke(path, with: .color(line), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            // As the map: what is ahead in red, walked in grey; with no route, the walk so far in red.
            if state.following == false { draw(0, at, red, red.opacity(0.24), 2.4) }
            else {
                draw(0, at, .white.opacity(0.45), .white.opacity(0.09), 1.8)
                draw(at, CGFloat(last), red, red.opacity(0.24), 2.4)
            }
            let c = CGPoint(x: x(at), y: y(value(at)))
            context.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(red))
            context.fill(Path(ellipseIn: CGRect(x: c.x - 3.3, y: c.y - 3.3, width: 6.6, height: 6.6)), with: .color(.white))
        }.accessibilityLabel("Elevation of your walk")
    }
}
