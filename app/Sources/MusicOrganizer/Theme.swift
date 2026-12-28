import AppKit
import MusicOrganizerKit
import SwiftUI

/// The look the app is dressed in (Settings → App Layout; owner, 2026-10-03).
///
/// It's read once, when the app opens, and stays until the app is opened again. macOS
/// gives an app its highlight colour (a selected row, a ticked box, the ring round a text
/// field) only at that moment, so a look changed halfway would be half one and half the
/// other. Settings says so, and has a button that reopens the app.
///
/// The native look changes nothing: every value here is then macOS's own, so the app is
/// exactly as it was before there were looks. The other looks' colours are in the Kit
/// (`WarmPalette`, `MonoPalette`), where a test checks the words can be read on them.
struct Theme {
    let look: AppLook

    static let current = Theme(
        look: AppLook(saved: UserDefaults.standard.string(forKey: AppLook.key)))

    var isWarm: Bool { look == .warm }

    /// The black-and-white look's colours (Black and White, White and Black); nil in any
    /// other look.
    var mono: MonoPalette? { look.mono }

    // MARK: surfaces

    /// Behind the pages.
    var page: AnyShapeStyle {
        if let mono { return AnyShapeStyle(Color(mono.page)) }
        return isWarm ? AnyShapeStyle(Color(WarmPalette.page)) : AnyShapeStyle(.clear)
    }

    /// Behind the sidebar.
    var sidebar: AnyShapeStyle {
        // The black-and-white look's sidebar is the page's own colour, as the owner's
        // picture has it.
        if let mono { return AnyShapeStyle(Color(mono.page)) }
        return isWarm ? AnyShapeStyle(Color(WarmPalette.sidebar)) : AnyShapeStyle(.clear)
    }

    /// The player bar along the bottom.
    var bar: AnyShapeStyle {
        if let mono { return AnyShapeStyle(Color(mono.panel)) }
        return isWarm ? AnyShapeStyle(Color(WarmPalette.bar)) : AnyShapeStyle(.bar)
    }

    /// A panel beside or on a page (the lyrics beside the library, a list's footer).
    var panel: AnyShapeStyle {
        if let mono { return AnyShapeStyle(Color(mono.panel)) }
        return isWarm ? AnyShapeStyle(Color(WarmPalette.panel)) : AnyShapeStyle(.background.secondary)
    }

    /// A solid box to type in, on a page (Songs' search bar): never see-through.
    var field: AnyShapeStyle {
        if let mono { return AnyShapeStyle(Color(mono.card)) }
        return isWarm
            ? AnyShapeStyle(Color(WarmPalette.bar)) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
    }

    /// The line round it.
    var fieldEdge: AnyShapeStyle {
        if let mono { return AnyShapeStyle(Color(mono.text).opacity(mono.lineStrength)) }
        return AnyShapeStyle(.separator)
    }

    /// Whether a list or table draws macOS's own background behind its rows. Every look
    /// but the native one takes it away, so the page's colour shows through.
    var listBackground: Visibility { look == .native ? .automatic : .hidden }

    // MARK: words

    /// The colour of words; nil leaves them to macOS.
    var text: Color? {
        if let mono { return Color(mono.text) }
        return isWarm ? Color(WarmPalette.text) : nil
    }

    /// The type a heading is set in; nil is macOS's own. Apple's New York in the Warm Look
    /// and the black-and-white look: built into every Mac, so nothing is bundled.
    var headingDesign: Font.Design? { look == .native ? nil : .serif }

    // MARK: what macOS has to be told

    /// Where macOS keeps an app's own highlight colour, when it has one.
    private static let highlightKey = "AppleAccentColor"

    /// Called once, before any window is made.
    @MainActor
    func putOn() {
        Theme.saveHighlight(for: look)
        switch look {
        case .warm, .blackWhite: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case .whiteBlack: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .native: break
        }
    }

