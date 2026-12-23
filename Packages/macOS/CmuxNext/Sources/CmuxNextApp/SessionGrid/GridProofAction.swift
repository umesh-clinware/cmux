#if DEBUG
import AppKit
import CmuxNextActions
import CmuxNextCompat
import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextDesign
import CmuxNextPages
import os

/// "Show Grid Proof": a page of one to nine live cards of this app's real terminals, to check by hand that a card
/// never changes a terminal's columns and rows. Debug builds only; delete it before an upstream pull request.
///
/// Run it from the Command Palette with one window and no phone on the terminals, so a change can only be the card's or
/// your own resize of the real pane. The record is the log:
/// `log stream --predicate 'subsystem == "com.cmuxterm.app.next" AND category == "grid-proof"'`
enum GridProofAction {
    private static let gridID = "proof"

    static func register(_ services: AppServices) {
        let content = SessionGridPageProvider.Content(title: { _, _ in "Grid Proof" },
                                                      makeView: { _, _, services in GridProofView(services: services) })
        services.pages.register(SessionGridPageProvider(gridID: gridID, content: content, services: services))
        var action = Action(id: "debug.gridProof", title: "Show Grid Proof", keywords: ["grid", "proof", "debug"], handler: {})
        action.effect = { [weak services] _ in
            if let services, TopPages.show(.page(SessionGridPageProvider.pageID(gridID)), services: services) == nil {
                GridProofView.logger.warning("proof page not shown: no window, or the run may not change the view")
            }
            return .done
        }
        services.registry.register(action)
    }
}

