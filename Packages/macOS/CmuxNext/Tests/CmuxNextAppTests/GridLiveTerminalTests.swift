import AppKit
@testable import CmuxNextApp
@testable import CmuxNextDaemon
import CmuxNextPages
@testable import CmuxNextTerminal
import CmuxNextTestSupport
import Foundation
import GhosttyNextKit
import Testing

/// A grid card shows a session's terminal scaled and never changes the real terminal: the zoom stays outside
/// Ghostty, the card's font zoom stays in the card, and its attach ends when the card leaves its window.
@MainActor @Suite(.serialized, .closesItsWindows, .timeLimit(.minutes(1)))
struct GridLiveTerminalTests {
    init() { _ = NSApplication.shared }

    private static func tree(generation: DaemonGeneration? = nil, pane: PaneID = 1, surface: SurfaceID = 1) -> DaemonTree {
        let tabs = PaneSnapshot(id: pane, tabs: [TabSnapshot(surface: surface, tabResourceID: "tab_1", title: "~")])
        let screen = ScreenSnapshot(id: 1, layout: .leaf(pane), panes: [tabs])
        return DaemonTree(generation: generation, workspaces: [WorkspaceSnapshot(id: 1, key: nil, name: "w", screens: [screen])])
    }

    /// A daemon whose tab record saves a font zoom of 1.154.
    private static func daemon() throws -> DaemonService {
        let daemon = DaemonService(), store = daemon.store
        let identity = #"{"app":"cmux-tui","protocol":1,"session":"grid-card-test","generation":"g1","capabilities":["\#(DaemonCapability.stateResources.rawValue)"]}"#
        store.apply(.connected(try JSONDecoder().decode(DaemonIdentity.self, from: Data(identity.utf8)), generationChanged: false))
        store.apply(snapshot: tree())
        let records = #"{"type":"stream_item","item":{"kind":"snapshot","snapshot":{"tabs":[{"id":"tab_1","extra":{"zoom":1.154}}],"extra":{"state":{}}}}}"#
        store.apply(.sessionState(try #require(SessionStreamItem.decode(Data(records.utf8)))))
        return daemon
    }

    private static func window(_ content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 1200, height: 900), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderFrontRegardless()
        return window
    }

    private static func until(_ condition: () -> Bool, within timeout: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// `convertToBacking` includes the zoom of every superview, so Ghostty got 0.6 of a pixel per point at 30% on a
    /// 2x display and fitted another grid.
    @Test func aScaledParentLeavesTheSurfacePixelSizeUnchanged() throws {
        let io = ScriptedTerminalIO()
        let session = TerminalSession(io: io, ownsGeometry: false)
        defer { session.close(); io.finish() }
        let natural = NSSize(width: 800, height: 600)
        let root = NSView(), holder = NSView(frame: NSRect(origin: .zero, size: natural))
        holder.autoresizesSubviews = false
        root.addSubview(holder)
        let window = Self.window(root)
        defer { window.close() }
        session.view.frame = holder.bounds
        holder.addSubview(session.view)
        session.view.layoutSubtreeIfNeeded() // sync-layout: the first size, before the zoom
        let view = session.surfaceView
        let surface = try #require(view.surface, "libghostty created no surface")
        let scale = window.backingScaleFactor
        let before = ghostty_surface_size(surface)
        try #require(before.width_px == UInt32(natural.width * scale) && before.columns > 0, "the terminal never took its natural size")
        let cell = view.cellPointSize

        for zoom in [0.3, 0.5, 1.5, 1] as [CGFloat] {
            holder.setFrameSize(NSSize(width: natural.width * zoom, height: natural.height * zoom))
            holder.setBoundsSize(natural)
            view.viewDidChangeBackingProperties() // AppKit's own call for a bounds change waits for a display pass
            session.view.layoutSubtreeIfNeeded() // sync-layout: the pass under test
            try #require(abs(view.convertToBacking(NSSize(width: 1, height: 1)).width - scale * zoom) < 0.001, "setup: the holder does not scale")
            let now = ghostty_surface_size(surface)
            #expect(now.width_px == before.width_px && now.height_px == before.height_px,
                    "at \(zoom) the surface is \(now.width_px)x\(now.height_px) px, it was \(before.width_px)x\(before.height_px)")
            #expect(now.columns == before.columns && now.rows == before.rows, "at \(zoom) the grid is \(now.columns)x\(now.rows)")
            #expect(view.appliedContentScale == NSSize(width: scale, height: scale), "Ghostty was told of the zoom \(zoom)")
            #expect(view.cellPointSize == cell, "the cell changed size at \(zoom)")
        }
        #expect(io.resizes.isEmpty, "a view that does not own the size reported a grid: \(io.resizes)")
    }

    /// The card starts at the tab record's zoom, and Cmd-+ in it changes only the card. The control session on the
    /// same tab does save, and its save is the only one.
    @Test func aFontZoomInACardIsNotSaved() async throws {
        let services = AppServices(environment: AppEnvironment.current([:]))
        let daemon = try Self.daemon()
        let tab = try #require(daemon.store.tab(surface: 1))
        var saves = 0
        daemon.workTracker = { _ in saves += 1 }
        let cardIO = ScriptedTerminalIO(), paneIO = ScriptedTerminalIO()
        let card = services.cache.makeSession(io: cardIO, tab: tab, daemon: daemon, passive: true)
        let pane = services.cache.makeSession(io: paneIO, tab: tab, daemon: daemon)
        defer { card.close(); pane.close(); cardIO.finish(); paneIO.finish() }
        #expect(!card.ownsGeometry)
        #expect(pane.ownsGeometry)
        #expect(abs((TerminalFontScale(card.surfaceView).current ?? 1) - 1.154) < 0.01, "the card did not take the record's zoom")

        #expect(TerminalFontScale(card.surfaceView).apply(1.5), "Ghostty refused the card's zoom")
        #expect(TerminalFontScale(pane.surfaceView).apply(1.3), "Ghostty refused the pane's zoom")
        await Self.until { saves > 0 }
        #expect(saves == 1, "\(saves) zooms were saved, only the pane's may be")
    }

    /// In its window the card has one passive guest view at its natural size; out of it, none (the daemon cannot
    /// pause a view with no size). Back in a window it attaches again.
    @Test func aCardAttachesInAWindowAndClosesWhenItLeaves() async throws {
        let services = AppServices(environment: AppEnvironment.current([:]))
        let daemon = try Self.daemon()
        let card = GridLiveTerminalView(tab: try #require(daemon.store.tab(surface: 1)), daemon: daemon, services: services)
        card.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        #expect(services.cache.guestTerminals.isEmpty, "the card attached before it was in a window")

        let root = NSView()
        let window = Self.window(root)
        defer { window.close() }
        root.addSubview(card)
        let entry = try #require(card.entry, "the card did not attach in its window")
        #expect(services.cache.guestTerminals.count == 1)
        #expect(!entry.session.ownsGeometry)
        card.layoutSubtreeIfNeeded() // sync-layout: the fit under test
        #expect(entry.session.view.frame.size == card.naturalSize, "the terminal is not at its natural size")
        let shown = entry.session.view.convert(entry.session.view.bounds, to: card)
        #expect(card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(shown), "the picture \(shown) does not fit the card")
        #expect(abs(shown.width / shown.height - card.naturalSize.width / card.naturalSize.height) < 0.01, "the picture is distorted")

        card.removeFromSuperview()
        await Self.until { services.cache.guestTerminals.isEmpty }
        #expect(card.entry == nil)
        #expect(services.cache.guestTerminals.isEmpty, "a card off screen kept its attach")

        root.addSubview(card)
        #expect(card.entry != nil, "the card did not attach again")
        card.removeFromSuperview()
        await Self.until { services.cache.guestTerminals.isEmpty }
    }

    /// A small card takes the click itself; an enlarged one gives it to the terminal.
    @Test func aSmallCardTakesTheClickAndAnEnlargedOneGivesItToTheTerminal() async throws {
        let services = AppServices(environment: AppEnvironment.current([:]))
        let daemon = try Self.daemon()
        let card = GridLiveTerminalView(tab: try #require(daemon.store.tab(surface: 1)), daemon: daemon, services: services)
        card.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let root = NSView()
        let window = Self.window(root)
        defer { window.close() }
        root.addSubview(card)
        card.layoutSubtreeIfNeeded() // sync-layout: the hit test needs the frames
        let center = NSPoint(x: 200, y: 150)

        #expect(card.hitTest(center) === card)
        card.isInteractive = true
        let hit = try #require(card.hitTest(center))
        let live = try #require(card.entry).session.view
        #expect(hit !== card && hit.isDescendant(of: live), "the enlarged card's click went to \(hit)")
        #expect(window.firstResponder === card.terminal, "the enlarged card did not take the keyboard")
        card.isInteractive = false
        #expect(card.hitTest(center) === card)
        #expect(window.firstResponder !== card.terminal, "the small card kept the keyboard")
        card.removeFromSuperview()
        await Self.until { services.cache.guestTerminals.isEmpty }
    }

    /// The daemon restarts under an enlarged card, whose tab moved to another pane and got a new record: the card
    /// attaches by that record's surface, and typing goes on there.
    @Test func anEnlargedCardKeepsTheKeyboardWhenItsTerminalIsReplaced() async throws {
        let services = AppServices(environment: AppEnvironment.current([:]))
        let daemon = try Self.daemon()
        let card = GridLiveTerminalView(tab: try #require(daemon.store.tab(surface: 1)), daemon: daemon, services: services)
        card.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let root = NSView()
        let window = Self.window(root)
        defer { window.close() }
        root.addSubview(card)
        card.isInteractive = true
        let first = try #require(card.terminal, "the card did not attach in its window")
        try #require(window.firstResponder === first, "setup: the enlarged card did not take the keyboard")

        daemon.store.apply(snapshot: Self.tree(generation: "g2", pane: 2, surface: 2))
        await Self.until { card.terminal !== first }
        let second = try #require(card.terminal, "the card did not attach to the new terminal")
        #expect(second !== first, "the card kept the old terminal")
        let moved = try #require(daemon.store.tab(surface: 2))
        #expect(card.entry?.validity == daemon.terminalViewValidity(of: moved), "the card attached by the old surface")
        #expect(window.firstResponder === second, "the keyboard left the enlarged card")
        #expect(services.cache.guestTerminals.count == 1, "the old attach stayed open")
        card.removeFromSuperview()
        await Self.until { services.cache.guestTerminals.isEmpty }
    }

    @Test func aNaturalSizeHoldsTheGridAndItsPaddingInWholePixels() {
        let padding = TerminalPadding(leading: 4, trailing: 4, top: 4, bottom: 4, balanced: false)
        let size = GridLiveTerminalView.naturalSize(grid: TerminalGridSize(columns: 100, rows: 30), cellPixels: CGSize(width: 15, height: 33),
                                                    padding: padding, scale: 2)
        #expect(size == NSSize(width: 758, height: 503))
    }

    @Test func aGridPageIDNamesItsGrid() {
        let page = SessionGridPageProvider.pageID("grid_1")
        #expect(page.rawValue == "grid:grid_1")
        #expect(SessionGridPageProvider.gridID(of: page) == "grid_1")
        #expect(SessionGridPageProvider.gridID(of: InternalPageID(rawValue: "grid:")) == nil)
        #expect(SessionGridPageProvider.gridID(of: .settings) == nil)
        #expect(LocalPageTab.page(of: LocalPageTab.makeKey(page)) == page)
    }
}
