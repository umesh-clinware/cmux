import AppKit
import CmuxNextCompat
import CmuxNextDesign
import CmuxNextWindowRules
import os

/// What a grid page takes from the app.
struct SessionGridSource {
    /// Read inside observation: a change of what it reads updates the card.
    var info: (SessionGridMemberKey) -> SessionGridCardInfo
    /// A member's picture, asked for once while it is live. The page keeps the view when the page leaves the window, so
    /// a view with a live attach closes it when it leaves its own window. Nil: the card says "Not connected".
    var makeContent: (SessionGridMemberKey) -> NSView?
    var goToSession: (SessionGridMemberKey) -> Void
}

/// One grid's page: a card per member where ``WindowRules/sessionGridLayout(width:height:gap:cards:)`` puts it, one of
/// them enlarged at most, and the request list at the trailing edge.
final class SessionGridView: NSView, InternalPageFocusing {
    static let gap: CGFloat = 12
    static let listWidth: CGFloat = 280
    private static let listButtonSide: CGFloat = 24
    static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    let gridID: String
    let grids: SessionGridsService
    let source: SessionGridSource
    let scroll = SessionGridScrollView()
    let document = SessionGridDocumentView()
    /// In the grid's order.
    private(set) var cards: [SessionGridCardView] = []
    /// The member whose card fills the page.
    var enlarged: SessionGridMemberKey?
    /// The last enlarged member: what ``toggleCard()`` opens again.
    var lastEnlarged: SessionGridMemberKey?
    var resizing: SessionGridResize?

    /// The grid's name, at first and when it changes; a page restored at launch has it only once the grids are read.
    var onName: ((String) -> Void)?

    /// The view beside the cards (the requests), placed by its frame; it can be folded away.
    var requestList: NSView? {
        didSet {
            guard requestList !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let requestList {
                requestList.translatesAutoresizingMaskIntoConstraints = true
                addSubview(requestList)
            }
            updateRequestList()
        }
    }
    private(set) var showsRequestList = true

    /// The window is on screen and not covered: outlines blink only then, and only then is an enlarged card looked at.
    var isWindowVisible = false {
        didSet {
            guard isWindowVisible != oldValue else { return }
            Self.logger.info("grid window visible=\(self.isWindowVisible, privacy: .public) grid=\(self.gridID, privacy: .public)")
            markEnlargedSeen()
            updateOutlines()
        }
    }

    private struct LayoutInput: Equatable {
        var page: NSSize
        var cards: [WindowRules.SessionGridCard]
    }

    private nonisolated struct Shown: Equatable, Sendable {
        nonisolated struct Member: Equatable, Sendable {
            var id: SessionGridMemberKey
            var scale: Double
            var info: SessionGridCardInfo
            var attention: SessionGridAttention.Kind?
            var blinks: Bool
        }

        /// False while the grids are not read yet: an empty page says nothing then.
        var isKnown: Bool
        var name: String?
        var members: [Member]
    }

    private var shown: Shown?
    private var laidOut: (input: LayoutInput, layout: WindowRules.SessionGridLayout)?
    private var observation: OwnedTask?
    private var motionObservers: [MainActorObservation] = []
    private let windowVisibility = WindowVisibilityObserver()
    private let listButton = TitlebarBandButton(symbol: "sidebar.trailing")
    private let empty = NSStackView()

