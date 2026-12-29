import GatefoldCore
import OuroHX
import SwiftUI

/// The reader's controls, the way Apple Books lays them (iOS 27.2): Close at the top leading corner and Bookmark at the
/// trailing one, and along the foot the scrubber, then Contents, Share and Your Page in one capsule, and Search. They
/// stand in the bands the hardware already takes, beside the camera at the top and over the home indicator at the foot
/// (Ouro HX's `.ouroImmersiveControls`), over a page that never moves for them (gatefold build 53: the page stepped
/// back, paper hid half its words). Hidden until the middle of the page is tapped; every target is 44 pt.
struct ReaderChrome: View {
    let model: ReaderModel
    let layout: ReaderLayout
    let screen: CGSize
    /// The screen's own safe area: the reader ignores it, so nothing inside it can read it.
    var screenSafeArea = EdgeInsets()
    /// What the system covers (the folded Duo's camera and status column), in the reader's points.
    var occlusions: [CGRect] = []
    var onClose: () -> Void
    @Binding var showAppearance: Bool
    @Binding var showContents: Bool
    @Binding var showSearch: Bool
    /// The foot's width, and the way back's own (its label on one line), to judge whether it fits beside the scrubber.
    @State private var barWidth: CGFloat = 0
    @State private var backSize: CGSize = .zero
    private var backInBar: Bool { Self.backFitsInBar(barWidth: barWidth, backWidth: backSize.width) }

    /// A page of flowing words keeps the pill's band clear. A fixed page is a picture fitted to the screen, which leaves
    /// that band empty only on an upright phone; elsewhere the way back waits with the controls, unless a jump failed.
    static func pillHasRoom(reflowable: Bool, screen: CGSize, jumpFailed: Bool) -> Bool {
        reflowable || jumpFailed || PageSafeArea.isUprightPhone(screen)
    }

    var body: some View {
        let up = model.chromeVisible
        let pillHasRoom = Self.pillHasRoom(reflowable: model.isReflowable, screen: screen, jumpFailed: model.jumpGaveUp || model.backGaveUp)
        ZStack(alignment: .bottom) {
            // No dim and no paper under the controls: the page shows as it is, every line where it was (build 53).
            // After a Jump the way back stays up for a while without the controls, where their bar would rest: in the
            // band every page keeps clear of words at its foot (`pillBand`), so it never covers a line (gatefold#1225).
            Color.clear
                .allowsHitTesting(false)
                .ouroImmersiveControls(isPresented: !model.chromeVisible && model.pillUp && pillHasRoom, safeArea: screenSafeArea, occlusions: occlusions) {
                    EmptyView()
                } bottom: {
                    backButton
                }
            Color.clear
                .allowsHitTesting(false)
                .ouroImmersiveControls(isPresented: model.chromeVisible, safeArea: screenSafeArea, occlusions: occlusions) {
                    HStack(spacing: Self.topGap) {
                        GlassIconButton(systemName: "xmark", label: "Close Book", id: "reader.close", action: onClose)
                        Spacer(minLength: 0)
                        // Where the bar has no room for the way back, it stands between these two: every page keeps their
                        // row clear of words. Above the bar it covered the page's last lines (gatefold#1230).
                        if model.hasPill, layout.posture != .tabletop, !backInBar {
                            ViewThatFits(in: .horizontal) {
                                ForEach(BackPill.sizes, id: \.self) { backButton.dynamicTypeSize(...$0) }
                            }
                            .transition(.scale.combined(with: .opacity))
                            Spacer(minLength: 0)
                        }
                        bookmarkButton
                    }
                } bottom: {
                    // Half open, the bottom half lies on the table: its controls are one deck, floating over the
                    // page as glass and going with the rest, never an opaque panel cutting the page off (Ari,
                    // 2026-11-27).
                    // Under Your Page they are taken away, not made clear: glass still draws at no opacity.
                    if !panelCoversBar {
                        if layout.posture == .tabletop {
                            TabletopDeck(model: model, showAppearance: $showAppearance, showContents: $showContents)
                        } else {
                            bottomBar
                        }
                    }
                }
        }
        .animation(Motion.chrome, value: up)
        .animation(Motion.chrome, value: showAppearance)
        .tint(model.theme.text)
        .environment(\.glassTint, model.theme.background.opacity(0.7))
    }

    /// Between the top row's buttons.
    static let topGap: CGFloat = 4

    /// The least room above anything at the screen's top.
    static let topRoom: CGFloat = 12
    /// The widest Your Page gets.
    static let panelWidth: CGFloat = 560
    /// Your Page is open over the foot's controls, whose lower edges alone would show under it. On a wide iPad they stand
    /// beside it, and stay.
    private var panelCoversBar: Bool {
        let widest = model.hasPill && backInBar ? max(Self.barToolsWidth, backSize.width) : Self.barToolsWidth
        return showAppearance && screen.width < Self.panelWidth + 2 * (widest + 16)
    }

