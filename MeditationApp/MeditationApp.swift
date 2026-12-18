import SwiftUI

enum AppPalette: String, CaseIterable {
    case eucalyptus = "Eucalyptus & Sage"
    case indigo = "Indigo & Lavender"
    case marigold = "Marigold & Sand"

    static let defaultPalette: AppPalette = .marigold
    static let preferenceKey = "appPalette"

    private func adaptiveColor(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    var tint: Color {
        switch self {
        case .eucalyptus: adaptiveColor(light: 0x356456, dark: 0xA3D5BF)
        case .indigo: adaptiveColor(light: 0x4B5E8F, dark: 0xB9C8F2)
        case .marigold: adaptiveColor(light: 0xB77909, dark: 0xF2C773)
        }
    }

    var canvas: Color { Color(uiColor: .systemBackground).mix(with: highlight, by: 0.12) }
    var panel: Color { canvas.mix(with: highlight, by: 0.25) }
    var card: Color { canvas.mix(with: highlight, by: 0.48) }

    var highlight: Color {
        switch self {
        case .eucalyptus: adaptiveColor(light: 0xE1ECE4, dark: 0x223C33)
        case .indigo: adaptiveColor(light: 0xE8E6F4, dark: 0x30364D)
        case .marigold: adaptiveColor(light: 0xFAE9D2, dark: 0x493822)
        }
    }
}

extension EnvironmentValues {
    @Entry var appPalette: AppPalette = .defaultPalette
    /// Opens the left panel (History and Settings) from anywhere on the main screen.
    @Entry var openPanel: () -> Void = {}
    /// Whether the left panel is open, so the main screen can refresh what Settings may have changed.
    @Entry var panelIsOpen = false
    /// The main screen says whether one of its own pages (Feelings, To-dos, the editor) is
    /// pushed over it, so the now-playing bar knows the main screen isn't on top.
    @Entry var setHomePagePushed: (Bool) -> Void = { _ in }
    /// The main screen's row whose stand-in is flying into the now-playing bar. The row
    /// shows itself empty while it's away, and takes its playing look once it lands.
    @Entry var rowInFlight: URL? = nil
    /// Closes the left panel and opens one of its pages on the main screen.
    @Entry var openFromPanel: (PanelPage) -> Void = { _ in }
    /// Closes the left panel, leaving the main screen as it is, then runs `then` once it's shut.
    @Entry var closePanel: (_ then: @escaping () -> Void) -> Void = { then in then() }
    /// Opens the playing meditation's editor on the main screen (a tap on the now-playing bar).
    @Entry var openNowPlaying: () -> Void = {}
    /// Whether the now-playing bar takes the bottom of the screen, so pages' own bottom
    /// controls can keep a gap above it rather than sitting tight on it.
    @Entry var nowPlayingBarShown = false
}

/// The main screen's request to open a meditation's editor, from outside the list that
/// holds the editor (the now-playing bar). The home list takes it and clears it.
@Observable final class EditorRequest {
    static let shared = EditorRequest()
    var url: URL?
    /// Set by the Today widget's link: the home list opens Feelings and clears it.
    var openFeelings = false
}

/// A page the left panel opens. It opens on the main screen, not inside the panel.
enum PanelPage: Hashable {
    case settings
    case leaderboard
    case pastEras
    case era(EraSelection)
    case checkIn(UUID)
    case todo(UUID)
    case reflection(UUID)
}

private struct PanelPageView: View {
    @Environment(EmotionStore.self) private var store
    let page: PanelPage

    var body: some View {
        switch page {
        case .settings:
            SettingsView()
        case .leaderboard:
            EmotionLeaderboardView()
        case .pastEras:
            PastErasView()
        case .era(let era):
            MeditationListView(shelf: .past(era))
        case .checkIn(let id):
            if let entry = store.journalEntries.first(where: { $0.id == id }),
               case .checkInSession(let session) = entry.content {
                CheckInSessionDetailView(entry: entry, session: session)
            } else {
                ContentUnavailableView("Check-in Not Found", systemImage: "clock")
            }
        case .todo(let id):
            if let todo = store.todos.first(where: { $0.id == id }) {
                DoneTodoDetailView(todo: todo)
            } else {
                ContentUnavailableView("To-do Not Found", systemImage: "clock")
            }
        case .reflection(let id):
            if let entry = store.journalEntries.first(where: { $0.id == id }),
               case .reflection(let reflection) = entry.content {
                ReflectionDetailView(entry: entry, reflection: reflection)
            } else {
                ContentUnavailableView("Reflection Not Found", systemImage: "clock")
            }
        }
    }
}

@main
struct BrownieApp: App {
    @AppStorage(AppPalette.preferenceKey) private var palette = AppPalette.defaultPalette
    @State private var player = MeditationPlayer.shared
    @State private var emotionStore = EmotionStore()
    private let icloudWatcher = iCloudMeditationWatcher()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Task { await SampleMeditations.installIfNeeded() }
        icloudWatcher.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.appPalette, palette)
                .accentColor(palette.tint)
                .tint(palette.tint)
                .environment(player)
                .environment(emotionStore)
                // Keep the home screen widgets current: on coming and going, and as
                // playback starts and stops.
                .onChange(of: scenePhase, initial: true) { _, _ in
                    WidgetSync.update(player: player, store: emotionStore)
                }
                .onChange(of: player.state) { _, _ in
                    WidgetSync.update(player: player, store: emotionStore)
                }
        }
    }
}

/// One main screen, with History and Settings in a panel that slides out from the left.
struct ContentView: View {
    @Environment(\.appPalette) private var palette
    @Environment(MeditationPlayer.self) var player
    @State private var panelOpen = false
    /// How far a drag has moved the main screen, while one is under way. Kept in its own
    /// object and read only by `PanelSlide`, so a drag re-renders just the slide, not this body
    /// (whose fresh environment closures would re-render both screens every frame).
    @State private var drag = PanelDrag()
    /// Whether History is built at all. It stays up through the closing slide, then goes,
    /// so nothing behind the main screen re-renders as the store changes.
    @State private var panelMounted = false
    /// The main screen's pushed pages that came from the panel.
    @State private var mainPath: [PanelPage] = []
    /// Whether the main screen has pushed one of its own pages (see `setHomePagePushed`).
    @State private var homePagePushed = false
    /// Whether the now-playing bar is up. Follows `wantsNowPlayingBar` in an update of its
    /// own, so only the bar and the pages' resizing animate, never a push or pop with them.
    @State private var nowPlayingBarShown = false
    /// The bar is sinking away after a stop; it's removed once it's down.
    @State private var nowPlayingBarSinking = false
    /// The bar's frame on screen (above the home indicator), for where a flying row lands.
    @State private var nowPlayingBarFrame: CGRect = .zero
    /// The home indicator's inset, for guessing where the bar goes before it has ever shown.
    @State private var bottomSafeInset: CGFloat = 34
    /// A row flying into the bar, and how far along it is (0 at the row, 1 at the bar).
    @State private var rowFlight: RowFlight?
    @State private var rowFlightProgress: CGFloat = 0
    /// The editor's Play button growing into the bar, or the bar shrinking back into it, and
    /// how far along (0 the button, 1 the bar).
    @State private var buttonMorph: ButtonMorph?
    @State private var buttonMorphProgress: CGFloat = 0
    /// What the bar last showed, for the stand-in when a stop shrinks it into the button
    /// (the player has forgotten it by then).
    @State private var lastBarTitle = ""