    /// The highlight colour that goes with a look, saved among the app's own settings
    /// (nothing of the Mac's is touched): orange for the Warm Look, yellow (the nearest to
    /// gold) for the black-and-white look, and for the native look none, which is whatever the Mac
    /// is set to. macOS reads it when the app opens.
    static func saveHighlight(for look: AppLook) {
        let saved = UserDefaults.standard
        switch look {
        case .warm: saved.set(WarmPalette.highlight, forKey: highlightKey)
        case .blackWhite, .whiteBlack: saved.set(MonoPalette.highlight, forKey: highlightKey)
        case .native: saved.removeObject(forKey: highlightKey)
        }
    }

    /// False when this copy of the app can't open itself again (one started from the
    /// build folder, not the app).
    @MainActor
    static var canReopen: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// What the helper runs, given this app's process number and where the app is: wait
    /// for the app to be gone (giving up after a quarter of a minute, so an app that
    /// didn't quit isn't opened again much later), then open it.
    static let waitThenOpen =
        "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 75 ]; do sleep 0.2; n=$((n+1)); done; "
        + "kill -0 \"$1\" 2>/dev/null || { sleep 0.5; open \"$2\"; }"

    /// Quit, and open again in the look that's been chosen.
    @MainActor
    static func reopen() {
        guard canReopen else { return }
        // A small helper waits for this app (and its engine, which lets go of the
        // library as it stops) to be gone, then opens the app again.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", Theme.waitThenOpen,
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path,
        ]
        guard (try? helper.run()) != nil else { return }
        NSApplication.shared.terminate(nil)
    }
}

extension Color {
    init(_ colour: RGB) {
        self.init(.sRGB, red: colour.red, green: colour.green, blue: colour.blue)
    }
}

extension NSColor {
    convenience init(_ colour: RGB) {
        self.init(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1)
    }
}

extension View {
    /// A window's or a sheet's whole content, in the look: its words' colour, and a
    /// surface behind it. Natively nothing changes.
    ///
    /// In the black-and-white look, too: every button with no style of its own is a black
    /// card with a white edge (`MonoCard`; white with a black edge in White and Black), and
    /// what macOS colours to show it's chosen (a ticked box, a switch that's on, the chosen
    /// radio button) is gold. A slider and a progress bar aren't chosen things: they're the
    /// words' colour (`levelTint`).
    /// The quieter words (`.secondary`) are the look's words let through less, as in the
    /// Warm Look: SwiftUI makes them from the first colour, whatever second one is given
    /// (measured, 2026-12-11), so making them as strong as the rest would be a change at
    /// each of them.
    @ViewBuilder
    func dressed(_ surface: KeyPath<Theme, AnyShapeStyle> = \.page) -> some View {
        if let mono = Theme.current.mono {
            foregroundStyle(Color(mono.text))
                .background(Theme.current[keyPath: surface])
                .buttonStyle(MonoCard())
                .tint(Color(mono.gold))
        } else if let text = Theme.current.text {
            foregroundStyle(text).background(Theme.current[keyPath: surface])
        } else {
            self
        }
    }

    /// Words in the look's colour, for the places that don't take it from their window
    /// (a table's cells are drawn apart from the page they're on).
    @ViewBuilder
    func lookText() -> some View {
        if let text = Theme.current.text { foregroundStyle(text) } else { self }
    }

    /// What's typed stays as it was typed. macOS corrects the spelling of whatever is typed in a
    /// window, and what's typed in this app is names, links and codes: a song's title was changed as
    /// it was put right in its details, and a search went looking for another word (found 2026-12-28).
    /// Said once where a window or a page begins: every box in it, and in the sheets it opens, goes by it.
    func typedAsTyped() -> some View { autocorrectionDisabled() }

    /// A page's main button (Play): filled with the highlight colour in the Warm Look, and
    /// in the black-and-white look a card with a whole edge of the words' colour and a glow
    /// (not gold: it isn't chosen, the owner's rule).
    @ViewBuilder
    func mainButton() -> some View {
        if Theme.current.mono != nil {
            buttonStyle(MonoCard(.main))
        } else if Theme.current.isWarm {
            buttonStyle(.borderedProminent)
        } else {
            self
        }
    }