    /// The most the Close and bookmark buttons take of a sideways iPhone's top corners, where Ouro HX places them. The
    /// reader ignores the safe area, so its layout can't read the camera's side: a phone over twice as wide as it is tall
    /// has one, taken at the widest, iPhone Air's. An iPhone SE has none, but its sides are still inset 20.
    static func sidewaysTopControls(on screen: CGSize) -> CGSize {
        let inset: CGFloat = screen.width > 2 * screen.height ? 68 : 20
        return CGSize(width: inset + OuroImmersiveControlsMetrics.sideGap + GlassIconButton.side,
                      height: OuroImmersiveControlsMetrics.edgeGap + GlassIconButton.side)
    }

    /// What every reflowable page keeps clear of words at its foot for the way back: the pill where Ouro HX rests it, on the home
    /// indicator, and a gap above. Kept whether or not the pill is up, so no line moves as it comes and goes.
    static func pillBand(safeBottom: CGFloat) -> CGFloat {
        typealias M = OuroImmersiveControlsMetrics
        return max(min(safeBottom, M.homeIndicatorBand), M.edgeGap) + BackPill.height + M.edgeGap
    }

    /// The status bar's room in portrait, remembered from any screen that shows it. With the status bar
    /// hidden an iPhone's Dynamic Island leaves the safe area, and it isn't among the occlusion regions
    /// either, so a slip hung from the top would slide under it.
    enum StatusRoom {
        private static let key = "GatefoldStatusRoom"
        /// Where the room is kept: the app's own store; a test's own, for the test's task (gatefold#989).
        final class Memory: @unchecked Sendable { // UserDefaults is thread-safe; Foundation doesn't mark it Sendable.
            let store: UserDefaults
            init(store: UserDefaults) { self.store = store }
        }
        @TaskLocal static var memory = Memory(store: .standard)
        static func note(_ insets: EdgeInsets, size: CGSize) {
            guard size.height > size.width, insets.top > 20, insets.top != remembered else { return }
            memory.store.set(Double(insets.top), forKey: key)
        }
        static var remembered: CGFloat { CGFloat(memory.store.double(forKey: key)) }
        /// Where a slip's top may start: below the remembered room in portrait, else the safe area.
        static func slipSafeTop(_ safeTop: CGFloat, size: CGSize) -> CGFloat {
            size.height > size.width ? max(safeTop, remembered) : safeTop
        }
    }
    /// The bars' heights, for the slips that stand clear of them.
    static let topBarHeight: CGFloat = 4 + 8 + 44 + 8
    static let bottomBarHeight: CGFloat = 4 + 8 + 48 + 8
    /// The room under a slip at the foot: clear of the home indicator, or of the controls' bar when they are up.
    static func slipBottomBand(safeBottom: CGFloat, controlsUp: Bool) -> CGFloat {
        max(max(safeBottom, 12) + 8, controlsUp ? 12 + 8 + bottomBarHeight : 0)
    }

    private var backButton: some View {
        BackPill(label: model.backLabel, gaveUp: model.jumpGaveUp, tint: model.theme.background.opacity(0.7)) {
            Task { await model.pillTapped() }
        }
    }

    private var bookmarkButton: some View {
        GlassIconButton(
            systemName: model.isBookmarked ? "bookmark.fill" : "bookmark",
            label: model.isBookmarked ? "Remove Bookmark" : "Add Bookmark",
            id: "reader.bookmark",
            tint: model.isBookmarked ? model.theme.accent : nil
        ) {
            Task { await model.toggleBookmark() }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: model.isBookmarked) { _, new in new }
        .accessibilityValue(model.isBookmarked ? "Bookmarked" : "")
    }

    /// The scrubber's least width beside the way back, and what the rest of the bar takes: the capsule's three 44 pt
    /// buttons and its 4 pt ends, Search, and the gaps between the four pieces.
    static let scrubberMinWidth: CGFloat = 120
    static let barToolsWidth: CGFloat = (3 * 44 + 8) + 44 + 3 * 10

    /// Whether the way back fits in the bar beside a usable scrubber; where it doesn't (the folded Duo), it stands on
    /// the top row, between Close and Bookmark.
    static func backFitsInBar(barWidth: CGFloat, backWidth: CGFloat) -> Bool {
        barWidth - backWidth - barToolsWidth >= scrubberMinWidth
    }

    /// The foot's bar: Back after a Jump, where Apple Books keeps it (lower leading), the scrubber, then the
    /// capsule of Contents, Share and Your Page, and Search.
    private var bottomBar: some View {
        barRow(inline: backInBar)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            // The way back's width is known before it shows, so it comes up in its place the first time.
            .background {
                backButton.hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { backSize = $0 }
            }
    }

