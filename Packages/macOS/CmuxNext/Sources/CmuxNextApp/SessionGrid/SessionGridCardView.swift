import AppKit
import CmuxNextDesign

/// What a card says of its session beside the picture.
nonisolated struct SessionGridCardInfo: Equatable, Sendable {
    nonisolated enum State: Equatable, Sendable { case live, ended, offline }

    var title: String
    /// `live` only once ``SessionGridSource/makeContent`` can answer.
    var state: State
}

/// What a card's picture may add to a plain view: its shape, and taking the mouse and keyboard while enlarged.
protocol SessionGridCardContent: InternalPageFocusing {
    /// The picture's size at 100%; a card keeps this shape.
    var naturalSize: NSSize { get }
    var onNaturalSizeChange: (() -> Void)? { get set }
    var isInteractive: Bool { get set }
}

/// One member's card: a header, the session's picture under it, and the outline around both.
///
/// Small, the whole card is one button that enlarges it, so a click never types into or selects in the session;
/// enlarged, its picture takes the mouse and the keyboard.
final class SessionGridCardView: NSView {
    enum Action { case enlarge, minimize, goToSession, remove }

    static let headerHeight: CGFloat = 26
    /// The card's edge around the picture: the outline draws there and covers no text.
    static let inset = SessionGridOutline.width
    /// The shape of a picture that does not say its own (cmux-window-rules `DEFAULT_ASPECT`).
    private static let defaultAspect: Double = 1.6
    private static let buttonSide: CGFloat = 20

    let member: SessionGridMemberKey
    let outline = SessionGridOutline()
    let resizeHandle = SessionGridResizeHandle()
    var onAction: ((Action) -> Void)?
    /// The stored scale, and the one the layout drew (held to the page's width) in ``slot``.
    var scale: Double = 1
    var drawnScale: Double = 1 {
        didSet { resizeHandle.setAccessibilityValue("\(Int((drawnScale * 100).rounded()))%") }
    }
    var slot = NSRect.zero

    /// The session's picture; nil shows why there is none.
    var content: NSView? {
        didSet {
            guard content !== oldValue else { return }
            oldValue?.handKeyboardToWindow()
            oldValue?.removeFromSuperview()
            if let content {
                addSubview(content, positioned: .below, relativeTo: resizeHandle)
                (content as? any SessionGridCardContent)?.isInteractive = isEnlarged
            }
            needsLayout = true
        }
    }

    var isEnlarged = false {
        didSet {
            guard isEnlarged != oldValue else { return }
            (content as? any SessionGridCardContent)?.isInteractive = isEnlarged
            updateSizeButton()
        }
    }

    private var info = SessionGridCardInfo(title: "", state: .offline)
    private var attention: SessionGridAttention.Kind?
    private var blinks = false
    private var isWindowVisible = false
    private let title = ThemedLabel(font: Typography.system(size: TypeScale.detail, weight: TypeScale.emphasis))
    private let status = ThemedLabel(font: Typography.caption)
    private let sessionButton = TitlebarBandButton(symbol: "arrow.up.forward.square")
    private let sizeButton = TitlebarBandButton(symbol: "arrow.up.left.and.arrow.down.right")
    private let removeButton = TitlebarBandButton(symbol: "minus.rectangle")
    private let missing = NSStackView()
    private let missingLabel = ThemedLabel(font: Typography.body)