    /// The bar's own height (above the home indicator), which the pages get as bottom safe area.
    private var nowPlayingBarHeight: CGFloat {
        nowPlayingBarFrame.isEmpty ? 56 : nowPlayingBarFrame.height
    }

    /// Something is starting, playing or paused, whatever page is on top.
    private var wantsNowPlayingBar: Bool {
        switch player.state {
        case .preparing, .playing, .paused: true
        case .idle, .finished: false
        }
    }

    /// The main screen itself is in front, so its rows are there to fly from.
    private var homeIsInFront: Bool {
        !homePagePushed && mainPath.isEmpty && !panelOpen
    }

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width * 0.85, 380)
            ZStack(alignment: .leading) {
                if panelMounted {
                    NavigationStack {
                        JournalView()
                            // A leftward swipe anywhere on the panel, rows included, closes it,
                            // following the finger like the drag on the main screen does.
                            .background(
                                PanelClosePan(isEnabled: panelOpen) { translation in
                                    drag.offset = min(0, translation)
                                } onEnded: { translation, velocity in
                                    setPanel(open: translation + velocity * 0.2 > -panelWidth / 3)
                                }
                                .frame(width: 0, height: 0)
                            )
                    }
                    .environment(\.openFromPanel, { page in
                        mainPath = [page]
                        setPanel(open: false)
                    })
                    .environment(\.closePanel, { then in setPanel(open: false, then: then) })
                    .frame(width: panelWidth)
                }

                // One now-playing bar for every page, over the bottom of the whole stack rather
                // than inside each page. The stack keeps its full size: its pages just get
                // the bar's height as extra bottom safe area, so their backgrounds run on
                // under the bar and nothing behind it can show through as it comes and goes.
                ZStack(alignment: .bottom) {
                    NavigationStack(path: $mainPath) {
                        MeditationListView(shelf: .home)
                            .navigationDestination(for: PanelPage.self) { PanelPageView(page: $0) }
                            // A swipe in from the left edge pulls the panel out, but only on the
                            // main screen itself: anywhere deeper, that swipe goes back.
                            .background(
                                PanelEdgePan(isEnabled: !panelOpen) { translation in
                                    if !panelMounted { panelMounted = true }
                                    drag.offset = max(0, translation)
                                } onEnded: { translation, velocity in
                                    setPanel(open: translation + velocity * 0.2 > panelWidth / 3)
                                }
                                .frame(width: 0, height: 0)
                            )
                            // The pages keep the bar's space until it has sunk away, then take it
                            // back at once. Set on the navigation controller itself, so every page it
                            // pushes gets it as real safe area: SwiftUI's safeAreaPadding on the stack
                            // reached the main screen but not pages pushed over it (Feelings' Negative
                            // and Positive sat under the bar).
                            .background(
                                // A sink gives the space back gradually, on the sink's own curve
                                // and timing, so pages glide down as the bar goes (and up as it
                                // comes), rather than jumping once it's gone.
                                NavigationBottomInset(
                                    height: nowPlayingBarShown && !nowPlayingBarSinking ? nowPlayingBarHeight : 0,
                                    instant: rowFlight != nil || buttonMorph != nil
                                )
                                    .frame(width: 0, height: 0)
                            )
                    }
                    .environment(\.setHomePagePushed, { homePagePushed = $0 })
                    // Up and not sinking: a sink hands its space back as it goes.
                    .environment(\.nowPlayingBarShown, nowPlayingBarShown && !nowPlayingBarSinking)
                    if nowPlayingBarShown {
                        // A flying row stands in for the bar: the real one comes in only as it
                        // lands, unseen under it (no slide of its own), and its contents fade in
                        // as the stand-in fades out. Switching to another meditation while the
                        // bar is up flies nothing: the bar's contents just roll over.
                        NowPlayingBar(contentHidden: rowFlight != nil)
                            // A stop sinks it down and fades it, explicitly, before it goes: a
                            // removal transition here didn't run.
                            .offset(y: nowPlayingBarSinking ? nowPlayingBarHeight + bottomSafeInset : 0)
                            .opacity(nowPlayingBarSinking ? 0 : 1)
                            // Measured outside the sink's offset (and not while sinking), so a
                            // flight lands where the bar sits, not where it sank to.
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                if !nowPlayingBarSinking { nowPlayingBarFrame = frame }
                            }
                            .transition(rowFlight == nil && buttonMorph == nil
                                ? AnyTransition.asymmetric(insertion: .move(edge: .bottom), removal: .identity)
                                : .identity)
                            .zIndex(1)
                    }
                }
                .environment(\.rowInFlight, rowFlight?.url)
                .onChange(of: player.currentTitle) { _, title in
                    if !title.isEmpty { lastBarTitle = title }
                }
                .environment(\.openNowPlaying, { openNowPlaying() })
                .onChange(of: geo.safeAreaInsets.bottom, initial: true) { _, inset in bottomSafeInset = inset }
                .onChange(of: wantsNowPlayingBar, initial: true) { _, wants in
                    // Started again while it was sinking: bring it back up.
                    if wants && nowPlayingBarSinking {
                        withAnimation(.spring(duration: 0.3, bounce: 0.15)) { nowPlayingBarSinking = false }
                        return
                    }
                    guard wants != nowPlayingBarShown else { return }
                    // In an editor, the bar shrinks back into its Play button rather than sinking.
                    if !wants, let button = buttonToCollapseInto() {
                        collapseIntoButton(button)
                        return
                    }
                    if !wants {
                        withAnimation(.easeIn(duration: 0.25)) {
                            nowPlayingBarSinking = true
                        } completion: {
                            guard nowPlayingBarSinking else { return }
                            if !wantsNowPlayingBar { nowPlayingBarShown = false }
                            nowPlayingBarSinking = false
                        }
                        return
                    }
                    // Started from an editor's Play button: the button grows into the bar.
                    if wants, let button = takeButtonPlay() {
                        expandFromButton(button)
                        return
                    }
                    // From the main screen, the row that started flies down into the bar,
                    // background and all. A stop just slides the bar away.
                    // The bar itself comes in when the stand-in lands, so no empty strip opens
                    // at the bottom while it's on its way.
                    if wants, homeIsInFront, let url = player.currentSourceURL,
                       let row = visibleRowFrame(url, in: geo) {
                        flyRow(url, title: player.currentTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : player.currentTitle,
                               from: row)
                        return
                    }
                    withAnimation(.spring(duration: 0.3, bounce: 0.15)) { nowPlayingBarShown = wants }
                }
                .environment(\.openPanel, { setPanel(open: true) })
                .environment(\.panelIsOpen, panelOpen)
                .allowsHitTesting(!panelOpen)
                .overlay {
                    // While the panel is open, a tap or a leftward drag on the main screen closes it.
                    if panelOpen {
                        Color.black.opacity(0.0001)
                            .onTapGesture { setPanel(open: false) }
                            .gesture(closeDrag(panelWidth: panelWidth))
                    }
                }
                .modifier(PanelSlide(drag: drag, panelOpen: panelOpen, panelWidth: panelWidth, canvas: palette.canvas))
            }
        }
        .overlay { rowFlightLayer }
        // med.nxhx.org/m/<id> universal links and brownie://m/<id> open the store item.
        .onOpenURL { url in
            if url == WidgetShared.feelingsURL {
                setPanel(open: false)
                mainPath = []
                EditorRequest.shared.openFeelings = true
                return
            }
            guard let id = MeditationStore.recordName(from: url) else { return }
            setPanel(open: false)
            MeditationStore.shared.openedLinkID = id
        }
    }

    /// Opens the playing meditation's editor: closes the panel, pops any page the panel opened,
    /// and asks the home list (which holds the editor) to push it.
    private func openNowPlaying() {
        guard let url = player.currentSourceURL else { return }
        if panelOpen { setPanel(open: false) }
        if mainPath.isEmpty {
            EditorRequest.shared.url = url
        } else {
            // The panel's page pops first; pushing the editor while that pop runs garbles both.
            mainPath = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { EditorRequest.shared.url = url }
        }
    }

    /// The row's fill, if it's on screen now.
    private func visibleRowFrame(_ url: URL, in geo: GeometryProxy) -> CGRect? {
        guard !UIAccessibility.isReduceMotionEnabled,
              let frame = HomeRowFrames.shared.frames[url],
              frame.intersects(geo.frame(in: .global)) else { return nil }
        return frame
    }

    private func flyRow(_ url: URL, title: String, from: CGRect) {
        // Drop and catch: the hop and fall are one thrown arc under constant gravity, so its
        // time follows from the drop: up at v0 to the hop's height, then down to the bar.
        let barTop = nowPlayingBarFrame.isEmpty ? from.maxY + 400 : nowPlayingBarFrame.minY
        let drop = Double(max(0, barTop + (nowPlayingBarFrame.isEmpty ? 28 : nowPlayingBarFrame.height / 2) - from.midY))
        let toss = RowFlightView.Toss.random()
        let gravity = 6800.0, hop = Double(toss.hop)
        let v0 = (2 * gravity * hop).squareRoot()
        let fall = min(0.55, max(0.22, (v0 + (v0 * v0 + 2 * gravity * drop).squareRoot()) / gravity))
        let duration = fall + RowFlightView.catchDuration
        let flight = RowFlight(url: url, title: title, from: from, fallShare: CGFloat(fall / duration), toss: toss)
        rowFlight = flight
        rowFlightProgress = 0
        // The next turn, so the stand-in is drawn over the row before it moves. Linear: the
        // view shapes its own timing (gravity, then the catch's settle) from the progress.
        DispatchQueue.main.async {
            withAnimation(.linear(duration: duration)) {
                rowFlightProgress = 1
            } completion: {
                guard rowFlight?.id == flight.id else { return }
                // The real bar slips in under the stand-in, with no animation, so the pages
                // make room for it while it's covered...
                if !nowPlayingBarShown && wantsNowPlayingBar {
                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) { nowPlayingBarShown = true }
                }
                // ...then the stand-in, which by now looks exactly like it, goes at once: no
                // crossfade, which only dimmed the two copies as they passed. The row takes its
                // playing look with its own fade.
                DispatchQueue.main.async {
                    guard rowFlight?.id == flight.id else { return }
                    // Not withAnimation, and not disabling animations either: the row's own
                    // fade still has to run.
                    rowFlight = nil
                }
            }
        }
    }

    /// The editor's Play button, if it was just pressed: where the bar grows from.
    private func takeButtonPlay() -> CGRect? {
        let morph = PlayButtonMorph.shared
        defer { morph.requestedAt = nil }
        guard !UIAccessibility.isReduceMotionEnabled,
              let pressed = morph.requestedAt, Date().timeIntervalSince(pressed) < 2,
              !morph.restFrame.isEmpty else { return nil }
        return morph.restFrame
    }

    /// The Play button of the editor on screen, if there is one: where a stop shrinks the bar.
    private func buttonToCollapseInto() -> CGRect? {
        let morph = PlayButtonMorph.shared
        guard !UIAccessibility.isReduceMotionEnabled, morph.editorsShown > 0, !panelOpen,
              !morph.restFrame.isEmpty, !nowPlayingBarFrame.isEmpty else { return nil }
        return morph.restFrame
    }

    /// The button stretches into the bar: its circle widens to the bar's width and squares
    /// off, the play glyph goes and the bar's live contents come up on it. Then, as with a
    /// landed row, the real bar slips in under it unseen and the stand-in goes.
    private func expandFromButton(_ button: CGRect) {
        let morph = ButtonMorph(button: button, expanding: true, title: "")
        buttonMorph = morph
        buttonMorphProgress = 0
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.3, bounce: 0.35), completionCriteria: .removed) {
                buttonMorphProgress = 1
            } completion: {
                guard buttonMorph?.id == morph.id else { return }
                if !nowPlayingBarShown && wantsNowPlayingBar {
                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) { nowPlayingBarShown = true }
                }
                DispatchQueue.main.async {
                    if buttonMorph?.id == morph.id { buttonMorph = nil }
                }
            }
        }
    }

    /// The reverse: the real bar goes at once under a stand-in of it, which narrows back into
    /// the round button; then the real button shows under it and the stand-in goes.
    private func collapseIntoButton(_ button: CGRect) {
        let morph = ButtonMorph(button: button, expanding: false, title: lastBarTitle)
        PlayButtonMorph.shared.held = true
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            buttonMorph = morph
            buttonMorphProgress = 1
            nowPlayingBarShown = false
        }
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.28, bounce: 0.35), completionCriteria: .removed) {
                buttonMorphProgress = 0
            } completion: {
                guard buttonMorph?.id == morph.id else { return }
                PlayButtonMorph.shared.held = false
                DispatchQueue.main.async {
                    if buttonMorph?.id == morph.id { buttonMorph = nil }
                }
            }
        }
    }

    /// Where a flight lands: the bar's frame, run down under the home indicator. The bar isn't
    /// up yet, so this is where it last was (it always sits in the same place), or a guess
    /// the first time.
    /// Worked out from the screen's bottom, the home indicator's inset and the bar's height, not
    /// from where the bar was last measured: that may have been while the keyboard was up and
    /// lifted it, which once sent the editor's Play morph into a keyboard-sized square first.
    private func rowFlightTarget(screen: CGRect) -> CGRect {
        let height = nowPlayingBarFrame.isEmpty ? 56 : nowPlayingBarFrame.height
        // The window's own inset leaves the keyboard out, unlike the safe area's.
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let inset = window?.safeAreaInsets.bottom ?? bottomSafeInset
        let top = screen.maxY - inset - height
        return CGRect(x: screen.minX, y: top, width: screen.width, height: screen.maxY - top)
    }

    /// The stand-in for a row on its way into the bar, its background and all, drawn over everything.
    @ViewBuilder
    private var rowFlightLayer: some View {
        GeometryReader { layer in
            if let flight = rowFlight {
                let screen = layer.frame(in: .global)
                RowFlightView(
                    progress: rowFlightProgress,
                    fallShare: flight.fallShare,
                    toss: flight.toss,
                    title: flight.title,
                    from: flight.from.offsetBy(dx: -screen.minX, dy: -screen.minY),
                    to: rowFlightTarget(screen: screen).offsetBy(dx: -screen.minX, dy: -screen.minY),
                    barHeight: nowPlayingBarFrame.isEmpty ? 56 : nowPlayingBarFrame.height,
                    palette: palette
                )
                .transition(.identity)
            }
            if let morph = buttonMorph {
                let screen = layer.frame(in: .global)
                ButtonMorphView(
                    progress: buttonMorphProgress,
                    button: morph.button.offsetBy(dx: -screen.minX, dy: -screen.minY),
                    bar: rowFlightTarget(screen: screen).offsetBy(dx: -screen.minX, dy: -screen.minY),
                    barHeight: nowPlayingBarFrame.isEmpty ? 56 : nowPlayingBarFrame.height,
                    expanding: morph.expanding,
                    title: morph.title,
                    palette: palette
                )
                .transition(.identity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func setPanel(open: Bool, then: (() -> Void)? = nil) {
        if open { panelMounted = true }
        withAnimation(.snappy(duration: 0.3)) {
            panelOpen = open
            drag.offset = 0
        } completion: {
            if !panelOpen && drag.offset == 0 { panelMounted = false }
            then?()
        }
    }

    private func closeDrag(panelWidth: CGFloat) -> some Gesture {
        // The overlay moves with the drag, so measure finger travel in a stationary space.
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                drag.offset = min(0, value.translation.width)
            }
            .onEnded { value in
                setPanel(open: value.predictedEndTranslation.width > -panelWidth / 3)
            }
    }
}

/// The editor's Play button and the bar morphing into each other.
private struct ButtonMorph {
    let id = UUID()
    /// The button's frame, in global coordinates.
    let button: CGRect
    /// Growing into the bar (a play), or shrinking back into the button (a stop).
    let expanding: Bool
    /// What the bar showed, for a shrink, whose stand-in can't read it from the player.
    let title: String
}

/// The Play button stretched into the now-playing bar, or back. `progress` is 0 at the
/// button (a circle in the bar's colour with the play glyph) and 1 at the bar (full width,
/// square corners, run down under the home indicator, the bar's contents on it); a spring
/// drives it with a real bounce: growing, the bar's top edge overshoots up and settles; shrinking,
/// the circle squeezes small and springs back. The hand-off waits until it has fully settled.
private struct ButtonMorphView: View, Animatable {
    var progress: CGFloat
    let button: CGRect
    let bar: CGRect
    let barHeight: CGFloat
    let expanding: Bool
    let title: String
    let palette: AppPalette

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        let t = progress
        let s = min(max(t, 0), 1)
        let width = max(button.width * 0.85, Self.lerp(button.width, bar.width, t))
        let height = max(button.height * 0.85, Self.lerp(button.height, bar.height, t))
        let center = CGPoint(x: Self.lerp(button.midX, bar.midX, t), y: Self.lerp(button.midY, bar.midY, t))
        let corner = min(height / 2, max(0, Self.lerp(button.height / 2, 0, s)))
        // The top part, where the glyph and then the bar's line sit.
        let lineHeight = Self.lerp(button.height, barHeight, s)
        let glyph = 1 - Self.smoothstep(s / 0.35)
        let contents = Self.smoothstep((s - 0.45) / 0.45)

        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(palette.highlight)
                // Lit like the bar it becomes.
                .leafLitInPlace()
            // The bar's top hairline, coming in as it becomes the bar.
            CardEdgeLine().opacity(Double(s))
            Image(systemName: "play.fill")
                .font(.title2)
                .foregroundStyle(palette.tint)
                .frame(width: width, height: lineHeight)
                .opacity(glyph)
            Group {
                if expanding {
                    NowPlayingBarContent()
                } else {
                    // A stop has already reset the player, so just the title it had.
                    Text(title)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .padding(.leading, 42)
                        .padding(.trailing, 110)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: width, height: barHeight)
            .opacity(contents)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: .black.opacity(0.18 * (1 - s)), radius: 8, y: 3)
        .position(center)
    }
}

/// A meditation row flying into the now-playing bar.
private struct RowFlight {
    let id = UUID()
    let url: URL
    let title: String
    /// The row's fill, in global coordinates.
    let from: CGRect
    /// How much of the flight is the fall; the rest is the catch.
    let fallShare: CGFloat
    /// This flight's own hop, drift, turn and springiness.
    let toss: RowFlightView.Toss
}

/// The shadows of a few leafy twigs, laid out once per drop in screen points (generously
/// past a phone's screen), for the falling row card to pass through. Branch lines cross the
/// screen; twigs come off them, each ending in a cluster of pointed-oval leaves of mixed
/// sizes, turned every which way. Each leaf's shadow is softer or crisper as if it hung
/// further from or nearer to the card, and each sways a little about its stem.
/// The one canopy over the main screen, the same every launch: its light falls on the
/// meditation rows (fixed to the screen, so they slide through it as the list scrolls) and on
/// a row's card as it falls into the now-playing bar. Rendered once into a light mask (see
/// `LeafShadows.mask`) and again only if the screen's size changes; LeafLight.metal lights
/// with it.
@MainActor final class LeafCanopy {
    /// Everything about the leaf light, on or off.
    static let enabled = true
    static let shared = LeafCanopy()

    private(set) var size: CGSize = .zero
    /// The one mask, for both colour schemes: the same airy pattern of crisp leaves and a few
    /// soft sunflecks, so only the light's colours differ between light and dark mode.
    private var mask: CGImage?

    nonisolated static let blurScale: CGFloat = 0.65

    /// The light in the shade (the sky's only) and in full sun, as multipliers of a surface's
    /// colour. In both, the cards are mostly in sun, which leaves them near their own colour,
    /// and the leaves' shade is a deepening. On light mode's near-white cards the sun is a faint
    /// warm-white tint and the shade soft and faintly warm, to sit with the cream page; on dark
    /// mode's dark cards the sun warms a little more and the shade is deep and cool.
    nonisolated static func light(_ scheme: ColorScheme) -> (shade: SIMD3<Float>, sun: SIMD3<Float>) {
        scheme == .dark
            ? (SIMD3(0.55, 0.6, 0.74), SIMD3(1.08, 1.05, 0.97))
            : (SIMD3(0.83, 0.82, 0.79), SIMD3(1.02, 1.01, 0.985))
    }

    nonisolated static func shader(_ canopy: (mask: CGImage, size: CGSize)?, scheme: ColorScheme,
                                   origin: CGPoint, size: CGSize,
                                   scale: CGSize = CGSize(width: 1, height: 1), angle: Double = 0,
                                   strength: CGFloat = 1) -> Shader {
        let light = light(scheme)
        return ShaderLibrary.leafLight(
            .float2(origin), .float2(size), .float2(scale.width, scale.height),
            .float(angle * .pi / 180), .float2(canopy?.size ?? CGSize(width: 1, height: 1)),
            .image(Image(decorative: canopy?.mask ?? blank, scale: 1)),
            .float3(light.shade.x, light.shade.y, light.shade.z), .float3(light.sun.x, light.sun.y, light.sun.z),
            .float(strength)
        )
    }

    /// A 1×1 white image, for when there's no mask.
    nonisolated static let blank: CGImage = {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return ctx.makeImage()!
    }()

    /// The mask for the current screen, rendering it if it isn't yet.
    func current(_ scheme: ColorScheme) -> (mask: CGImage, size: CGSize)? {
        guard Self.enabled else { return nil }
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.bounds.size ?? .zero
        guard screen.width > 0, screen.height > 0 else { return nil }
        if screen != size { mask = nil; size = screen }
        if mask == nil {
            var rng = SeededRandom(seed: 0xB0_5C_A7_0E)
            let leaves = LeafShadows.random(using: &rng)
            mask = leaves.mask(size: screen, blurScale: Self.blurScale, airy: true, using: &rng)
        }
        return mask.map { ($0, size) }
    }
}

/// SplitMix64: the same numbers from the same seed, every time.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The hairline edge that sets the main screen's cards (rows, the now-playing bar and the
/// stand-ins between them) off the page: one physical pixel, drawn inside the shape and over
/// the leaf light, darker in light mode and lighter in dark mode.
enum CardEdge {
    static func color(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
    }
}

/// A card's hairline edge all round its `shape`.
struct CardEdgeBorder<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        shape.strokeBorder(CardEdge.color(scheme), lineWidth: 1 / displayScale)
            .allowsHitTesting(false)
    }
}

