// The Live Activity's face, one of four views: the line being sung with the next one under it, the
// tracks up next, the control menu, a tab bar over Controls, Queue and Timer, or the strip, one row of where
// the song plays from, repeat's three modes and the like. A tap reaches the
// tweak as an intent and the new state takes over a second to render, so every on/off control is a
// Toggle, whose look the system flips the moment it is tapped, and what only changes after the render
// is marked invalidatable. iOS clips a lock screen Live Activity at 160 points, so every view is kept
// under it. Built with the tweak's LiveActivityShared.swift by scripts/build-extension.sh.
import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

private let green = Color(red: 0.12, green: 0.84, blue: 0.38)
private let idle = Color.white.opacity(0.08)

// The accent, Spotify's green or what the page's Colors puts in its place (accentOf), set at the card's
// root and each of the island's, so the views under them read it.
private struct AccentKey: EnvironmentKey {
    static let defaultValue = green
}

private extension EnvironmentValues {
    var accent: Color {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

private typealias State = SGLyricsAttributes.ContentState
private typealias Tab = SGLyricsAttributes.Tab

private extension State {
    // Whether a line is being sung. The tweak sends a note before the first line and in a break (LiveActivity.x), and
    // nothing for a track without timed lyrics.
    var hasLine: Bool { !line.isEmpty && line != "♪" }
}

@main
struct SGLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        SGLyricsLiveActivity()
        if #available(iOS 18.0, *) {
            SGLyricsWatchLiveActivity()
            SGLikeControl()
            SGDJControl()
            SGSingControl()
            SGSleepTimerControl()
        }
    }
}

private func color(hex: String?) -> Color? {
    guard let hex, hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
    return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                 blue: Double(value & 0xFF) / 255)
}

// The cover's color, RRGGBB, as the card's background, the old translucent black without one; under Plain
// nil, the system's own background; under Glass clear, the lock screen's glass with the wallpaper through it.
private func tint(_ state: State) -> Color? {
    if state.colors == 2 { return nil }
    if state.colors == 3 { return .clear }
    return color(hex: state.tint) ?? Color.black.opacity(0.75)
}

// The page's Accent as the tweak sends it, RRGGBB; without one Colors' own: Spotify's green, under Glass too, and
// under Plain white. Under Artwork with Accent on Auto the tweak sends the cover's color, lightened to keep 4.5:1.
private func accentOf(_ state: State) -> Color {
    if let accent = color(hex: state.accent) { return accent }
    return state.colors == 2 ? .white : green
}

private extension View {
    func accented(_ state: State) -> some View {
        environment(\.accent, accentOf(state))
    }
}

private enum CoverImageCache {
    private static let lock = NSLock()
    private static var lastData: Data?
    private static var lastImage: UIImage?

    static func image(for data: Data?) -> UIImage? {
        guard let data else { return nil }
        lock.lock()
        if let lastData, lastData == data, let lastImage {
            lock.unlock()
            return lastImage
        }
        lock.unlock()
        let decoded = UIImage(data: data)
        if let decoded {
            lock.lock()
            lastData = data
            lastImage = decoded
            lock.unlock()
        }
        return decoded
    }
}

private func coverImage(_ state: State) -> UIImage? {
    CoverImageCache.image(for: state.cover)
}

// The cover, a few dozen pixels a side and drawn larger, so it reads as the cover and not as a picture of it.
private struct Cover: View {
    let image: UIImage
    let side: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side / 6, style: .continuous))
            .accessibilityLabel("Album artwork")
    }
}

// The compact and minimal Dynamic Island's leading view, which Apple Watch and CarPlay show too: the
// cover, or a note before it is read.
private struct Badge: View {
    let state: State
    @Environment(\.accent) private var accent

    var body: some View {
        if let image = coverImage(state) {
            Cover(image: image, side: 22)
        } else {
            Image(systemName: "music.note")
                .foregroundStyle(accent)
        }
    }
}

extension SGLyricsAttributes.Tab {
    var symbol: String {
        switch self {
        case .controls: "slider.horizontal.3"
        case .queue: "list.bullet"
        case .timer: "moon.zzz"
        }
    }

    var title: String {
        switch self {
        case .controls: "Controls"
        case .queue: "Queue"
        case .timer: "Timer"
        }
    }
}

