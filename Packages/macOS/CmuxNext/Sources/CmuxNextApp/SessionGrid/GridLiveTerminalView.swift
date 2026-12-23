import AppKit
import CmuxNextBridge
import CmuxNextCompat
import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextDesign
import CmuxNextTerminal
import CmuxNextWakeups
import os

/// A second live picture of a session's terminal, scaled into whatever box its owner gives it.
///
///     this view (the box)    frame 400x300
///       holder               frame 400x300, bounds 1600x1200   AppKit scales here
///         terminal view      1600x1200, its natural size       Ghostty never hears of the zoom
///
/// The natural size is what the real terminal's columns and rows need, so nothing rewraps and the
/// real terminal keeps its size (a passive guest, ``TabContentCache/guestTerminal(for:daemon:visible:passive:targetSize:initialFrame:initialScale:)``).
/// Enlarge a card by giving this same view a bigger frame: out of its window it closes its attach.
final class GridLiveTerminalView: NSView, InternalPageFocusing, PanePointerArea {
    /// A click while the card is not ``isInteractive``.
    var onOpen: (() -> Void)?
    /// ``naturalSize`` changed: the owner fits the card's shape to it.
    var onNaturalSizeChange: (() -> Void)?
    /// The terminal's size in points at 100%.
    private(set) var naturalSize: NSSize

    /// Whether the terminal takes the mouse and the keyboard (an enlarged card). Off, a click opens the card.
    var isInteractive = false {
        didSet {
            guard isInteractive != oldValue else { return }
            Self.logger.info("grid card interactive=\(self.isInteractive, privacy: .public) tab=\(self.tab.id, privacy: .public)")
            updateTrackingAreas()
            if isInteractive {
                FocusRoute(.person, "a grid card opened").moveKeyboard(in: window, to: terminal)
            } else {
                handKeyboardToWindow()
            }
        }
    }

    /// The live terminal view; nil while the card has no session.
    var terminal: TerminalSurfaceView? { entry?.session.surfaceView }
    var focusTarget: NSView { terminal ?? self }

    private static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grid")
    private let givenTab: TabModel
    /// The store's record now: a tab moved to another workspace can get a new one, and a daemon restart renumbers only that.
    private var tab: TabModel { daemon.store.tab(id: givenTab.id) ?? givenTab }
    private let daemon: DaemonService
    private weak var services: AppServices?
    private let holder = NSView()
    private(set) var entry: TerminalEntry?
    /// The picture the card shows when it comes back, until the new attach has replayed.
    private var lastFrame: TerminalLastFrame?
    /// The terminal the daemon replaced had the keyboard: the next one takes it.
    private var heldKeyboard = false
    private var tracking: CancellableTracking.Held?
    private var pointerArea: NSTrackingArea?