/// The proof page. Click a card to enlarge it, drag its corner to scale it, use the row of buttons for a fixed zoom.
/// Every step logs each real terminal's grid beside the one it had when the page was last opened.
private final class GridProofView: NSView, InternalPageFocusing {
    static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "grid-proof")
    private static let zooms = [30, 50, 100, 150]
    private static let maximum = 9
    private static let gap: CGFloat = 12

    private struct Item {
        let tab: TabModel
        let card: GridLiveTerminalView
        let corner: CornerHandle
        /// The real terminal's grid as the page opened, before its card attached; else the first one known.
        var before: CellSize?
        var zoom: CGFloat = 0.5
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private weak var services: AppServices?
    private var items: [Item] = []
    private var enlarged: Int?
    private var tracking: CancellableTracking.Held?
    private let buttons = NSStackView()
    private let scroll = NSScrollView()
    private let page = FlippedView()

    var focusTarget: NSView { enlarged.map { items[$0].card.focusTarget } ?? self }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    init(services: AppServices) {
        self.services = services
        super.init(frame: .zero)
        for zoom in Self.zooms {
            let button = ThemedBezelButton(title: "\(zoom)%", target: self, action: #selector(setZoom(_:)))
            button.tag = zoom
            buttons.addArrangedSubview(button)
        }
        buttons.addArrangedSubview(ThemedBezelButton(title: "Minimize", target: self, action: #selector(minimize)))
        scroll.documentView = page
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        addSubview(buttons)
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// On window entry, not in `init`: a page restored at launch comes before the terminals are known.
    private func addCards() {
        guard let services else { return }
        let terminals = services.machines.allWorkspaces.flatMap { workspace, daemon in workspace.allTabs.map { ($0, daemon) } }
            .filter { tab, _ in tab.kind == .pty && !tab.dead && !ProvisionalTab.isProvisional(surface: tab.surface) }
        for (tab, daemon) in terminals.prefix(Self.maximum) {
            let index = items.count
            let card = GridLiveTerminalView(tab: tab, daemon: daemon, services: services)
            card.onOpen = { [weak self] in self?.enlarge(index) }
            card.onNaturalSizeChange = { [weak self] in self?.needsLayout = true }
            let corner = CornerHandle()
            corner.onDrag = { [weak self] point in self?.drag(index, to: point) }
            corner.onEnd = { [weak self] in self?.record("dragged") }
            page.addSubview(card)
            page.addSubview(corner)
            items.append(Item(tab: tab, card: card, corner: corner))
        }
        needsLayout = true
        Self.logger.notice("proof cards made=\(self.items.count, privacy: .public) terminals=\(terminals.count, privacy: .public)")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            for index in items.indices { items[index].before = items[index].tab.size }
            if items.isEmpty { addCards() }
        }
        record(window == nil ? "closed" : "opened")
        watchGrids()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        record("moved to a display of another scale")
    }

    // MARK: The record

    private func record(_ step: String) {
        for index in items.indices {
            if items[index].before == nil { items[index].before = items[index].tab.size }
            let item = items[index], same = item.tab.size == item.before
            Self.logger.log(level: same ? .default : .error, """
                \(step, privacy: .public) page_open=\(self.window != nil, privacy: .public) tab=\(item.tab.id, privacy: .public) before=\(Self.text(item.before), privacy: .public) \
                now=\(Self.text(item.tab.size), privacy: .public) \(same ? "same" : "CHANGED", privacy: .public)
                """)
        }
    }

    /// Records a grid change whenever it comes: the daemon tells it after the step that caused it. It also stays on
    /// while the page is off screen, so a change that closing the page caused is seen.
    private func watchGrids() {
        tracking = CancellableTracking.track {
            for item in items { _ = item.tab.size }
        } onChange: { [weak self] in
            // task-owner: one hop per observed change, re-arms itself; ends with the page
            Task { @MainActor [weak self] in self?.gridChanged() }
        }.registration.held
    }

    private func gridChanged() {
        record("a real grid was announced")
        watchGrids()
    }

    private static func text(_ size: CellSize?) -> String { size.map { "\($0.cols)x\($0.rows)" } ?? "unknown" }

    // MARK: Steps

    @objc private func setZoom(_ sender: NSButton) {
        for index in items.indices { items[index].zoom = CGFloat(sender.tag) / 100 }
        needsLayout = true
        record("zoom \(sender.tag)%")
    }

    private func drag(_ index: Int, to point: NSPoint) {
        let card = items[index].card
        items[index].zoom = min(max((point.x - card.frame.minX) / card.naturalSize.width, 0.1), 2)
        needsLayout = true
    }

    private func enlarge(_ index: Int) {
        enlarged = index
        needsLayout = true
        items[index].card.isInteractive = true
        record("enlarged \(items[index].tab.id)")
    }

    @objc private func minimize() {
        guard let index = enlarged else { return }
        enlarged = nil
        needsLayout = true
        items[index].card.isInteractive = false
        record("minimized \(items[index].tab.id)")
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let bar = buttons.fittingSize
        buttons.frame = NSRect(x: Self.gap, y: Self.gap, width: bar.width, height: bar.height)
        let top = buttons.frame.maxY + Self.gap
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        let visible = scroll.contentView.bounds.size
        var x = Self.gap, y = Self.gap, rowHeight: CGFloat = 0
        for (index, item) in items.enumerated() {
            item.card.isHidden = enlarged != nil && enlarged != index
            item.corner.isHidden = enlarged != nil
            if enlarged == index {
                item.card.frame = NSRect(origin: .zero, size: visible)
                continue
            }
            let natural = item.card.naturalSize
            let size = NSSize(width: natural.width * item.zoom, height: natural.height * item.zoom)
            if x > Self.gap, x + size.width + Self.gap > visible.width { (x, y, rowHeight) = (Self.gap, y + rowHeight + Self.gap, 0) }
            item.card.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            item.corner.frame = NSRect(x: x + size.width - 16, y: y + size.height - 16, width: 16, height: 16)
            x += size.width + Self.gap
            rowHeight = max(rowHeight, size.height)
        }
        page.frame = NSRect(x: 0, y: 0, width: visible.width, height: enlarged == nil ? max(visible.height, y + rowHeight + Self.gap) : visible.height)
        if enlarged != nil { scroll.contentView.scroll(to: .zero) }
    }
}

/// The corner a card is scaled by.
private final class CornerHandle: NSView {
    /// The pointer's place in the superview while it drags.
    var onDrag: ((NSPoint) -> Void)?
    var onEnd: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        Palette.selectionFill.setFill()
        bounds.fill()
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        if let superview { onDrag?(superview.convert(event.locationInWindow, from: nil)) }
    }
    override func mouseUp(with event: NSEvent) { onEnd?() }
}
#endif