struct SGLyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        lyricsActivity(SGLyricsAttributes.self) { FamilyView(state: $0) }
    }
}

// The same activity from iOS 18, with its own small layout on Apple Watch and in CarPlay.
@available(iOS 18.0, *)
struct SGLyricsWatchLiveActivity: Widget {
    var body: some WidgetConfiguration {
        lyricsActivity(SGLyricsWatchAttributes.self) { FamilyAwareView(state: $0) }
            .supplementalActivityFamilies([.small])
    }
}

private func lyricsActivity<A: ActivityAttributes, Card: View>(
    _: A.Type, @ViewBuilder card: @escaping (State) -> Card
) -> ActivityConfiguration<A> where A.ContentState == State {
    ActivityConfiguration(for: A.self) { context in
        card(context.state)
            .accented(context.state)
            .foregroundStyle(.white)
            .activityBackgroundTint(tint(context.state))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(contextURL(context.state))
    } dynamicIsland: { context in
        DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                Image(systemName: "music.note")
                    .foregroundStyle(accentOf(context.state))
                    .padding(.leading, 6)
            }
            DynamicIslandExpandedRegion(.trailing) {
                Group {
                    if let end = runningTimer(context.state) {
                        Countdown(end: end)
                    } else {
                        PlayingSymbol(state: context.state)
                    }
                }
                .padding(.trailing, 6)
                .accented(context.state)
            }
            DynamicIslandExpandedRegion(.bottom) {
                Group {
                    if context.state.view == .panel {
                        Summary(state: context.state)
                    } else {
                        ContentView(state: context.state, upNext: 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                // The island is always black, whatever the card's tint.
                .foregroundStyle(.white)
                .accented(context.state)
            }
        } compactLeading: {
            Badge(state: context.state)
                .accented(context.state)
        } compactTrailing: {
            Group {
                if let end = runningTimer(context.state) {
                    Countdown(end: end)
                        .frame(maxWidth: 44)
                } else {
                    ProgressRing(state: context.state)
                }
            }
            .accented(context.state)
        } minimal: {
            Badge(state: context.state)
                .accented(context.state)
        }
    }
}

@available(iOS 18.0, *)
private struct FamilyAwareView: View {
    let state: State
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small: SmallView(state: state)
        default: FamilyView(state: state)
        }
    }
}

// Apple Watch's Smart Stack and CarPlay: the cover and the line, or the track while the view is not
// the lyrics, and the bar under them. Nothing to tap, since a tap there opens Spotify on the iPhone.
private struct SmallView: View {
    let state: State

    private var lines: (String, String) {
        if state.view == .lyrics, state.hasLine {
            return (state.line, state.translation.flatMap { $0.isEmpty ? nil : $0 } ?? state.nextLine)
        }
        return (state.title, state.artist)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if let image = coverImage(state) {
                    Cover(image: image, side: 32)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(lines.0)
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .direction(of: lines.0)
                    if !lines.1.isEmpty {
                        Text(lines.1)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .direction(of: lines.1)
                    }
                }
            }
            ProgressBar(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}

// The lock screen's card, and StandBy's: the cover beside what the view shows, and the bar under both.
// The control menu uses the whole width, so it goes without the cover.
private struct FamilyView: View {
    let state: State