    /// For a page that scrolls right up to the title bar. Every look but the native one has
    /// a see-through title bar (the Warm Look's glow shows in it, the black-and-white look's page
    /// runs to the top), so a list must stop below it, not slide under its buttons.
    /// Natively the title bar hides what's under it, and nothing changes.
    @ViewBuilder
    func belowTitleBar() -> some View {
        if Theme.current.look.seeThroughTitleBar { padding(.top, 1).clipped() } else { self }
    }

    /// A row of a list down the side (the sidebar's, Settings' groups), chosen or not. In
    /// the black-and-white look the chosen one is a solid gold bar with its words on it, drawn here
    /// rather than by macOS (`SidebarHighlightOff`): macOS's own is the highlight colour,
    /// and grey whenever the window isn't the one in front. `reach` is how far the bar
    /// goes past the row's words, across and up and down. Elsewhere nothing changes.
    @ViewBuilder
    func chosenRow(_ chosen: Bool, reach: CGSize = .zero) -> some View {
        if let mono = Theme.current.mono, chosen {
            foregroundStyle(Color(mono.textOnBar))
                .background {
                    RoundedRectangle(cornerRadius: MonoPalette.barCorner)
                        .fill(Color(mono.bar))
                        .padding(.horizontal, -reach.width)
                        .padding(.vertical, -reach.height)
                }
        } else {
            self
        }
    }

    /// A slider or a progress bar: in the black-and-white look the words' colour, not the
    /// gold that's kept for what's chosen. Elsewhere nothing changes.
    @ViewBuilder
    func levelTint() -> some View {
        if let mono = Theme.current.mono { tint(Color(mono.text)) } else { self }
    }

    /// A segmented switch: in the black-and-white look its chosen segment is gold (macOS
    /// draws it grey). Elsewhere nothing changes.
    @ViewBuilder
    func goldSegments() -> some View {
        if Theme.current.mono != nil { background(SegmentsInGold()) } else { self }
    }

    /// A heading: a page's or a section's title.
    func heading() -> some View { fontDesign(Theme.current.headingDesign) }
}

/// Tells the window it's put in to wear the look: the window's own colour behind
/// everything, and a title bar with no strip of its own, so the page's colour runs to the
/// top. Natively it does nothing.
struct WindowLook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard Theme.current.look.seeThroughTitleBar, let window else { return }
            window.backgroundColor = Theme.current.mono.map { NSColor($0.page) } ?? NSColor(WarmPalette.page)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }
    }
}

/// The black-and-white look's button (the owner, 2026-12-11, from their photo app; then "it
/// should be blck nd white, nd white nd blck, goldish color for selected items"): a card
/// with almost square corners, black with a white edge in Black and White, white with a
/// black edge in White and Black, its words the edge's colour, in small capitals of New
/// York, spaced out. A page's main button (`.main`) has the edge whole and a soft glow of
/// it; a card that's on or chosen (`.chosen`) is gold, edge, words and glow; one that takes
/// something away (a role of `.destructive`) has a red edge. Set once on a window's whole
/// content (`dressed()`), so a button with no style of its own takes it; a `.plain`,
/// `.borderless` or `.link` button keeps its own.
struct MonoCard: ButtonStyle {
    enum Edge { case plain, main, chosen }

    var edge: Edge = .plain

    init(_ edge: Edge = .plain) { self.edge = edge }

    func makeBody(configuration: Configuration) -> some View {
        Card(
            label: configuration.label, edge: edge,
            destructive: configuration.role == .destructive, pressed: configuration.isPressed)
    }

    private struct Card<Label: View>: View {
        let label: Label
        let edge: Edge
        let destructive: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize

        var body: some View {
            let mono = Theme.current.mono ?? .black
            let shape = RoundedRectangle(cornerRadius: MonoPalette.buttonCorner)
            let (line, words) = MonoCard.colours(mono, edge: edge, destructive: destructive)
            let small = controlSize == .small || controlSize == .mini
            label
                // Small capitals, not upper case: VoiceOver still reads the words as they are.
                .font(.system(small ? .footnote : .callout, design: .serif).weight(.medium).smallCaps())
                .tracking(MonoPalette.buttonTracking)
                .lineLimit(1)
                // A card's words are never cut short: the row around it gives way instead.
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(words)
                .padding(.horizontal, small ? 8 : 14)
                .padding(.vertical, small ? 3 : 6)
                .background(shape.fill(Color(mono.card)))
                .overlay(shape.strokeBorder(line, lineWidth: 1))
                .modifier(Glow(colour: line.opacity(0.35), on: (edge != .plain || destructive) && isEnabled))
                .contentShape(shape)
                .opacity(isEnabled ? (pressed ? 0.7 : 1) : 0.45)
        }
    }

    /// A card's edge and words.
    private static func colours(_ mono: MonoPalette, edge: Edge, destructive: Bool) -> (Color, Color) {
        if destructive { return (Color(mono.danger), Color(mono.danger)) }
        switch edge {
        case .plain: return (Color(mono.text).opacity(mono.lineStrength), Color(mono.text))
        case .main: return (Color(mono.text), Color(mono.text))
        case .chosen: return (Color(mono.gold), Color(mono.gold))
        }
    }

    /// The glow, only on a card that has one: a shadow of a clear colour still costs a
    /// shadow's drawing, card after card down a page.
    private struct Glow: ViewModifier {
        let colour: Color
        let on: Bool

        func body(content: Content) -> some View {
            if on { content.shadow(color: colour, radius: MonoPalette.glowRadius) } else { content }
        }
    }
}

/// In the black-and-white look, macOS's own highlight on the sidebar's chosen row is turned off, so
/// the solid gold bar drawn under it (`chosenRow`) shows as it is, whether the window is
/// the one in front or not. Put behind the sidebar's list; elsewhere it does nothing.
struct SidebarHighlightOff: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }

    func updateNSView(_ view: NSView, context: Context) { (view as? Finder)?.turnOff() }

    private final class Finder: NSView {
        private weak var list: NSTableView?
        private var watching = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The list is made beside this view, a moment after it.
            DispatchQueue.main.async { [weak self] in self?.turnOff() }
        }

        func turnOff() {
            guard Theme.current.mono != nil else { return }
            if list == nil { list = Self.sidebarList(near: self) }
            guard let list else { return }
            if list.selectionHighlightStyle != .none { list.selectionHighlightStyle = .none }
            guard !watching else { return }
            watching = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(selectionChanged), name: NSTableView.selectionDidChangeNotification,
                object: list)
        }

        /// SwiftUI may put macOS's highlight back as the list changes.
        @objc private func selectionChanged() {
            if let list, list.selectionHighlightStyle != .none { list.selectionHighlightStyle = .none }
        }

        /// The sidebar's list: the nearest one below this view's own surroundings.
        private static func sidebarList(near view: NSView) -> NSTableView? {
            var place: NSView? = view.superview
            for _ in 0..<8 {
                guard let here = place else { return nil }
                if let found = firstList(in: here) { return found }
                place = here.superview
            }
            return nil
        }

        private static func firstList(in view: NSView) -> NSTableView? {
            if let list = view as? NSTableView, list.style == .sourceList { return list }
            for child in view.subviews {
                if let found = firstList(in: child) { return found }
            }
            return nil
        }
    }
}

