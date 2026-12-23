import AppKit
import CmuxNextDesign

/// A card's corner drag. The card keeps its shape, so the pointer changes one number: its scale.
nonisolated struct SessionGridResize: Equatable {
    let member: SessionGridMemberKey
    /// The card's top left corner, which stays where it is until the drag ends.
    let origin: CGPoint
    /// Where the drag started, and the card's size, slot and drawn scale then.
    let start: CGPoint
    let cardSize: CGSize
    let startSlot: CGSize
    let startScale: Double
    /// ``SessionGridMember/scaleRange``, and no wider than the page.
    let limits: ClosedRange<Double>
    private(set) var scale: Double

    init(member: SessionGridMemberKey, card: CGRect, slot: CGSize, scale: Double, start: CGPoint, usableWidth: CGFloat) {
        self.member = member
        self.start = start
        origin = card.origin
        cardSize = card.size
        startSlot = slot
        startScale = scale
        let range = SessionGridMember.scaleRange
        let widest = slot.width > 0 ? scale * Double(usableWidth / slot.width) : range.upperBound
        limits = range.lowerBound...max(range.lowerBound, min(range.upperBound, widest))
        self.scale = scale
    }

    /// Follows the pointer along the card's diagonal.
    mutating func drag(to point: CGPoint) {
        let (width, height) = (cardSize.width, cardSize.height)
        guard width > 0, height > 0 else { return }
        let along = ((point.x - start.x) * width + (point.y - start.y) * height) / (width * width + height * height)
        scale = min(max(startScale * (1 + Double(along)), limits.lowerBound), limits.upperBound)
    }

    /// The slot the card fills at ``scale``.
    var slot: CGSize {
        let factor = CGFloat(scale / startScale)
        return CGSize(width: startSlot.width * factor, height: startSlot.height * factor)
    }
}

extension SessionGridView {
    private static let accessibilityStep = 0.25

    func handleResize(_ phase: SessionGridResizeHandle.Phase, of card: SessionGridCardView) {
        switch phase {
        case .began(let point):
            guard enlarged == nil else { return }
            resizing = SessionGridResize(member: card.member, card: card.frame, slot: card.slot.size, scale: card.drawnScale,
                                         start: document.convert(point, from: nil), usableWidth: document.bounds.width - Self.gap * 2)
        case .moved(let point):
            guard resizing?.member == card.member else { return }
            resizing?.drag(to: document.convert(point, from: nil))
            placeCards()
        case .ended:
            guard let done = resizing, done.member == card.member else { return }
            resizing = nil
            if done.scale != done.startScale { store(done.scale, of: card.member) }
            needsLayout = true
        case .stepped(let direction):
            store(card.drawnScale + Self.accessibilityStep * direction, of: card.member)
        }
    }

    /// Saved once, when the drag is over; a refused edit leaves the card as it was.
    private func store(_ scale: Double, of member: SessionGridMemberKey) {
        grids.setScale(scale, of: member, in: gridID)
        refresh()
    }
}

/// A card's bottom trailing corner.
final class SessionGridResizeHandle: NSView {
    enum Phase {
        /// Points are the window's.
        case began(NSPoint), moved(NSPoint), ended
        /// VoiceOver's larger (1) or smaller (-1).
        case stepped(Double)
    }

    static let side: CGFloat = 16
    var onDrag: ((Phase) -> Void)?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        setAccessibilityLabel(SessionGridStrings.resizeCard)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let mark = NSBezierPath()
        for reach in [5.0, 9.0] {
            mark.move(to: NSPoint(x: bounds.maxX - 4 - reach, y: bounds.maxY - 4))
            mark.line(to: NSPoint(x: bounds.maxX - 4, y: bounds.maxY - 4 - reach))
        }
        performWithTheme { Palette.textTertiary }.setStroke()
        mark.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func resetCursorRects() {
        guard #available(macOS 15, *) else { return addCursorRect(bounds, cursor: .crosshair) }
        addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
    }

    override func mouseDown(with event: NSEvent) { onDrag?(.began(event.locationInWindow)) }
    override func mouseDragged(with event: NSEvent) { onDrag?(.moved(event.locationInWindow)) }
    override func mouseUp(with event: NSEvent) { onDrag?(.ended) }

    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ direction: Double) -> Bool {
        onDrag?(.stepped(direction))
        return onDrag != nil
    }
}