/// The now-playing bar's hairline edge, along its top only (it's full width and flush with
/// the bottom). Put it at the top of the bar.
struct CardEdgeLine: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(CardEdge.color(scheme))
            .frame(height: 1 / displayScale)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Lights this view with the canopy's light where it is on screen: `origin` is where its
    /// middle is, `size` its own size, `scale` and `angle` (degrees) how it's drawn there.
    func leafLit(origin: CGPoint, size: CGSize, scale: CGSize = CGSize(width: 1, height: 1),
                 angle: Double = 0, strength: CGFloat = 1) -> some View {
        modifier(LeafLit(origin: origin, size: size, scale: scale, angle: angle, strength: strength))
    }

    /// Lit by the canopy where it sits on screen, wherever that is as the page scrolls.
    func leafLitInPlace() -> some View {
        modifier(LeafLitInPlace())
    }
}

private struct LeafLit: ViewModifier {
    let origin: CGPoint, size: CGSize, scale: CGSize, angle: Double, strength: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let canopy = LeafCanopy.shared.current(scheme)
        content.colorEffect(
            LeafCanopy.shader(canopy, scheme: scheme, origin: origin, size: size, scale: scale, angle: angle, strength: strength),
            isEnabled: canopy != nil && strength > 0
        )
    }
}