    var body: some View {
        if state.view == .strip {
            StripView(state: state)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: state.view == .panel ? 6 : 10) {
            HStack(alignment: .center, spacing: 12) {
                if state.view != .panel, let image = coverImage(state) {
                    Cover(image: image, side: 52)
                }
                ContentView(state: state, upNext: 3)
            }
            ProgressBar(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, state.view == .panel ? 12 : 16)
        .padding(.vertical, state.view == .panel ? 8 : 12)
        // The tallest view, the menu's Queue, comes to 156 of the 160 points: 16 of padding, 32 of tabs, three
        // rows of at least 28 with 4 between, two gaps of 6 and the 4 point bar. Text at the accessibility sizes
        // would grow the rows past the clip, so it stops at the largest size before them, where a footnote
        // line still fits a 28 point row.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

// The sleep timer's end while it is still ahead; nil once it is up or when none is set, so no countdown
// is drawn from a range that runs backwards.
private func runningTimer(_ state: State) -> Date? {
    state.timerEnd.flatMap { $0 > Date() ? $0 : nil }
}

private struct Countdown: View {
    let end: Date
    @Environment(\.accent) private var accent

    var body: some View {
        Text(timerInterval: Date()...end, countsDown: true)
            .monospacedDigit()
            .foregroundStyle(accent)
    }
}

// Paused or playing, where there is no progress or sleep timer to show.
private struct PlayingSymbol: View {
    let state: State
    @Environment(\.accent) private var accent

    var body: some View {
        Image(systemName: state.paused ? "pause.fill" : "waveform")
            .foregroundStyle(accent)
    }
}

// The track's progress as a ring, for the compact Dynamic Island, which Apple Watch and CarPlay show too.
private struct ProgressRing: View {
    let state: State
    @Environment(\.accent) private var accent

    var body: some View {
        if let start = state.trackStart, let end = state.trackEnd, end > start {
            Group {
                if state.paused, let at = state.pausedAt {
                    ProgressView(value: at)
                } else {
                    ProgressView(timerInterval: start...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                }
            }
            .progressViewStyle(.circular)
            .tint(accent)
            .frame(width: 18, height: 18)
        } else {
            PlayingSymbol(state: state)
        }
    }
}

// The track's progress, running by itself between two dates while it plays and held while it is paused.
private struct ProgressBar: View {
    let state: State

    var body: some View {
        if state.progressBar ?? true, let start = state.trackStart, let end = state.trackEnd, end > start {
            Group {
                if state.paused, let at = state.pausedAt {
                    ProgressView(value: at)
                } else {
                    ProgressView(timerInterval: start...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                }
            }
            .progressViewStyle(.linear)
            .tint(.white)
            .frame(height: 4)
        }
    }
}

private struct ContentView: View {
    let state: State
    let upNext: Int

    var body: some View {
        switch state.view {
        case .lyrics: LyricsView(state: state)
        case .queue: QueueView(state: state, upNext: upNext)
        case .panel: PanelView(state: state)
        case .strip: StripView(state: state)
        }
    }
}

// MARK: - Lyrics and queue

private struct LyricsView: View {
    let state: State

    // The page's Text size; the scale factor below still keeps a long line inside the 160 point clip.
    private var lineFont: Font {
        switch state.textSize {
        case 0: .headline
        case 2: .title2
        default: .title3
        }
    }

    // The page's Alignment: centered by default, or left. Left is the leading edge, so a line written right to
    // left still starts at the right (direction(of:)).
    private var centered: Bool { (state.alignment ?? 1) == 1 }
    private var edge: HorizontalAlignment { centered ? .center : .leading }
    private var frameEdge: Alignment { centered ? .center : .leading }

    var body: some View {
        // No line being sung (before the first, in a break, without lyrics): the track holds the place, and on a
        // track with no timed lyrics under Without lyrics' Note, at its own size over a line saying so.
        if state.hasLine {
            line
        } else if state.noLyrics == true, (state.withoutLyrics ?? 0) == 0 {
            note
        } else {
            track
        }
    }

    private var track: some View {
        VStack(alignment: edge, spacing: 2) {
            Text(state.title.isEmpty ? "♪" : state.title)
                .font(lineFont.weight(.bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: frameEdge)
                .direction(of: state.title)
            if !state.title.isEmpty, !state.artist.isEmpty {
                Text(state.artist)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: frameEdge)
                    .direction(of: state.artist)
            }
        }
    }

    private var note: some View {
        VStack(alignment: edge, spacing: 2) {
            Text(state.title)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: frameEdge)
                .direction(of: state.title)
            Text(state.artist)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: frameEdge)
                .direction(of: state.artist)
            Text("No synced lyrics for this song")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: frameEdge)
                .padding(.top, 4)
        }
    }

    private var line: some View {
        VStack(alignment: edge, spacing: 4) {
            Text(state.line)
                .font(lineFont.weight(.bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(centered ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: frameEdge)
                .direction(of: state.line)
            if let translation = state.translation, !translation.isEmpty {
                Text(translation)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(2)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .frame(maxWidth: .infinity, alignment: frameEdge)
                    .direction(of: translation)
            }
            if !state.nextLine.isEmpty {
                Text(state.nextLine)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: frameEdge)
                    .direction(of: state.nextLine)
            }
        }
    }
}

// Whether a line is written right to left, told by its first letter the way the Unicode bidi algorithm
// tells a paragraph's direction. Each line is asked on its own, since a song can mix scripts, and the
// phone's language has no say in it. The tweak's lyrics page asks the same (SGRKaraokeView.m).
private func readsRightToLeft(_ text: String) -> Bool {
    guard let first = text.unicodeScalars.first(where: { $0.properties.isAlphabetic }) else { return false }
    switch first.value {
    case 0x0590...0x08FF,      // Hebrew, Arabic, Syriac, Thaana, N'Ko and on
         0xFB1D...0xFDFF,      // Hebrew and Arabic presentation forms
         0xFE70...0xFEFF,      // Arabic presentation forms B
         0x10800...0x10FFF,    // the old scripts written right to left
         0x1E800...0x1EFFF:    // Mende Kikakui and Adlam
        return true
    default:
        return false
    }
}

private extension View {
    // A line written right to left is laid out right to left, against the right edge; any other is left
    // the way it was.
    @ViewBuilder func direction(of line: String) -> some View {
        if readsRightToLeft(line) {
            frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, .rightToLeft)
        } else {
            self
        }
    }
}

private struct QueueView: View {
    let state: State
    let upNext: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Up next")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.6))
            if state.tracks.isEmpty {
                Text("Nothing up next")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            ForEach(Array(state.tracks.prefix(upNext).enumerated()), id: \.offset) { _, track in
                Button(intent: SGPlayQueuedTrackIntent(track.uri)) {
                    (Text(track.title).fontWeight(.semibold) + Text("  " + track.artist).foregroundColor(.white.opacity(0.6)))
                        .font(.subheadline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Strip

// What a tap on the strip opens: the page the song plays from, nil in the other views or when it plays from none.
// The card's widgetURL as well as the name's Link, since a Link on the lock screen is not sure to open anything.
private func contextURL(_ state: State) -> URL? {
    guard state.view == .strip, let uri = state.contextURI, !uri.isEmpty, state.contextName?.isEmpty == false else { return nil }
    return URL(string: uri)
}

private func contextSymbol(uri: String?, kind: String?) -> String {
    if let kind {
        switch kind {
        case "autoplay": return "sparkles"
        case "queue": return "text.line.last.and.arrowtriangle.forward"
        case "radio": return "dot.radiowaves.left.and.right"
        case "search": return "magnifyingglass"
        case "local": return "folder"
        case "dj": return "waveform"
        case "collection": return "heart.text.square"
        case "album": return "square.stack"
        case "artist": return "music.mic"
        case "show": return "mic"
        case "audiobook": return "book.closed"
        case "playlist": return "music.note.list"
        case "track": return "music.note"
        default: break
        }
    }
    if let uri {
        if uri.contains(":collection") { return "heart.text.square" }
        if uri.hasPrefix("spotify:album:") { return "square.stack" }
        if uri.hasPrefix("spotify:artist:") { return "music.mic" }
        if uri.hasPrefix("spotify:show:") { return "mic" }
        if uri.hasPrefix("spotify:station:") || uri.hasPrefix("spotify:radio:") { return "dot.radiowaves.left.and.right" }
        if uri.hasPrefix("spotify:audiobook:") { return "book.closed" }
    }
    return "music.note.list"
}

// One row about 48 points high: the page's name (or a non-linkable status label when there is no page),
// then a button a repeat mode and the heart. Each button sets one state rather than stepping to the next,
// so a tap does what it shows however late the card is. One not lit is a Toggle, which the system lights
// the moment it is tapped; one lit is a button, which the system leaves lit.
private struct StripView: View {
    let state: State

    var body: some View {
        HStack(spacing: 4) {
            if let name = state.contextName, !name.isEmpty {
                let symbol = contextSymbol(uri: state.contextURI, kind: state.contextKind)
                if let url = contextURL(state) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Image(systemName: symbol)
                                .font(.subheadline.weight(.semibold))
                            StripName(name: name)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Open \(name)")
                    .invalidatableContent()
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                        StripName(name: name)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 36)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name)
                    .invalidatableContent()
                }
            } else {
                Spacer(minLength: 0)
            }
            if repeatLocked(current: state.repeatMode, locked: state.locked ?? 0) {
                StripQueue(queued: state.queued == true)
            } else {
                ForEach(0..<3, id: \.self) { mode in
                    StripRepeat(mode: mode, current: state.repeatMode, locked: state.locked ?? 0)
                }
            }
            Rectangle()
                .fill(.white.opacity(0.18))
                .frame(width: 1, height: 20)
                .padding(.horizontal, 2)
            StripLike(liked: state.liked == true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

// The page's name, faded out at its end as the mini player's title is, rather than cut with an ellipsis: the
// whole name when it fits, else the name at its full length clipped to the room and fading over its last fifth.
private struct StripName: View {
    let name: String

    private var text: some View {
        Text(name)
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            text
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 20)
                .overlay(alignment: .leading) { text }
                .clipped()
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.8),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
        }
    }
}

private struct StripIcon: View {
    let symbol: String
    var slashed = false
    let lit: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            // Off has no symbol of its own: repeat struck through.
            .overlay {
                if slashed {
                    Capsule()
                        .frame(width: 2, height: 24)
                        .rotationEffect(.degrees(-45))
                }
            }
            .frame(width: 44, height: 36)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(lit ? accent.opacity(0.22) : .clear))
            .foregroundStyle(lit ? accent : .white.opacity(0.85))
    }
}

private struct StripStyle: ToggleStyle {
    let symbol: String
    var onSymbol: String?
    var slashed = false

    func makeBody(configuration: Configuration) -> some View {
        StripIcon(symbol: configuration.isOn ? onSymbol ?? symbol : symbol, slashed: slashed, lit: configuration.isOn)
    }
}

// The bits a move from `current` to `mode` toggles, as SGRepeatModesToggled reads them:
// 2 the playlist or album, 4 the track.
private func repeatModeRefused(mode: Int, current: Int, locked: Int) -> Bool {
    var toggled = 0
    if (mode >= 1) != (current >= 1) { toggled |= 2 }
    if (mode == 2) != (current == 2) { toggled |= 4 }
    return toggled & locked != 0
}

// True when every other repeat mode is refused by Spotify (e.g., autoplay recommendations, radio):
// the strip hides all three repeat buttons and puts Add to Queue in their place.
private func repeatLocked(current: Int, locked: Int) -> Bool {
    (0..<3).allSatisfy { $0 == current || repeatModeRefused(mode: $0, current: current, locked: locked) }
}

private struct StripRepeat: View {
    let mode: Int
    let current: Int

    // SGPlayerModes' bits Spotify refuses now.
    var locked = 0

    private var label: String { ["Repeat Off", "Repeat All", "Repeat One"][mode] }
    private var symbol: String { mode == 2 ? "repeat.1" : "repeat" }
    private var intent: SGLiveActivityActionIntent { SGLiveActivityActionIntent("repeat:\(mode)") }
    private var refused: Bool {
        repeatModeRefused(mode: mode, current: current, locked: locked)
    }

    var body: some View {
        Group {
            if refused {
                // A button, not a picture: a tap on a picture would fall through to the card's link and open Spotify.
                // The tweak sends nothing for it.
                Button(intent: intent) {
                    StripIcon(symbol: symbol, slashed: mode == 0, lit: false)
                        .opacity(0.35)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Not available for what is playing")
            } else if mode == current {
                Button(intent: intent) {
                    StripIcon(symbol: symbol, slashed: mode == 0, lit: true)
                }
                .buttonStyle(.plain)
            } else {
                Toggle(isOn: false, intent: intent) { Text(label) }
                    .toggleStyle(StripStyle(symbol: symbol, slashed: mode == 0))
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(mode == current ? "Selected" : "Not selected")
    }
}

// Replaces the repeat buttons when repeat cannot be changed: queues the playing track and lights up
// immediately using the card's accent color (via StripIcon / StripStyle), resetting after ~3 s.
private struct StripQueue: View {
    let queued: Bool

    var body: some View {
        if queued {
            Button(intent: SGLiveActivityActionIntent("queue")) {
                StripIcon(symbol: "text.badge.checkmark", lit: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Added to Queue")
        } else {
            Toggle(isOn: false, intent: SGLiveActivityActionIntent("queue")) { Text("Add to Queue") }
                .toggleStyle(StripStyle(symbol: "text.badge.plus", onSymbol: "text.badge.checkmark"))
                .accessibilityLabel("Add to Queue")
        }
    }
}

// Adds to Liked Songs and never takes out, so once liked it is only a sign.
private struct StripLike: View {
    let liked: Bool

    var body: some View {
        if liked {
            StripIcon(symbol: "heart.fill", lit: true)
                .accessibilityLabel("In Liked Songs")
        } else {
            Toggle(isOn: false, intent: SGLiveActivityActionIntent("like")) { Text("Add to Liked Songs") }
                .toggleStyle(StripStyle(symbol: "heart", onSymbol: "heart.fill"))
                .accessibilityLabel("Add to Liked Songs")
        }
    }
}

// MARK: - Control menu

// The expanded Dynamic Island has room for one line of the menu.
private struct Summary: View {
    let state: State

    var body: some View {
        Group {
            switch state.tab {
            case .controls:
                Text("\(state.title) · \(state.artist)")
            case .queue:
                Text(state.tracks.first.map { "Next: \($0.title)" } ?? "Nothing up next")
            case .timer:
                if let end = state.timerEnd, end > Date() {
                    Text("Music stops in \(Text(timerInterval: Date()...end, countsDown: true))")
                } else if state.timerEndOfTrack {
                    Text("Music stops at the end of this track")
                } else if state.timerEndOfAlbum == true {
                    Text("Music stops at the end of this album")
                } else if state.timerEndOfChapter == true {
                    Text("Music stops at the end of this chapter")
                } else {
                    Text("No sleep timer")
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .invalidatableContent()
    }
}

private struct PanelView: View {
    let state: State

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Tab.allCases, id: \.self) { tab in
                    Toggle(isOn: tab == state.tab, intent: SGLiveActivityActionIntent("tab:\(tab.rawValue)")) {
                        Text(tab.title)
                    }
                    .toggleStyle(TabStyle(tab: tab))
                    .accessibilityLabel(tab.title)
                    .accessibilityValue(tab == state.tab ? "Selected" : "Not selected")
                }
            }
            Group {
                switch state.tab {
                case .controls: ControlsPage(state: state)
                case .queue: QueuePage(state: state)
                case .timer: TimerPage(state: state)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct TabStyle: ToggleStyle {
    let tab: Tab
    @Environment(\.accent) private var accent

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tab.symbol)
            if configuration.isOn {
                configuration.label
            }
        }
        .font(.caption.weight(.semibold))
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(Capsule().fill(configuration.isOn ? accent.opacity(0.22) : idle))
        .foregroundStyle(configuration.isOn ? accent : .white.opacity(0.7))
    }
}

private struct ChipLabel: View {
    let symbol: String
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
            Text(label)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 56)
    }
}

private struct ChipStyle: ToggleStyle {
    let symbol: String
    var onSymbol: String?
    let label: String
    var onLabel: String?
    // Play and pause flips its symbol but is not a setting, so it keeps the idle fill either way.
    var lights = true
    @Environment(\.accent) private var accent

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        ChipLabel(symbol: on ? onSymbol ?? symbol : symbol, label: on ? onLabel ?? label : label)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on && lights ? accent.opacity(0.22) : idle))
            .foregroundStyle(on && lights ? accent : .white)
    }
}

private struct ChipButton: View {
    let action: String
    let symbol: String
    let label: String
    var lit = false
    // What VoiceOver and Voice Control say, where the short label on the chip would read wrong: "15m" as 15 meters.
    var spoken: String?
    @Environment(\.accent) private var accent

    var body: some View {
        Button(intent: SGLiveActivityActionIntent(action)) {
            ChipLabel(symbol: symbol, label: label)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(lit ? accent.opacity(0.22) : idle))
                .foregroundStyle(lit ? accent : .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken ?? label)
    }
}

private struct ControlsPage: View {
    let state: State

    // The repeat button's next mode, off → the playlist or album → the track → off, toggles a bit Spotify refuses
    // now (SGPlayerModes: 2 the playlist or album, 4 the track).
    private var repeatCycleRefused: Bool {
        let from = min(max(state.repeatMode, 0), 2), to = (from + 1) % 3
        var toggled = 0
        if (to >= 1) != (from >= 1) { toggled |= 2 }
        if (to == 2) != (from == 2) { toggled |= 4 }
        return toggled & (state.locked ?? 0) != 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(state.title)
                    .font(.subheadline.weight(.semibold))
                Text(state.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            .invalidatableContent()
            HStack(spacing: 10) {
                ChipButton(action: "previous", symbol: "backward.fill", label: "Previous")
                // Named for what it shows, so Voice Control's "Tap Pause" finds it while it plays.
                Toggle(isOn: !state.paused, intent: SGLiveActivityActionIntent("toggle")) { Text(state.paused ? "Play" : "Pause") }
                    .accessibilityLabel(state.paused ? "Play" : "Pause")
                    .toggleStyle(ChipStyle(symbol: "play.fill", onSymbol: "pause.fill", label: "Play", onLabel: "Pause", lights: false))
                ChipButton(action: "next", symbol: "forward.fill", label: "Next")
                // Refused (radio, autoplay): a dimmed button, which the tweak sends nothing for.
                if (state.locked ?? 0) & 1 != 0 {
                    ChipButton(action: "shuffle", symbol: "shuffle", label: "Shuffle", lit: state.shuffle)
                        .opacity(0.35)
                        .accessibilityValue(state.shuffle ? "On" : "Off")
                        .accessibilityHint("Not available for what is playing")
                } else {
                    Toggle(isOn: state.shuffle, intent: SGLiveActivityActionIntent("shuffle")) { Text("Shuffle") }
                        .accessibilityLabel("Shuffle")
                        .accessibilityValue(state.shuffle ? "On" : "Off")
                        .toggleStyle(ChipStyle(symbol: "shuffle", label: "Shuffle"))
                }
                // Three states, so a button: the new one shows once the render lands. Dimmed when the next mode
                // in the cycle is refused.
                ChipButton(action: "repeat", symbol: state.repeatMode == 2 ? "repeat.1" : "repeat",
                           label: "Repeat", lit: state.repeatMode != 0)
                    .opacity(repeatCycleRefused ? 0.35 : 1)
                    .accessibilityValue(["Off", "All", "One"][min(max(state.repeatMode, 0), 2)])
                    .invalidatableContent()
            }
        }
    }
}

private struct QueuePage: View {
    let state: State
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(spacing: 4) {
            if state.tracks.isEmpty {
                Text("Nothing up next")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            ForEach(Array(state.tracks.prefix(3).enumerated()), id: \.offset) { _, track in
                Button(intent: SGPlayQueuedTrackIntent(track.uri)) {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(accent)
                        Text(track.title)
                            .font(.footnote.weight(.semibold))
                        Text(track.artist)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer(minLength: 0)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(idle))
                }
                .buttonStyle(.plain)
            }
        }
        .invalidatableContent()
    }
}

private struct TimerPage: View {
    let state: State
    @Environment(\.accent) private var accent

    var body: some View {
        Group {
            if (state.timerEnd.map { $0 > Date() } ?? false) || state.timerEndOfTrack || state.timerEndOfAlbum == true || state.timerEndOfChapter == true {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Music stops")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                        if let end = state.timerEnd {
                            Text(timerInterval: Date()...end, countsDown: true)
                                .font(.system(size: 34, weight: .bold).monospacedDigit())
                                .foregroundStyle(accent)
                        } else {
                            Text(state.timerEndOfChapter == true ? "End of chapter" : (state.timerEndOfAlbum == true ? "End of album" : "End of track"))
                                .font(.title2.weight(.bold))
                                .foregroundStyle(accent)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        if state.timerEnd != nil {
                            ChipButton(action: "timer:add", symbol: "plus", label: "15m", spoken: "Add 15 minutes")
                        }
                        ChipButton(action: "timer:cancel", symbol: "xmark", label: "Cancel")
                    }
                    .frame(width: state.timerEnd != nil ? 140 : 66)
                }
            } else {
                HStack(spacing: 8) {
                    ChipButton(action: "timer:15", symbol: "moon", label: "15m", spoken: "15 minutes")
                    ChipButton(action: "timer:30", symbol: "moon", label: "30m", spoken: "30 minutes")
                    ChipButton(action: "timer:60", symbol: "moon", label: "1h", spoken: "1 hour")
                    ChipButton(action: "timer:track", symbol: "music.note", label: "Track", spoken: "End of track")
                    if state.timerEndOfChapter != nil {
                        ChipButton(action: "timer:chapter", symbol: "list.bullet", label: "Chapter", spoken: "End of chapter")
                    } else {
                        ChipButton(action: "timer:album", symbol: "square.stack", label: "Album", spoken: "End of album")
                    }
                }
            }
        }
        .invalidatableContent()
    }
}