    init(tab: TabModel, daemon: DaemonService, services: AppServices) {
        givenTab = tab
        self.daemon = daemon
        self.services = services
        naturalSize = NSSize(width: 800, height: 600)
        super.init(frame: .zero)
        holder.autoresizesSubviews = false
        addSubview(holder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Session

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { return sessionChanged() }
        // Next turn: closing removes subviews, and AppKit is walking them now. Strong: the cache keeps an entry
        // until it is closed, and this view can go before that turn.
        MainDelivery().later { [self] in
            if window == nil { closeSession("left the window") }
        }
    }

    private func openSession() {
        guard entry == nil, let window, let services else { return }
        defer { observe() }
        guard !ProvisionalTab.isProvisional(surface: tab.surface) else {
            Self.logger.info("grid card waits: its terminal is still starting tab=\(self.tab.id, privacy: .public)")
            return
        }
        // The daemon's size gives the card its shape before the replay says it again.
        if let size = tab.size, let cell = services.cache.configuredCellPixelSize(scale: window.backingScaleFactor) {
            fit(TerminalGridSize(columns: size.cols, rows: size.rows), cellPixels: cell, scale: window.backingScaleFactor)
        }
        let entry = services.cache.guestTerminal(for: tab, daemon: daemon, visible: true, passive: true,
                                                 initialFrame: NSRect(origin: .zero, size: naturalSize),
                                                 initialScale: window.backingScaleFactor)
        services.themes.catchUp(entry, fresh: true)
        let preview = lastFrame.map { entry.session.showLastFrame($0) ?? "shown" } ?? "none"
        lastFrame = nil
        self.entry = entry
        holder.addSubview(entry.session.view)
        placeTerminal()
        if heldKeyboard, isInteractive, window.firstResponder === window {
            FocusRoute(.system, "a grid card's terminal was replaced").moveKeyboard(in: window, to: terminal)
        }
        heldKeyboard = false
        Self.logger.info("grid card opened tab=\(self.tab.id, privacy: .public) surface=\(self.tab.surface.rawValue, privacy: .public) preview=\(preview, privacy: .public)")
    }

    /// The daemon cannot pause a view that sent no size, so a card off screen ends its attach.
    private func closeSession(_ reason: String) {
        tracking = nil
        guard let entry else { return }
        lastFrame = TerminalLastFrame(of: entry.session)
        self.entry = nil
        services?.cache.closeGuestTerminal(entry)
        Self.logger.info("grid card closed (\(reason, privacy: .public)) tab=\(self.tab.id, privacy: .public) kept_picture=\(self.lastFrame != nil, privacy: .public)")
    }

    private func observe() {
        tracking = CancellableTracking.track {
            _ = daemon.terminalViewValidity(of: tab)
            _ = entry?.session.model.grid
            _ = entry?.session.model.cellPixelSize
        } onChange: { [weak self] in
            // task-owner: one hop per observed change, re-arms itself; ends with the view
            Task { @MainActor [weak self] in self?.sessionChanged() }
        }.registration.held
    }

    private func sessionChanged() {
        guard let window else { return }
        if let entry, entry.validity != daemon.terminalViewValidity(of: tab) {
            heldKeyboard = isInteractive && entry.session.hasKeyboard(window.firstResponder)
            closeSession("the daemon has a new terminal")
        }
        guard let entry else { return openSession() }
        if let grid = entry.session.model.grid, entry.session.model.cellPixelSize.width > 0 {
            fit(grid, cellPixels: entry.session.model.cellPixelSize, scale: window.backingScaleFactor)
        }
        observe()
    }

    // MARK: Size

    private func fit(_ grid: TerminalGridSize, cellPixels: CGSize, scale: CGFloat) {
        let size = Self.naturalSize(grid: grid, cellPixels: cellPixels, padding: GhosttyRuntime.shared.terminalPadding, scale: scale)
        guard size != naturalSize else { return }
        naturalSize = size
        Self.logger.info("grid card natural size \(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public) pt for grid \(grid.columns, privacy: .public)x\(grid.rows, privacy: .public) tab=\(self.tab.id, privacy: .public)")
        placeTerminal()
        onNaturalSizeChange?()
    }

    /// The points a terminal of `grid` fills at 100%, in whole pixels.
    static func naturalSize(grid: TerminalGridSize, cellPixels: CGSize, padding: TerminalPadding, scale: CGFloat) -> NSSize {
        let width = CGFloat(grid.columns) * cellPixels.width + (padding.leading + padding.trailing) * scale
        let height = CGFloat(grid.rows) * cellPixels.height + (padding.top + padding.bottom) * scale
        return NSSize(width: width.rounded(.up) / scale, height: height.rounded(.up) / scale)
    }

    override func layout() {
        super.layout()
        placeTerminal()
    }

    /// Fits the holder in this view, centered, and keeps the terminal at its natural size inside it.
    private func placeTerminal() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let zoom = min(bounds.width / naturalSize.width, bounds.height / naturalSize.height)
        let size = NSSize(width: naturalSize.width * zoom, height: naturalSize.height * zoom)
        let frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        if holder.frame != frame { holder.frame = frame }
        // After the frame: AppKit scales a view's own bounds with its frame.
        let natural = NSRect(origin: .zero, size: naturalSize)
        if holder.bounds != natural { holder.bounds = natural }
        if let view = entry?.session.view, view.frame != natural { view.frame = natural }
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isInteractive || hit == nil ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        if isInteractive { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !isInteractive, bounds.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseUp(with: event) }
        onOpen?()
    }

    // The terminal's own tracking area ignores the hit test, so a program would hear the pointer cross a small card.
    // As its ``PanePointerArea`` this view takes that area's place and passes the pointer on only while interactive.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        keepVisibleRectTrackingArea(&pointerArea, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], enabled: isInteractive)
    }

    override func mouseEntered(with event: NSEvent) { terminal?.panePointerEntered(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard let terminal else { return }
        terminal.panePointerMoved(with: event)
        terminal.panePointerCursor(at: terminal.convert(event.locationInWindow, from: nil))?.set()
    }

    override func mouseExited(with event: NSEvent) {
        terminal?.panePointerExited(with: event)
        NSCursor.arrow.set()
    }

    func addPointerRegion(_ region: any PanePointerRegion) {}
    func removePointerRegion(_ region: any PanePointerRegion) {}
}