private struct LeafLitInPlace: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let canopy = LeafCanopy.shared.current(scheme)
        let scheme = scheme
        content.visualEffect { content, proxy in
            let frame = proxy.frame(in: .global)
            return content.colorEffect(
                LeafCanopy.shader(canopy, scheme: scheme, origin: CGPoint(x: frame.midX, y: frame.midY), size: frame.size),
                isEnabled: canopy != nil
            )
        }
    }
}

struct LeafShadows {
    struct Leaf {
        var stem: CGPoint
        var length: CGFloat
        var width: CGFloat
        var angle: Double
        var blur: CGFloat
        var phase: Double
    }
    struct Twig {
        var from: CGPoint
        var control: CGPoint
        var to: CGPoint
        var width: CGFloat
        var blur: CGFloat
    }
    var leaves: [Leaf] = []
    var twigs: [Twig] = []

    /// Sky light over sunlight, so shade is a cool blue-grey: card × this × the effect's opacity.
    static let shade = Color(red: 0.62, green: 0.68, blue: 0.82)
    /// Softness levels, each drawn as one blurred layer.
    static let blurs: [CGFloat] = [2, 4, 7, 10]

    static func random<R: RandomNumberGenerator>(using rng: inout R) -> LeafShadows {
        var out = LeafShadows()
        func point(_ p: CGPoint, _ angle: Double, _ distance: CGFloat) -> CGPoint {
            CGPoint(x: p.x + CGFloat(cos(angle)) * distance, y: p.y + CGFloat(sin(angle)) * distance)
        }
        // Branches spaced down the screen, each coming in from one side at a slant.
        let branchCount = Int.random(in: 6...7, using: &rng)
        for b in 0..<branchCount {
            let fromLeft = Bool.random(using: &rng)
            let y = -100 + CGFloat(b) * 1200 / CGFloat(branchCount) + .random(in: 0...160, using: &rng)
            let start = CGPoint(x: fromLeft ? -60 : 500, y: y)
            let heading = (fromLeft ? 0 : Double.pi) + Double.random(in: -0.55...0.55, using: &rng)
            let length = CGFloat.random(in: 280...480, using: &rng)
            let end = point(start, heading, length)
            let bend = CGFloat.random(in: -50...50, using: &rng)
            let mid = CGPoint(x: (start.x + end.x) / 2 - CGFloat(sin(heading)) * bend,
                              y: (start.y + end.y) / 2 + CGFloat(cos(heading)) * bend)
            let branchBlur = blurs.randomElement(using: &rng)!
            out.twigs.append(Twig(from: start, control: mid, to: end, width: .random(in: 2.5...4.5, using: &rng), blur: branchBlur))
            // Twigs off it, alternating sides, toward its far end mostly.
            var along: CGFloat = .random(in: 0.25...0.4, using: &rng)
            var side: Double = Bool.random(using: &rng) ? 1 : -1
            while along < 1.0 {
                let t = along
                let base = CGPoint(
                    x: (1 - t) * (1 - t) * start.x + 2 * (1 - t) * t * mid.x + t * t * end.x,
                    y: (1 - t) * (1 - t) * start.y + 2 * (1 - t) * t * mid.y + t * t * end.y)
                let twigAngle = heading + side * Double.random(in: 0.5...1.1, using: &rng)
                let twigLength = CGFloat.random(in: 25...65, using: &rng)
                let tip = point(base, twigAngle, twigLength)
                let twigBlur = blurs.randomElement(using: &rng)!
                out.twigs.append(Twig(from: base, control: point(base, twigAngle + side * 0.2, twigLength * 0.5),
                                      to: tip, width: .random(in: 1.2...2.2, using: &rng), blur: twigBlur))
                // A cluster of leaves along the twig and at its tip.
                for k in 0..<Int.random(in: 3...5, using: &rng) {
                    let stem = point(base, twigAngle, twigLength * (k == 0 ? 1 : CGFloat.random(in: 0.35...0.9, using: &rng)))
                    let leafLength = CGFloat.random(in: 40...90, using: &rng)
                    out.leaves.append(Leaf(
                        stem: stem,
                        length: leafLength,
                        width: leafLength * .random(in: 0.3...0.46, using: &rng),
                        angle: twigAngle + Double.random(in: -1.0...1.0, using: &rng),
                        blur: Bool.random(using: &rng) ? twigBlur : blurs.randomElement(using: &rng)!,
                        phase: .random(in: 0...(2 * .pi), using: &rng)
                    ))
                }
                along += .random(in: 0.12...0.22, using: &rng)
                side = -side
            }
        }
        return out
    }

