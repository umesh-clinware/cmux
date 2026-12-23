import AppKit
import CmuxNextCompat
import CmuxNextDesign
import CmuxNextSidebar
import CmuxNextWindowRules

/// The grid page's request list (``SessionGridView/requestList``): a row per waiting terminal and chat, with its
/// answers. It follows the requests only while it is on screen.
final class SessionGridRequestListView: NSView {
    let requests: SessionGridRequests
    private let header = ThemedLabel(font: Typography.header)
    private let empty = ThemedLabel(wrappingLabelWithString: SessionGridStrings.noRequests)
    private let scroll = OverlayScrollView()
    private let document = SessionGridRequestDocumentView()
    private(set) var rows: [SessionGridRequestRowView] = []
    private var observation: OwnedTask?

    init(requests: SessionGridRequests) {
        self.requests = requests
        super.init(frame: .zero)
        header.stringValue = SessionGridStrings.requests
        header.ink = .secondary
        empty.font = Typography.body
        empty.ink = .secondary
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        [header, empty, scroll].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(SessionGridStrings.requests)
        setAccessibilityIdentifier("cmux.sessionGrid.requests")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateFollowing()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateFollowing()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateFollowing()
    }

    private func updateFollowing() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else {
            observation = nil
            requests.stop()
            return
        }
        guard observation == nil else { return }
        requests.start()
        // task-owner: `observation`; event-driven (Observation)
        observation = Task { [weak self, requests] in
            for await rows in ObservationStream({ requests.rows }) { self?.show(rows) }
        }.owned()
    }

    func show(_ next: [SessionGridRequests.Row]) {
        let old = rows
        rows = next.map { row in
            let view = old.first { $0.id == row.id } ?? SessionGridRequestRowView(id: row.id, requests: requests)
            view.show(row)
            if view.superview == nil { document.addSubview(view) }
            return view
        }
        for view in old where !rows.contains(where: { $0 === view }) { view.removeFromSuperview() }
        empty.isHidden = !next.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset = Metrics.space2, width = max(bounds.width - 2 * inset, 0)
        header.frame = NSRect(x: inset, y: inset, width: width, height: header.naturalSize.height)
        let top = header.frame.maxY + inset
        empty.frame = NSRect(x: inset, y: top, width: width, height: empty.size(forWidth: width).height)
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: inset, y: y, width: width, height: row.height(forWidth: width))
            y = row.frame.maxY + inset
        }
        document.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(y, scroll.contentSize.height)))
    }
}

private final class SessionGridRequestDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// One request: the sidebar's Needs You line, what the dialog wants to do, and a button per answer. A request the app
/// cannot answer has Open only.
final class SessionGridRequestRowView: NSView {
    private static let bodyLines = 6

    let id: SessionGridRequests.ID
    private let requests: SessionGridRequests
    private let line = SidebarNeedsYouTrayLine(frame: .zero)
    private let body = ThemedLabel(wrappingLabelWithString: "")
    private(set) var buttons: [SidebarAnswerButton] = []
    private var row: SessionGridRequests.Row?

    init(id: SessionGridRequests.ID, requests: SessionGridRequests) {
        self.id = id
        self.requests = requests
        super.init(frame: .zero)
        body.font = Typography.system(.monospaced, size: Typography.caption.pointSize)
        body.ink = .secondary
        body.maximumNumberOfLines = Self.bodyLines
        [line, body].forEach(addSubview)
        line.onClick = { [requests] in requests.open(id) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        performWithTheme { line.tint() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        performWithTheme { line.tint() }
    }

    func show(_ next: SessionGridRequests.Row) {
        guard next != row else { return }
        let old = row
        row = next
        let reason = SessionGridStrings.kind(next.kind)
        var detail = "", text: [String] = [], header: String?
        switch next.offer {
        case .dialog(let dialog)?:
            detail = dialog.question
            header = dialog.header
            text = [dialog.command].compactMap(\.self) + dialog.detail
        case .permission(let approval)?:
            text = [approval.summary]
        case nil:
            break
        }
        performWithTheme { line.configure(title: next.title, reason: reason, detail: detail, failed: false, dot: next.kind.color.swatch) }
        line.setAccessibilityLabel([next.title, reason, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        body.stringValue = text.joined(separator: "\n")
        body.isHidden = text.isEmpty
        // The body and the buttons can be cut: the tooltip has everything the dialog asks.
        let whole = ([header, detail].compactMap(\.self) + text).filter { !$0.isEmpty }.joined(separator: "\n")
        body.themedToolTip = whole.isEmpty ? nil : whole
        line.themedToolTip = body.themedToolTip
        if old == nil || old?.offer != next.offer { makeButtons(next.offer) }
        needsLayout = true
    }

    private func makeButtons(_ offer: SessionGridRequests.Offer?) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        line.onAnswer = nil
        line.answers.target = nil
        switch (offer, id) {
        case (.dialog(let dialog)?, .terminal(let member)):
            buttons = dialog.options.enumerated().map { index, option in
                let button = SidebarAnswerButton(title: option.label, key: nil, label: option.label, prominent: index == 0)
                button.themedToolTip = option.label
                button.onPress = { [requests] in requests.answer(member, with: option, of: dialog.id) }
                return button
            }
        case (.permission(let approval)?, .chat(let session)):
            line.answers.target = approval.permission
            line.onAnswer = { [requests] allow in requests.answer(chat: session, permission: approval.permission, allow: allow) }
        default:
            let open = SidebarAnswerButton(title: SessionGridStrings.openRequest, key: nil, label: SessionGridStrings.openRequest, prominent: false)
            open.onPress = { [requests, id] in requests.open(id) }
            buttons = [open]
        }
        buttons.forEach(addSubview)
    }

    // MARK: Layout

    func height(forWidth width: CGFloat) -> CGFloat { place(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = place(width: bounds.width, apply: true)
    }

    /// The line, the text under it, then the buttons side by side, wrapped; the height they take.
    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        let gap = Metrics.space1
        var y = SidebarNeedsYouTrayLine.naturalHeight
        if apply { line.frame = NSRect(x: 0, y: 0, width: width, height: y) }
        let inner = NSRect(x: Metrics.space2, y: 0, width: max(width - 2 * Metrics.space2, 0), height: 0)
        if !body.isHidden {
            let height = body.size(forWidth: inner.width).height
            if apply { body.frame = NSRect(x: inner.minX, y: y, width: inner.width, height: height) }
            y += height + gap
        }
        var x = inner.minX, rowHeight: CGFloat = 0
        for button in buttons {
            let natural = button.naturalSize, buttonWidth = min(ceil(natural.width), inner.width)
            if x > inner.minX, x + buttonWidth > inner.maxX {
                x = inner.minX
                y += rowHeight + gap
                rowHeight = 0
            }
            if apply { button.frame = NSRect(x: x, y: y, width: buttonWidth, height: natural.height) }
            x += buttonWidth + gap
            rowHeight = max(rowHeight, natural.height)
        }
        return y + rowHeight
    }
}