    init(gridID: String, grids: SessionGridsService, source: SessionGridSource) {
        self.gridID = gridID
        self.grids = grids
        self.source = source
        super.init(frame: .zero)
        document.onOutsidePress = { [weak self] in self?.minimize() }
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        makeEmptyState()
        listButton.target = self
        listButton.action = #selector(toggleRequestList)
        addSubview(listButton)
        updateRequestList()
        let motionChanged: @MainActor () -> Void = { [weak self] in self?.updateOutlines() }
        motionObservers = [
            MainActorObservation(NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, center: NSWorkspace.shared.notificationCenter, motionChanged),
            MainActorObservation(Motion.reduceMotionDidChange, motionChanged),
        ]
        setAccessibilityIdentifier("cmux.sessionGrid")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    /// The keyboard rests here while no card is enlarged, so nothing is typed into a small card.
    override var acceptsFirstResponder: Bool { true }

    var focusTarget: NSView { enlarged.flatMap(card)?.focusTarget ?? self }

    func card(_ member: SessionGridMemberKey) -> SessionGridCardView? {
        cards.first { $0.member == member }
    }

    // MARK: Following the grid

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            Self.logger.info("grid page left its window grid=\(self.gridID, privacy: .public) cards=\(self.cards.count, privacy: .public)")
            observation = nil
            resizing = nil
            windowVisibility.observe(nil) { _ in }
            isWindowVisible = false
            return
        }
        windowVisibility.observe(window) { [weak self] visible in self?.isWindowVisible = visible }
        refresh()
        Self.logger.info("grid page shown grid=\(self.gridID, privacy: .public) cards=\(self.cards.count, privacy: .public)")
        observation = Task { [weak self] in
            for await _ in ObservationStream({ [weak self] in self?.current() }) { self?.refresh() }
        }.owned()
    }

    private func current() -> Shown {
        let grid = grids.grid(gridID)
        return Shown(isKnown: grids.isLoaded && grid != nil, name: grid?.name, members: (grid?.members ?? []).map { member in
            Shown.Member(id: member.id, scale: member.scale, info: source.info(member.id),
                         attention: grids.attention[member.id]?.kind, blinks: grids.blinks(member.id))
        })
    }

    /// Shows the grid as the service has it now.
    func refresh() {
        markEnlargedSeen()
        let next = current()
        guard next != shown else { return }
        if let name = next.name, name != shown?.name { onName?(name) }
        shown = next
        let old = cards, held = enlarged.flatMap(card)?.holdsKeyboard == true
        cards = next.members.map { member in
            let card = old.first { $0.member == member.id } ?? makeCard(member.id)
            show(member, on: card)
            return card
        }
        for gone in old where !cards.contains(where: { $0 === gone }) {
            gone.handKeyboardToWindow()
            gone.removeFromSuperview()
        }
        if let enlarged, card(enlarged)?.content == nil {
            minimize()
            if held { FocusRoute(.system, "an enlarged grid card lost its session").moveKeyboard(in: window, to: self) }
        }
        if let resizing, card(resizing.member) == nil { self.resizing = nil }
        empty.isHidden = !next.isKnown || !next.members.isEmpty
        updateOutlines()
        needsLayout = true
    }

    private func makeCard(_ member: SessionGridMemberKey) -> SessionGridCardView {
        let card = SessionGridCardView(member: member)
        card.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .enlarge: enlarge(member)
            case .minimize: minimize()
            case .goToSession:
                Self.logger.info("grid card goes to its session terminal=\(member.terminal.rawValue, privacy: .public)")
                source.goToSession(member)
            case .remove: grids.remove(member, from: gridID)
            }
        }
        card.resizeHandle.onDrag = { [weak self, weak card] phase in
            guard let self, let card else { return }
            handleResize(phase, of: card)
        }
        document.addSubview(card)
        return card
    }

    private func show(_ member: Shown.Member, on card: SessionGridCardView) {
        card.scale = member.scale
        if member.info.state != .live {
            if card.content != nil {
                Self.logger.info("grid card closed state=\(String(describing: member.info.state), privacy: .public) terminal=\(member.id.terminal.rawValue, privacy: .public)")
            }
            card.content = nil
        } else if card.content == nil {
            card.content = source.makeContent(member.id)
            (card.content as? any SessionGridCardContent)?.onNaturalSizeChange = { [weak self] in self?.needsLayout = true }
            if card.content == nil {
                Self.logger.warning("grid card has no picture: the maker gave none terminal=\(member.id.terminal.rawValue, privacy: .public)")
            } else {
                Self.logger.info("grid card opened terminal=\(member.id.terminal.rawValue, privacy: .public)")
            }
        }
        card.show(member.info, attention: member.attention, blinks: member.blinks)
    }

    func updateOutlines() {
        for card in cards { card.updateOutline(isWindowVisible: isWindowVisible) }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let button = listButton.isHidden ? 0 : Self.listButtonSide + Metrics.space2 * 2
        let list = requestList == nil ? 0 : showsRequestList ? Self.listWidth : button
        scroll.frame = NSRect(x: 0, y: 0, width: max(bounds.width - list, 0), height: bounds.height)
        listButton.frame = NSRect(x: bounds.width - Metrics.space2 - Self.listButtonSide, y: Metrics.space2,
                                  width: Self.listButtonSide, height: Self.listButtonSide)
        requestList?.frame = NSRect(x: bounds.width - Self.listWidth, y: button, width: Self.listWidth, height: max(bounds.height - button, 0))
        let size = empty.fittingSize
        empty.frame = NSRect(x: (scroll.frame.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        placeCards()
    }

    /// Puts each card in its slot, the resized one at the size the pointer gives it and the enlarged one over the page.
    func placeCards() {
        let page = scroll.contentSize
        guard page.width > 0, page.height > 0 else { return }
        let input = LayoutInput(page: page, cards: cards.map { WindowRules.SessionGridCard(aspect: $0.aspect, scale: $0.scale) })
        let layout: WindowRules.SessionGridLayout
        if let laidOut, laidOut.input == input {
            layout = laidOut.layout
        } else {
            layout = WindowRules().sessionGridLayout(width: page.width, height: page.height, gap: Self.gap, cards: input.cards)
            laidOut = (input, layout)
        }
        let size = NSSize(width: page.width, height: max(layout.height, page.height))
        if document.frame.size != size { document.setFrameSize(size) }
        for (card, slot) in zip(cards, layout.frames) {
            card.slot = NSRect(x: slot.x, y: slot.y, width: slot.width, height: slot.height)
            card.drawnScale = slot.scale
            let frame = if card.member == enlarged {
                card.fitted(in: scroll.documentVisibleRect.insetBy(dx: Self.gap, dy: Self.gap))
            } else if let resizing, resizing.member == card.member {
                NSRect(origin: resizing.origin, size: card.fitted(in: NSRect(origin: .zero, size: resizing.slot)).size)
            } else {
                card.fitted(in: card.slot)
            }
            if card.frame != frame { card.frame = frame }
        }
        updateStacking()
    }

    // MARK: Beside the cards

    @objc func toggleRequestList() {
        showsRequestList.toggle()
        Self.logger.info("grid request list shown=\(self.showsRequestList, privacy: .public) grid=\(self.gridID, privacy: .public)")
        updateRequestList()
    }

    private func updateRequestList() {
        listButton.isHidden = requestList == nil
        requestList?.isHidden = !showsRequestList
        let label = showsRequestList ? SessionGridStrings.hideRequests : SessionGridStrings.showRequests
        listButton.setAccessibilityLabel(label)
        listButton.themedToolTip = label
        needsLayout = true
    }

    private func makeEmptyState() {
        let title = ThemedLabel(font: Typography.system(size: TypeScale.title, weight: TypeScale.emphasis))
        title.stringValue = SessionGridStrings.emptyTitle
        let detail = ThemedLabel(font: Typography.body)
        detail.stringValue = SessionGridStrings.emptyDetail
        detail.ink = .secondary
        empty.orientation = .vertical
        empty.spacing = Metrics.space2
        empty.addArrangedSubview(title)
        empty.addArrangedSubview(detail)
        empty.isHidden = true
        addSubview(empty)
    }
}