    private static func leafPath(_ leaf: Leaf, sway: Double) -> Path {
        // A pointed oval, from the stem out, turned about the stem.
        let l = leaf.length, w = leaf.width / 2
        var p = Path()
        p.move(to: .zero)
        p.addCurve(to: CGPoint(x: l, y: 0), control1: CGPoint(x: l * 0.25, y: -w * 1.3), control2: CGPoint(x: l * 0.75, y: -w * 1.1))
        p.addCurve(to: .zero, control1: CGPoint(x: l * 0.75, y: w * 1.1), control2: CGPoint(x: l * 0.25, y: w * 1.3))
        return p.applying(CGAffineTransform(translationX: leaf.stem.x, y: leaf.stem.y)
            .rotated(by: CGFloat(leaf.angle + sway)))
    }


    /// The light that gets through, over a screen of `size` points, at half resolution (it's
    /// all soft): white in sun, black in shade. Behind the near leaves, a few clumps of far
    /// foliage throw a soft shade, with the sun coming through their gaps as small soft
    /// ellipses all drawn out the same way, as the sun's own image through pinholes is.
    /// `airy` (what the canopy uses): mostly sun. Far foliage is sparser, smaller and only half shade,
    /// so the near leaves read as leaves, and its sunflecks are fewer, bigger and softer.
    @MainActor func mask<R: RandomNumberGenerator>(size: CGSize, blurScale: CGFloat = 1, airy: Bool = false,
                                                   using rng: inout R) -> CGImage? {
        let leaves = self
        var clumps: [(CGPoint, CGFloat)] = []
        for i in stride(from: 0, to: self.leaves.count, by: airy ? 5 : 2) {
            let leaf = self.leaves[i]
            clumps.append((CGPoint(x: leaf.stem.x + .random(in: -40...40, using: &rng), y: leaf.stem.y + .random(in: -40...40, using: &rng)),
                           airy ? .random(in: 35...60, using: &rng) : .random(in: 55...95, using: &rng)))
        }
        var flecks: [(CGPoint, CGFloat)] = []
        for clump in clumps {
            for _ in 0..<(airy ? Int.random(in: 1...3, using: &rng) : Int.random(in: 3...7, using: &rng)) {
                let a = Double.random(in: 0...(2 * .pi), using: &rng), d = clump.1 * CGFloat.random(in: 0...(airy ? 0.6 : 0.8), using: &rng)
                flecks.append((CGPoint(x: clump.0.x + CGFloat(cos(a)) * d, y: clump.0.y + CGFloat(sin(a)) * d),
                               airy ? .random(in: 5...10, using: &rng) : .random(in: 3...8, using: &rng)))
            }
        }
        let farShade: Color = airy ? Color(white: 0.5) : .black
        let fleckBlur: CGFloat = airy ? 4.5 : 2.5
        let renderer = ImageRenderer(content:
            Canvas { ctx, _ in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                ctx.drawLayer { far in
                    far.addFilter(.blur(radius: 16 * blurScale))
                    for (c, r) in clumps {
                        far.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r * 0.8, width: r * 2, height: r * 1.6)), with: .color(farShade))
                    }
                }
                ctx.drawLayer { sun in
                    sun.addFilter(.blur(radius: fleckBlur * blurScale))
                    for (c, r) in flecks {
                        // The sun's disc, drawn out along one slant.
                        var fleck = Path(ellipseIn: CGRect(x: -r * 1.5, y: -r, width: r * 3, height: r * 2))
                        fleck = fleck.applying(CGAffineTransform(rotationAngle: 0.5).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
                        sun.fill(fleck, with: .color(.white))
                    }
                }
                leaves.draw(in: &ctx, time: 0, color: .black, blurScale: blurScale)
            }
            .frame(width: size.width, height: size.height)
        )
        renderer.scale = 0.5
        return renderer.cgImage
    }

    func draw(in ctx: inout GraphicsContext, time: Double, color: Color = LeafShadows.shade, blurScale: CGFloat = 1) {
        // The whole bough moves a touch in the wind, and each leaf twists on its stem.
        let drift = CGFloat(sin(time * 2.1)) * 2
        for blur in Self.blurs {
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: blur * blurScale))
                layer.translateBy(x: drift, y: drift * 0.5)
                for twig in twigs where twig.blur == blur {
                    var path = Path()
                    path.move(to: twig.from)
                    path.addQuadCurve(to: twig.to, control: twig.control)
                    layer.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: twig.width, lineCap: .round))
                }
                for leaf in leaves where leaf.blur == blur {
                    layer.fill(Self.leafPath(leaf, sway: 0.08 * sin(time * 2.6 + leaf.phase)), with: .color(color))
                }
            }
        }
    }
}