    /// Over a scrolling page the bar is one piece of glass: the book's lines run behind it, and between pieces bits of
    /// their words showed (gatefold#1475). A page that turns keeps the bar's band clear, so there it stays in pieces.
    private func barRow(inline: Bool) -> some View {
        let scrolls = model.scrollsReflowable, tint = model.theme.background.opacity(0.7)
        return HStack(alignment: .center, spacing: 10) {
            // One pill for every way back (no identity per place): Back leaves a way back of its own, and a new
            // identity tore the tapped pill out from under his finger.
            if model.hasPill, inline {
                backButton.transition(.scale.combined(with: .opacity))
            } else if model.backPlaceKept, inline {
                Color.clear.frame(width: backSize.width, height: backSize.height)
            }
            if !showAppearance {
                // Where you are in the book, and a scrubber to go anywhere: a slim capsule.
                VStack(spacing: 2) {
                    Scrubber(model: model)
                    // Position and pages left are page furniture, his to show (both off by
                    // default); the scrubber still tells VoiceOver where he is.
                    if model.preferences.showsPositionLabel || model.preferences.showsPagesLeft {
                        HStack {
                            if model.preferences.showsPositionLabel { Text(model.pageLabel) }
                            Spacer()
                            if model.preferences.showsPagesLeft, let left = model.pagesLeftLabel { Text(left) }
                        }
                        // Caption size, at 4.5:1 or better on the tinted glass in every theme.
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(model.theme.text.opacity(0.8))
                        .accessibilityIdentifier("reader.positionLine")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: 420, minHeight: 44)
                .readerGlass(tint, in: Capsule(style: .continuous))
                .transition(.opacity)
            } else {
                Spacer(minLength: 0)
            }
            // With Fine-Tune open there is no scrubber, only room, so the glass is under the buttons alone.
            barTools.oneReaderGlass(scrolls && showAppearance, tint: tint)
        }
        .oneReaderGlass(scrolls && !showAppearance, tint: tint)
        .foregroundStyle(model.theme.text)
    }

    private var barTools: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                PillButton(systemName: "list.bullet", label: "Contents and Bookmarks", id: "reader.contents") { showContents = true }
                ShareLink(item: shareLine) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
                .accessibilityIdentifier("reader.share")
                PillButton(systemName: "textformat.size", label: "Your Page", id: "reader.appearance") { showAppearance = true }
            }
            .padding(.horizontal, 4)
            .readerGlass(model.theme.background.opacity(0.7), interactive: true, in: Capsule(style: .continuous))
            GlassIconButton(systemName: "magnifyingglass", label: "Search in Book", id: "reader.search") {
                // The reader takes the keys before the sheet is up: UIKit gives them back to whoever held them then.
                model.host?.panelOpening()
                showSearch = true
            }
        }
    }

    /// What Share hands on: the book, its chapter, and how far along.
    private var shareLine: String {
        var line = "Reading \(model.fullTitle)"
        if let chapter = model.chapterTitle, chapter != model.title { line += ", \(chapter)" }
        return line + " (\(ReadingPercent.whole(model.totalProgression))% in), with \(appName)."
    }
}

/// The way back after a jump. One height at every text size, so the band the page keeps for it always holds it: its
/// label grows with his text as far as it fits a phone, and a long press shows it larger, as the system's bars do.
struct BackPill: View {
    static let height: CGFloat = 44
    /// Its text sizes, largest first, for a row that takes the largest that fits.
    static let sizes: [DynamicTypeSize] = [.xxLarge, .xLarge, .large, .medium, .small, .xSmall]
    let label: String
    var gaveUp = false
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: gaveUp ? "arrow.clockwise" : "arrow.uturn.backward")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: Self.height)
                .contentShape(Capsule(style: .continuous))
        }
        // Never narrower than its label: squeezed, it wrapped a fragment a line (review panel 2026-11-22).
        .fixedSize()
        .buttonStyle(.plain)
        .readerGlass(tint, interactive: true, in: Capsule(style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityShowsLargeContentViewer()
        .accessibilityIdentifier("reader.back")
    }
}

/// One of the pill's buttons: a symbol in a 44 pt target, no glass of its own (the pill is the glass).
private struct PillButton: View {
    let systemName: String
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

struct GlassIconButton: View {
    static let side: CGFloat = 44
    @Environment(\.glassTint) private var glassTint
    let systemName: String
    let label: String
    let id: String
    var tint: Color?
    let action: () -> Void