    init(member: SessionGridMemberKey) {
        self.member = member
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Metrics.itemCornerRadius
        layer?.cornerCurve = .continuous
        layer?.addSublayer(outline.layer)
        status.ink = .secondary
        missingLabel.ink = .secondary
        addSubview(title)
        addSubview(status)
        setUp(sessionButton, SessionGridStrings.goToSession, #selector(goToSession))
        setUp(sizeButton, SessionGridStrings.openLarge, #selector(toggleSize))
        setUp(removeButton, SessionGridStrings.removeFromGrid, #selector(removeCard))
        missing.orientation = .vertical
        missing.spacing = Metrics.space2
        missing.addArrangedSubview(missingLabel)
        missing.addArrangedSubview(ThemedBezelButton(title: SessionGridStrings.removeFromGrid, target: self, action: #selector(removeCard)))
        addSubview(missing)
        addSubview(resizeHandle)
        updateSizeButton()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("cmux.sessionGrid.card.\(member.terminal.rawValue)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func setUp(_ button: TitlebarBandButton, _ label: String, _ action: Selector) {
        button.symbolPointSize = { TypeScale.detail }
        button.target = self
        button.action = action
        button.setAccessibilityLabel(label)
        button.themedToolTip = label
        addSubview(button)
    }

    // MARK: What it shows

    func show(_ info: SessionGridCardInfo, attention: SessionGridAttention.Kind?, blinks: Bool) {
        self.info = info
        self.attention = attention
        self.blinks = blinks
        title.stringValue = info.title
        status.stringValue = attention.map(SessionGridStrings.kind) ?? ""
        let reason = info.state == .ended ? SessionGridStrings.sessionEnded : SessionGridStrings.notConnected
        missingLabel.stringValue = reason
        missing.isHidden = content != nil
        sizeButton.isHidden = content == nil
        sessionButton.isHidden = info.state == .ended
        setAccessibilityLabel(([info.title] + [status.stringValue, content == nil ? reason : ""].filter { !$0.isEmpty }).joined(separator: ", "))
        needsLayout = true
    }

    func updateOutline(isWindowVisible: Bool) {
        self.isWindowVisible = isWindowVisible
        applyColors()
    }

    private func applyColors() {
        performWithTheme {
            layer?.backgroundColor = Palette.surfaceBackground.cgColor
            layer?.borderColor = Palette.paneBorder.cgColor
            layer?.borderWidth = Metrics.lineWidth(1)
            outline.show(attention?.color.swatch.cgColor, blinks: blinks && isWindowVisible)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColors()
    }

    private func updateSizeButton() {
        sizeButton.symbol = isEnlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let label = isEnlarged ? SessionGridStrings.backToGrid : SessionGridStrings.openLarge
        sizeButton.setAccessibilityLabel(label)
        sizeButton.themedToolTip = label
    }

    // MARK: Size

    /// The picture's shape, width over height; 0 while it does not say.
    var aspect: Double {
        guard let size = (content as? any SessionGridCardContent)?.naturalSize, size.width > 0, size.height > 0 else { return 0 }
        return Double(size.width / size.height)
    }

    /// The largest card in `room` whose picture keeps its shape under the header, centered.
    func fitted(in room: NSRect) -> NSRect {
        let shape = CGFloat(aspect > 0 ? aspect : Self.defaultAspect)
        let edges = NSSize(width: Self.inset * 2, height: Self.headerHeight + Self.inset)
        let width = max(min(room.width - edges.width, (room.height - edges.height) * shape), 1)
        let size = NSSize(width: width + edges.width, height: width / shape + edges.height)
        return NSRect(origin: NSPoint(x: (room.midX - size.width / 2).rounded(), y: (room.midY - size.height / 2).rounded()), size: size)
    }

    override func layout() {
        super.layout()
        outline.place(in: bounds, cornerRadius: Metrics.itemCornerRadius)
        let picture = NSRect(x: Self.inset, y: Self.headerHeight, width: max(bounds.width - Self.inset * 2, 0),
                             height: max(bounds.height - Self.headerHeight - Self.inset, 0))
        if let content, content.frame != picture { content.frame = picture }
        let needed = missing.fittingSize
        missing.frame = NSRect(x: picture.midX - needed.width / 2, y: picture.midY - needed.height / 2, width: needed.width, height: needed.height)

        var trailing = bounds.width - Self.inset - Metrics.space1
        for button in [removeButton, sizeButton, sessionButton] where !button.isHidden {
            trailing -= Self.buttonSide
            button.frame = NSRect(x: trailing, y: (Self.headerHeight - Self.buttonSide) / 2, width: Self.buttonSide, height: Self.buttonSide)
        }
        let leading = Self.inset + Metrics.space2
        let room = max(trailing - Metrics.space1 - leading, 0)
        let statusSize = status.intrinsicContentSize
        let statusWidth = status.stringValue.isEmpty ? 0 : min(statusSize.width, room / 2)
        status.frame = NSRect(x: leading + room - statusWidth, y: (Self.headerHeight - statusSize.height) / 2, width: statusWidth, height: statusSize.height)
        let titleHeight = title.intrinsicContentSize.height
        title.frame = NSRect(x: leading, y: (Self.headerHeight - titleHeight) / 2,
                             width: max(room - statusWidth - (statusWidth > 0 ? Metrics.space2 : 0), 0), height: titleHeight)
        let side = SessionGridResizeHandle.side
        resizeHandle.frame = NSRect(x: bounds.width - side, y: bounds.height - side, width: side, height: side)
    }

    // MARK: Pointer and keyboard

    /// What takes the keyboard while the card is enlarged; nil without a picture.
    var focusTarget: NSView? { (content as? any InternalPageFocusing)?.focusTarget ?? content }

    /// A small card takes the click meant for its picture; its buttons and its corner keep theirs.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard !isEnlarged, let hit, let content, hit.isDescendant(of: content) else { return hit }
        return self
    }

    /// Stops here: outside an enlarged card a press minimizes it, on its header it does not.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        openLarge()
    }

    override func accessibilityPerformPress() -> Bool { openLarge() }

    @discardableResult
    private func openLarge() -> Bool {
        guard !isEnlarged, content != nil else { return false }
        onAction?(.enlarge)
        return true
    }

    @objc private func goToSession() { onAction?(.goToSession) }
    @objc private func toggleSize() { onAction?(isEnlarged ? .minimize : .enlarge) }
    @objc private func removeCard() { onAction?(.remove) }
}