/// A row card dropped into the now-playing bar and caught there. It stays the same card the
/// whole way, with its title on it, so you can follow it. `progress` runs linearly from 0 to
/// 1; the view turns it into two phases:
/// - the fall (`fallShare` of the flight): plucked off the row with a little hop, then down
///   under gravity. On the way it drifts a little to one side and turns a few degrees, like
///   a card tossed rather than one sliding on a rail, stretching with its speed, lifted on a
///   shadow;
/// - the catch: as it reaches the bar's place it spreads into the bar's width, square corners
///   and highlight, the bar's own live contents (`NowPlayingBarContent`) coming up on it as
///   the row's title goes. The impact is a set of damped springs, in real seconds: it squashes
///   and rebounds, dips under its weight and bobs back, and its tilt slaps flat with a small
///   rock past level. Every spring is faded out by the end, so the last frame is exactly the
///   bar it hands over to.
private struct RowFlightView: View, Animatable {
    static let catchDuration: Double = 0.55
    /// The leaf light (`LeafCanopy`): the card leaves its row lit just as the row was, falls
    /// through the light, and lands lit just as the bar is.
    static var dappled: Bool { LeafCanopy.enabled }

    /// What makes each drop a little different: how high it hops, which way and how far it
    /// drifts, how far it turns (always the way it drifts), and how quick its springs are.
    struct Toss {
        var hop: CGFloat
        var drift: CGFloat
        var tilt: Double
        var springiness: Double

        /// The side the last one drifted to. A fair coin flip often lands the same way three
        /// or four times running, which reads as "always right", so it mostly switches sides
        /// and only now and then goes the same way twice.
        @MainActor private static var lastSide: CGFloat = 1

        @MainActor static func random() -> Toss {
            let side: CGFloat = Double.random(in: 0..<1) < 0.8 ? -lastSide : lastSide
            lastSide = side
            let drift = CGFloat.random(in: 10...26)
            return Toss(
                hop: .random(in: 20...38),
                drift: side * drift,
                // Further drift, more turn, with some looseness either way.
                tilt: Double(side) * (1.5 + Double(drift) * 0.16 + .random(in: -0.6...0.6)),
                springiness: .random(in: 0.88...1.14)
            )
        }
    }

