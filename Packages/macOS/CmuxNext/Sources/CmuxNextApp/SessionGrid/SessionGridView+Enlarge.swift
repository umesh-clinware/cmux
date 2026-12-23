import AppKit
import CmuxNextDesign
import QuartzCore

/// One card over the page. It is the same view with a bigger frame: nothing attaches again and no terminal changes
/// size. Its button, `grid.toggleCard` and a click outside put it back. Escape is the session's, so nothing here takes it.
extension SessionGridView {
    /// Enlarges the member's card and gives it the keyboard; false when it has no picture.
    @discardableResult
    func enlarge(_ member: SessionGridMemberKey) -> Bool {
        guard let card = self.card(member), card.content != nil else {
            Self.logger.info("grid card not enlarged: no picture terminal=\(member.terminal.rawValue, privacy: .public)")
            return false
        }
        enlarged = member
        lastEnlarged = member
        resizing = nil
        grids.markSeen(member)
        Self.logger.info("grid card enlarged terminal=\(member.terminal.rawValue, privacy: .public)")
        placeCards()
        needsLayout = true
        if !card.holdsKeyboard { FocusRoute(.person, "a grid card opened large").moveKeyboard(in: window, to: focusTarget) }
        return true
    }

    /// Puts the enlarged card back in its slot; the keyboard leaves it, so nothing is typed into a small card.
    func minimize() {
        guard let member = enlarged else { return }
        let held = card(member)?.holdsKeyboard == true
        enlarged = nil
        Self.logger.info("grid card minimized terminal=\(member.terminal.rawValue, privacy: .public)")
        placeCards()
        needsLayout = true
        if held { FocusRoute(.person, "a grid card went back to its slot").moveKeyboard(in: window, to: self) }
    }

    /// `grid.toggleCard`: minimizes the enlarged card, else enlarges the last one or the first with a picture.
    /// False when no card can open.
    @discardableResult
    func toggleCard() -> Bool {
        guard enlarged == nil else {
            minimize()
            return true
        }
        let ready = cards.filter { $0.content != nil }
        guard let card = ready.first(where: { $0.member == lastEnlarged }) ?? ready.first else {
            Self.logger.info("no grid card to enlarge grid=\(self.gridID, privacy: .public) cards=\(self.cards.count, privacy: .public)")
            return false
        }
        return enlarge(card.member)
    }

    /// A request that comes while its card is large and on screen is looked at already.
    func markEnlargedSeen() {
        if isWindowVisible, let enlarged { grids.markSeen(enlarged) }
    }

    /// The enlarged card above the dimmed page. By layer order, not subview order: moving a view among its siblings
    /// can take a live picture out of the window.
    func updateStacking() {
        scroll.isHeld = enlarged != nil
        for card in cards {
            card.isEnlarged = card.member == enlarged
            card.layer?.zPosition = card.isEnlarged ? 2 : card.member == resizing?.member ? 1 : 0
            card.resizeHandle.isHidden = enlarged != nil
        }
        document.enlargedCard = enlarged.flatMap(card)
    }
}

/// Holds the cards, top down. While one is enlarged it dims the others and takes every press outside that card.
final class SessionGridDocumentView: NSView {
    var onOutsidePress: (() -> Void)?
    weak var enlargedCard: SessionGridCardView? {
        didSet { if enlargedCard !== oldValue { updateDim() } }
    }
    private let dim = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        dim.zPosition = 1
        dim.isHidden = true
        layer?.addSublayer(dim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let enlargedCard else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return enlargedCard.hitTest(local) ?? self
    }

    override func mouseDown(with event: NSEvent) {
        if enlargedCard == nil { super.mouseDown(with: event) } else { onOutsidePress?() }
    }

    override func layout() {
        super.layout()
        updateDim()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDim()
    }

    private func updateDim() {
        performWithTheme {
            Motion.overlays.transaction(nil) {
                dim.frame = bounds
                dim.backgroundColor = Palette.legibilityScrim.cgColor
                dim.isHidden = enlargedCard == nil
            }
        }
    }
}

/// The cards' scroll view: it stays put while a card is enlarged over the page.
final class SessionGridScrollView: OverlayScrollView {
    var isHeld = false

    override func scrollWheel(with event: NSEvent) {
        if !isHeld { super.scrollWheel(with: event) }
    }
}