/// The Warm Look's glow, from the very top of the window down through the title bar and a
/// page's heading: amber while nothing plays, and the colours of the cover of the song
/// that's playing, left to right as they are on the cover. Natively nothing is drawn.
struct CoverWash: View {
    @Environment(AppModel.self) private var model
    @State private var colours = [Color(WarmPalette.glow)]
    /// There was no answer for the cover, and how often it has been asked for again since.
    @State private var missed = false
    @State private var again = 0
    /// The title bar and a page's heading. It has faded out by the first row of a list,
    /// whose own heading (Title, Artist, Album) isn't see-through.
    static let height: CGFloat = 96

    var body: some View {
        if Theme.current.isWarm {
            let track = model.player.current
            VStack(spacing: 0) {
                LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing)
                    .mask {
                        LinearGradient(
                            colors: [.black.opacity(0.5), .black.opacity(0.25), .clear],
                            startPoint: .top, endPoint: .bottom)
                    }
                    .frame(height: CoverWash.height)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.8), value: colours)
            .picturesAskedAgain(if: missed, $again)
            .task(id: "\(again)|\(track?.id ?? "")|\(Covers.shared.changes)") {
                var found: [RGB] = []
                if let track {
                    // A cover from the web that's slow in coming: plain meanwhile, not the last song's.
                    let slow = Task {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { colours = [Color(WarmPalette.glow)] }
                    }
                    let answer = await Covers.shared.ask(track, root: model.root, size: .small)
                    slow.cancel()
                    guard !Task.isCancelled else { return }
                    if missed != answer.isMissed { missed.toggle() }
                    if case .ready(let cover) = answer { found = CoverWash.colours(of: cover) }
                }
                colours = found.isEmpty
                    ? [Color(WarmPalette.glow)]
                    : found.map { Color($0.glow(plain: WarmPalette.glow)) }
            }
        }
    }

    /// A cover's colours across its width: the picture brought down to a few points, each
    /// the average of its part of the cover.
    static func colours(of cover: NSImage, points: Int = 4) -> [RGB] {
        guard let image = cover.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let context = CGContext(
                data: nil, width: points, height: 1, bitsPerComponent: 8, bytesPerRow: points * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [] }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: points, height: 1))
        guard let data = context.data else { return [] }
        let bytes = data.bindMemory(to: UInt8.self, capacity: points * 4)
        return (0..<points).map { point in
            RGB(
                red: Double(bytes[point * 4]) / 255, green: Double(bytes[point * 4 + 1]) / 255,
                blue: Double(bytes[point * 4 + 2]) / 255)
        }
    }
}

/// The chosen segment of a segmented switch in gold, in the black-and-white look: macOS
/// draws it grey, and gold is what's chosen there (the owner's "goldish color for selected
/// items"). Put behind the switch; it finds the switch beside it and colours its chosen
/// segment's face, which SwiftUI leaves alone.
struct SegmentsInGold: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }

    func updateNSView(_ view: NSView, context: Context) { (view as? Finder)?.colour() }

    private final class Finder: NSView {
        private weak var segments: NSSegmentedControl?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The switch is made beside this view, a moment after it.
            DispatchQueue.main.async { [weak self] in self?.colour() }
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if segments == nil { DispatchQueue.main.async { [weak self] in self?.colour() } }
        }

        func colour() {
            guard let mono = Theme.current.mono else { return }
            if segments == nil { segments = switchUnder() }
            let gold = NSColor(mono.bar)
            if let segments, segments.selectedSegmentBezelColor != gold {
                segments.selectedSegmentBezelColor = gold
            }
        }

        /// The segmented switch this view is behind: the one in its window whose place
        /// takes in this view's middle. (Two switches can sit side by side on a page.)
        private func switchUnder() -> NSSegmentedControl? {
            guard let window, let content = window.contentView, bounds.width > 0 else { return nil }
            let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            func find(in view: NSView) -> NSSegmentedControl? {
                if let found = view as? NSSegmentedControl,
                    found.convert(found.bounds, to: nil).contains(middle)
                {
                    return found
                }
                for child in view.subviews {
                    if let found = find(in: child) { return found }
                }
                return nil
            }
            return find(in: content)
        }
    }
}