    var progress: CGFloat
    let fallShare: CGFloat
    let toss: Toss
    let title: String
    let from: CGRect
    let to: CGRect
    let barHeight: CGFloat
    let palette: AppPalette

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private static func clamp(_ t: CGFloat) -> CGFloat { min(max(t, 0), 1) }
    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let t = clamp(t)
        return t * t * (3 - 2 * t)
    }

    /// A damped spring let go at `t` seconds: `frequency` in Hz, `damping` as a ratio (1 is
    /// critical). `released` starts it displaced (1 at t = 0, swinging back through 0);
    /// otherwise it starts at 0 with a kick and comes back (a bump that peaks near 1).
    private static func spring(_ t: Double, frequency: Double, damping: Double, released: Bool) -> Double {
        let w = 2 * .pi * frequency
        let decay = exp(-damping * w * t)
        // Critically damped (or more): no swing, the plain form, as wd below would be 0.
        if damping >= 1 { return released ? decay * (1 + w * t) : w * t * decay * exp(1) }
        let wd = w * (1 - damping * damping).squareRoot()
        if released {
            return decay * (cos(wd * t) + damping * w / wd * sin(wd * t))
        }
        // Scaled so its first peak is about 1.
        let peakT = atan(wd / (damping * w)) / wd
        let peak = exp(-damping * w * peakT) * sin(wd * peakT)
        return decay * sin(wd * t) / peak
    }

    var body: some View {
        let p = progress
        // 0...1 through each phase, and the catch in seconds.
        let fallT = Self.clamp(p / max(fallShare, 0.01))
        let catchT = Self.clamp((p - fallShare) / max(1 - fallShare, 0.01))
        let catchSeconds = Double(catchT) * Self.catchDuration
        let caught = catchT > 0
        // Fades every spring to nothing by the last frame, without touching their start.
        let settle = 1 - Self.smoothstep((catchT - 0.55) / 0.45)

        // Where the card is caught: its middle on the bar's content line.
        let caughtY = to.minY + barHeight / 2
        // The hop and fall: one parabola, as if tossed up off the row and left to gravity,
        // so it slows into the top of the hop and speeds up smoothly all the way down.
        // y = start + a·t² − b·t, through the bar at t = 1, topping out the hop above the
        // start (b²/4a = hop).
        let drop = max(0, caughtY - from.midY)
        let rootA = toss.hop.squareRoot() + (toss.hop + drop).squareRoot()
        let a = rootA * rootA
        let b = 2 * (a * toss.hop).squareRoot()
        let fallY = from.midY + a * fallT * fallT - b * fallT
        // How high above the row it is, 0...1 of the hop, and how fast it's going, 0...1.
        let height = Self.clamp((from.midY - fallY) / toss.hop)
        let speed = Self.clamp(abs(2 * a * fallT - b) / max(2 * a - b, 1))
        // The sideways drift eases out (it was given a little push to one side at the start),
        // and the turn builds through the fall as it goes.
        let driftX = toss.drift * (1 - (1 - fallT) * (1 - fallT))
        let fallTilt = toss.tilt * Double(Self.smoothstep(fallT * 1.1))

        // The catch: it spreads fast at the moment of impact and eases into place, a quick
        // spring with no overshoot, so it never pulls in from the screen's edges.
        let spread = caught
            ? Self.clamp(CGFloat(1 - Self.spring(catchSeconds, frequency: 3, damping: 1, released: true)) / 0.995)
            : 0
        let spreadOrDone = catchT >= 1 ? 1 : spread
        // The dip: pushed down by the impact, a bob back up past level, and settle.
        let dip = caught
            ? 10 * CGFloat(Self.spring(catchSeconds, frequency: 3.4 * toss.springiness, damping: 0.42, released: false)) * settle
            : 0
        // Squash and rebound: flattened as it lands, then a little tall, then still.
        let squash = caught
            ? 0.07 * CGFloat(Self.spring(catchSeconds, frequency: 5.2 * toss.springiness, damping: 0.38, released: false)) * settle
            : 0
        // The tilt it landed with slaps flat and rocks a touch past level.
        let rotation = caught
            ? toss.tilt * Self.spring(catchSeconds, frequency: 4.2 * toss.springiness, damping: 0.5, released: true) * Double(settle)
            : fallTilt

        let width = Self.lerp(from.width, to.width, spreadOrDone)
        let cardHeight = Self.lerp(from.height, to.height, spreadOrDone)
        let centerY = caught
            ? Self.lerp(caughtY, to.midY, spreadOrDone) + dip
            : fallY
        let centerX = Self.lerp(from.midX + toss.drift, to.midX, spreadOrDone)
        let center = CGPoint(x: caught ? centerX : from.midX + driftX, y: centerY)
        let corner = Self.lerp(14, 0, spreadOrDone)
        // It takes on the bar's colour as it falls, from the top of the hop down, so it
        // arrives already the bar's colour.
        let colour = max(Self.smoothstep((fallT - 0.2) / 0.8), spreadOrDone)

        // Stretched a little by its speed, up and down (least at the top of the hop), and
        // the stretch it still has as it lands melts into the squash.
        let fallStretch = 0.055 * speed
        let stretch = caught ? fallStretch * CGFloat(exp(-catchSeconds * 30)) - squash : fallStretch
        // Lifted toward you as it rises (a little bigger, with a softer shadow), and still
        // floating on a light shadow as it falls, until the bar takes it.
        let lift = (1 - spreadOrDone) * (0.45 + 0.55 * height)
        let liftScale = 1 + 0.045 * height * (1 - spreadOrDone)

        // The row's title rides on the card and heads for the bar's title line as the bar's
        // own contents come up in its place.
        let titleX = Self.lerp(14, 20 + 12 + 10, spreadOrDone)
        let titleCenterY = Self.lerp(from.height / 2, (barHeight - 40) / 2 + 11, spreadOrDone)
        let barContent = Self.smoothstep(spreadOrDone / 0.7)
        // The dappled light comes up as the card leaves the row and is gone by the time it's
        // the bar, so it starts and ends looking exactly like what it replaces.
        // Lit all the way: the row it leaves and the bar it becomes are both in the light.
        let dapple: CGFloat = Self.dappled ? 1 : 0
        let xScale = (1 - stretch * 0.6) * liftScale, yScale = (1 + stretch) * liftScale

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(palette.card.mix(with: palette.highlight, by: Double(colour)))
                .background(
                    RoundedRectangle(cornerRadius: corner, style: .continuous).fill(palette.canvas)
                )
                // Lit where it is on screen, as its row was; the title isn't, so it stays
                // as readable as on the row.
                .leafLit(origin: center, size: CGSize(width: width, height: cardHeight),
                         scale: CGSize(width: xScale, height: yScale), angle: rotation, strength: dapple)
                // The row's hairline edge, all round, giving way to the bar's along the top
                // as it spreads out into the bar.
                .overlay {
                    CardEdgeBorder(shape: RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .opacity(Double(1 - spreadOrDone))
                }
                .overlay(alignment: .top) { CardEdgeLine().opacity(Double(spreadOrDone)) }
                .shadow(color: .black.opacity(0.16 * lift), radius: 5 + 9 * lift, y: 2 + 7 * lift)
            Text(title)
                .font(.body)
                .fontWeight(.medium)
                .lineLimit(1)
                .foregroundStyle(Color.primary)
                .frame(width: max(0, width - titleX - 110), height: 22, alignment: .leading)
                .offset(x: titleX, y: titleCenterY - 11)
                .opacity(1 - barContent)
            NowPlayingBarContent()
                .frame(width: width, height: barHeight)
                .opacity(barContent)
        }
        .frame(width: width, height: cardHeight, alignment: .topLeading)
        .scaleEffect(x: xScale, y: yScale)
        .rotationEffect(.degrees(rotation))
        .position(center)
    }
}

/// Pulls the panel out with a swipe from the screen's left edge. It hangs a UIKit edge-pan
/// recognizer on the main screen's navigation controller, so it never holds up the list's
/// scrolling, and it only starts while the main screen is the top page and nothing covers it.
struct PanelEdgePan: UIViewRepresentable {
    var isEnabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIView(context: Context) -> PanelEdgePanView {
        let view = PanelEdgePanView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: PanelEdgePanView, context: Context) {
        uiView.isEnabled = isEnabled
        uiView.onChanged = onChanged
        uiView.onEnded = onEnded
    }

    final class PanelEdgePanView: UIView {
        var isEnabled = true
        /// A separate object, since UIView already has its own gestureRecognizerShouldBegin(_:).
        private lazy var panDelegate = PanDelegate(view: self)
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var recognizer: UIScreenEdgePanGestureRecognizer?
        private weak var navigationController: UINavigationController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Once added, it stays on the navigation controller even while this view is
            // out of the window behind a pushed page; shouldBegin keeps it quiet then.
            guard window != nil, recognizer == nil else { return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard recognizer == nil, let nav = owningNavigationController() else { return }
            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.edges = .left
            pan.delegate = panDelegate
            nav.view.addGestureRecognizer(pan)
            recognizer = pan
            navigationController = nav
        }