    init(systemName: String, label: String, id: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.systemName = systemName
        self.label = label
        self.id = id
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint ?? .primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.side, height: Self.side)
                // The whole 44 pt takes the tap, with glass of its own or without.
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .readerGlass(glassTint, interactive: true, in: Capsule(style: .continuous))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// The progress scrubber: chapter ticks, a preview bubble while dragging, a tick of haptics at
/// each chapter boundary, and a Back button after the jump.
struct Scrubber: View {
    let model: ReaderModel
    @State private var dragging: Double?
    /// Where a finished drag is going: the thumb stays there while the page catches up.
    @State private var pending: Double?
    @State private var crossings = 0

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let value = dragging ?? pending ?? model.scrubberPlace
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(.secondary.opacity(0.25)).frame(height: 3)
                Capsule(style: .continuous).fill(model.theme.accent).frame(width: max(3, width * value), height: 3)
                ForEach(Array(model.chapterMap.ticks.enumerated()), id: \.offset) { _, tick in
                    Capsule(style: .continuous).fill(.secondary.opacity(0.5)).frame(width: 1.5, height: 7)
                        .offset(x: width * tick - 0.75)
                }
                Circle() // round: a slider's thumb, one of Ouro's round things
                    .fill(model.theme.accent)
                    .frame(width: dragging == nil ? 12 : 18, height: dragging == nil ? 12 : 18)
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: width * value - (dragging == nil ? 6 : 9))
                if let dragging {
                    preview(at: dragging)
                        .fixedSize()
                        .offset(x: min(max(0, width * dragging - 90), max(0, width - 180)), y: -46)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                }
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                // Only a deliberate sideways drag jumps, on lift: a touch resting on the bar, or one
                // that wobbles, leaves the page where it is (build 20 jumped on a tap).
                DragGesture(minimumDistance: ScrubberIntent.minimumDrag)
                    .onChanged { g in
                        guard dragging != nil || ScrubberIntent.isDeliberate(translation: g.translation) else { return }
                        let next = min(1, max(0, g.location.x / max(1, width)))
                        if let d = dragging, model.chapterMap.crossesChapter(from: d, to: next) { crossings += 1 }
                        withAnimation(.interactiveSpring) { dragging = next }
                    }
                    .onEnded { _ in
                        // Only a drag that became deliberate has a target; it lands where he lifts.
                        guard let target = dragging else { return }
                        pending = target
                        dragging = nil
                        Task {
                            await model.go(toProgression: target, rememberBack: true)
                            pending = nil
                        }
                    }
            )
            .sensoryFeedback(.selection, trigger: crossings)
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(model.pageLabel.isEmpty ? "\(Int((model.totalProgression * 100).rounded())) percent" : "Page \(model.pageLabel)")
        .accessibilityAdjustableAction { direction in
            Task { await model.adjustScrubber(forward: direction == .increment) }
        }
        .accessibilityIdentifier("reader.scrubber")
    }

    private func preview(at progression: Double) -> some View {
        VStack(spacing: 1) {
            Text(model.chapterMap.chapter(at: progression)?.title ?? model.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            if let n = model.screenPage(atTotal: progression) {
                Text("Page \(n)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.quiet)
            }
        }
        .frame(maxWidth: 180)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// Tabletop: the page above the fold, everything you tap below it (Apple: "tappable controls at the bottom").
struct TabletopDeck: View {
    let model: ReaderModel
    @Binding var showAppearance: Bool
    @Binding var showContents: Bool

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                deckButton("chevron.left", "Previous Page", "deck.previous") { model.host?.turn(forward: false) }
                VStack(spacing: 6) {
                    Text(model.chapterTitle ?? model.title)
                        .font(.display(.headline))
                        .lineLimit(1)
                    Text((model.preferences.showsPagesLeft ? model.pagesLeftLabel : nil)
                         ?? (model.preferences.showsPositionLabel ? model.pageLabel : ""))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.quiet)
                }
                .frame(maxWidth: .infinity)
                deckButton("chevron.right", "Next Page", "deck.next") { model.host?.turn(forward: true) }
            }
            Scrubber(model: model)
                .padding(.horizontal, 8)
            HStack(spacing: 22) {
                GlassIconButton(systemName: "list.bullet", label: "Contents", id: "deck.contents") { showContents = true }
                TextSizeControl(model: model, idPrefix: "deck", large: true)
                GlassIconButton(
                    systemName: model.isBookmarked ? "bookmark.fill" : "bookmark",
                    label: "Bookmark",
                    id: "deck.bookmark",
                    tint: model.isBookmarked ? model.theme.accent : nil
                ) { Task { await model.toggleBookmark() } }
                GlassIconButton(systemName: "circle.lefthalf.filled", label: "Appearance", id: "deck.appearance") { showAppearance = true }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: 560)
        .readerGlass(model.theme.background.opacity(0.7), in: .rect(cornerRadius: 34, style: .continuous))
        .foregroundStyle(model.theme.text)
        .tint(model.theme.text)
        .sensoryFeedback(.selection, trigger: model.preferences.fontScale)
    }

    private func deckButton(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 56, height: 56)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