        private func owningNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController, let nav = vc.navigationController {
                    return nav
                }
                responder = current.next
            }
            return nil
        }

        /// Only on the main screen itself: not behind a pushed page or a sheet.
        fileprivate var shouldBeginPan: Bool {
            guard isEnabled, let nav = navigationController else { return false }
            return nav.viewControllers.count == 1 && nav.presentedViewController == nil
        }

        private final class PanDelegate: NSObject, UIGestureRecognizerDelegate {
            weak var view: PanelEdgePanView?

            init(view: PanelEdgePanView) { self.view = view }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                view?.shouldBeginPan ?? false
            }
        }

        @objc private func handle(_ pan: UIScreenEdgePanGestureRecognizer) {
            let translation = pan.translation(in: pan.view).x
            switch pan.state {
            case .began, .changed:
                onChanged(translation)
            case .ended:
                onEnded(translation, pan.velocity(in: pan.view).x)
            case .cancelled, .failed:
                onEnded(0, 0)
            default:
                break
            }
        }
    }
}

/// Extra bottom safe area for every page of the navigation stack it sits in: the now-playing
/// bar's height, set as the navigation controller's additionalSafeAreaInsets so UIKit hands
/// it to each page it pushes.
struct NavigationBottomInset: UIViewRepresentable {
    var height: CGFloat
    /// Apply at once rather than gliding (the bar slipping in under a landed row).
    var instant = false

    func makeUIView(context: Context) -> InsetView {
        let view = InsetView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: InsetView, context: Context) {
        uiView.setHeight(height, instant: instant)
    }

    /// Drives the navigation controller's bottom inset frame by frame (SwiftUI doesn't
    /// animate a UIKit safe-area change): down on the bar's sink curve (ease-in, 0.25s),
    /// up on an ease-out as long as its spring (0.3s), from wherever it is now.
    final class InsetView: UIView {
        private var height: CGFloat = 0
        private var current: CGFloat = 0
        private var from: CGFloat = 0
        private var start: CFTimeInterval = 0
        private var link: CADisplayLink?
        private weak var navigationController: UINavigationController?

        func setHeight(_ target: CGFloat, instant: Bool) {
            guard target != height else { return }
            height = target
            if instant || window == nil {
                link?.invalidate(); link = nil
                current = target
                apply()
                return
            }
            from = current
            start = CACurrentMediaTime()
            if link == nil {
                let link = CADisplayLink(target: self, selector: #selector(step))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }

        @objc private func step() {
            let sinking = height < from
            let duration: CFTimeInterval = sinking ? 0.25 : 0.3
            let t = min(1, (CACurrentMediaTime() - start) / duration)
            // SwiftUI's .easeIn and .easeOut curves.
            let eased = sinking ? Self.bezier(t, 0.42, 0, 1, 1) : Self.bezier(t, 0, 0, 0.58, 1)
            current = from + (height - from) * eased
            apply()
            if t >= 1 {
                link?.invalidate(); link = nil
            }
        }

        /// y at x on a cubic bezier from (0,0) to (1,1) through (x1,y1), (x2,y2).
        private static func bezier(_ x: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
            func coord(_ u: Double, _ a: Double, _ b: Double) -> Double {
                3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u
            }
            var lo = 0.0, hi = 1.0
            for _ in 0..<24 {
                let mid = (lo + hi) / 2
                if coord(mid, x1, x2) < x { lo = mid } else { hi = mid }
            }
            return coord((lo + hi) / 2, y1, y2)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            if navigationController == nil {
                var responder: UIResponder? = self
                while let current = responder {
                    if let vc = current as? UIViewController, let nav = vc.navigationController {
                        navigationController = nav
                        break
                    }
                    responder = current.next
                }
            }
            guard let nav = navigationController,
                  nav.additionalSafeAreaInsets.bottom != current else { return }
            nav.additionalSafeAreaInsets.bottom = current
        }
    }
}

/// A drag's offset of the main screen, apart from `ContentView`'s own state.
@Observable final class PanelDrag {
    var offset: CGFloat = 0
}

/// Slides the main screen right by the panel's width (while open) plus any drag. Only this
/// reads the drag, so following a finger re-renders nothing else.
private struct PanelSlide: ViewModifier {
    let drag: PanelDrag
    let panelOpen: Bool
    let panelWidth: CGFloat
    let canvas: Color

    func body(content: Content) -> some View {
        let offset = max(0, min(panelWidth, (panelOpen ? panelWidth : 0) + drag.offset))
        content
            // The shadow comes from a plain shape behind the screen: a shadow on the
            // whole NavigationStack would re-render offscreen on every change.
            .background {
                if offset > 0 {
                    Rectangle()
                        .fill(canvas)
                        .shadow(color: .black.opacity(0.18), radius: 12)
                        .ignoresSafeArea()
                }
            }
            .offset(x: offset)
    }
}

/// A leftward pan on the panel's navigation controller that closes the panel. It only begins
/// for mostly-horizontal leftward motion, so the list still scrolls vertically; once it
/// begins it cancels the list's own scrolling and the row's tap.
struct PanelClosePan: UIViewRepresentable {
    var isEnabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIView(context: Context) -> PanelClosePanView {
        let view = PanelClosePanView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: PanelClosePanView, context: Context) {
        uiView.isEnabled = isEnabled
        uiView.onChanged = onChanged
        uiView.onEnded = onEnded
    }

    final class PanelClosePanView: UIView {
        var isEnabled = true
        private lazy var panDelegate = PanDelegate(view: self)
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var recognizer: UIPanGestureRecognizer?
        /// The list held still while the pan runs.
        private weak var heldScrollView: UIScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, recognizer == nil else { return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard recognizer == nil, let nav = owningNavigationController() else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.delegate = panDelegate
            nav.view.addGestureRecognizer(pan)
            recognizer = pan
        }

        private func owningNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController, let nav = vc.navigationController {
                    return nav
                }
                responder = current.next
            }
            return nil
        }

        fileprivate func shouldBegin(_ pan: UIPanGestureRecognizer) -> Bool {
            guard isEnabled else { return false }
            let v = pan.velocity(in: pan.view)
            return v.x < 0 && abs(v.x) > abs(v.y)
        }

        private final class PanDelegate: NSObject, UIGestureRecognizerDelegate {
            weak var view: PanelClosePanView?

            init(view: PanelClosePanView) { self.view = view }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                return view?.shouldBegin(pan) ?? false
            }

            /// Alongside the list's scrolling, which it then stops (see `handle`).
            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                   shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
                true
            }
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            // In the window's space, which nothing moves.
            let space = pan.view?.window
            let translation = pan.translation(in: space).x
            switch pan.state {
            case .began:
                // Hold the list under the finger still until the pan ends.
                var view = pan.view?.hitTest(pan.location(in: pan.view), with: nil)
                while let current = view {
                    if let scroll = current as? UIScrollView, scroll.isScrollEnabled {
                        scroll.isScrollEnabled = false
                        heldScrollView = scroll
                        break
                    }
                    view = current.superview
                }
                onChanged(translation)
            case .changed:
                onChanged(translation)
            case .ended:
                releaseScrollView()
                onEnded(translation, pan.velocity(in: space).x)
            case .cancelled, .failed:
                releaseScrollView()
                onEnded(0, 0)
            default:
                break
            }
        }

        private func releaseScrollView() {
            heldScrollView?.isScrollEnabled = true
            heldScrollView = nil
        }
    }
}
