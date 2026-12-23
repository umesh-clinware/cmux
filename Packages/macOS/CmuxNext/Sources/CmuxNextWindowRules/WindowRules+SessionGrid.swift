import os

/// Where a session grid's cards sit (cmux-window-rules `session_grid`): page points, y down from the top.
extension WindowRules {
    /// A card's terminal shape (width over height; 0: not known yet) and its own scale (1: fills its slot).
    public nonisolated struct SessionGridCard: Encodable, Equatable, Sendable {
        public var aspect: Double
        public var scale: Double

        public init(aspect: Double, scale: Double) {
            self.aspect = aspect
            self.scale = scale
        }
    }

    public nonisolated struct SessionGridFrame: Decodable, Equatable, Sendable {
        public var x, y, width, height: Double
        /// The scale drawn: the card's own, kept in range and to the page's width.
        public var scale: Double
    }

    /// One frame per card, in the cards' order, and the content's whole height.
    public nonisolated struct SessionGridLayout: Decodable, Equatable, Sendable {
        public var columns: Int
        public var height: Double
        public var frames: [SessionGridFrame]
    }

    /// The cards' frames in a visible page of `width` x `height`, `gap` between them and along the edges.
    /// A plain even grid without the cards' scales when the FFI does not answer (one pinned before `window_grid_layout`).
    public func sessionGridLayout(width: Double, height: Double, gap: Double, cards: [SessionGridCard]) -> SessionGridLayout {
        struct Page: Encodable { var width, height, gap: Double; var cards: [SessionGridCard] }
        if let layout = call("window_grid_layout", Page(width: width, height: height, gap: gap, cards: cards), as: SessionGridLayout.self) {
            return layout
        }
        _ = Self.loggedFallback
        return Self.evenGrid(width: width, gap: gap, cards: cards)
    }

    static func evenGrid(width: Double, gap: Double, cards: [SessionGridCard]) -> SessionGridLayout {
        guard !cards.isEmpty else { return SessionGridLayout(columns: 0, height: 0, frames: []) }
        let columns = Int(Double(cards.count).squareRoot().rounded(.up)), rows = (cards.count + columns - 1) / columns
        let page = max(width, 1), gap = min(max(gap, 0), page / Double(2 * (columns + 1)))
        let cellWidth = (page - gap * Double(columns + 1)) / Double(columns), cellHeight = cellWidth / 1.6
        let frames = cards.enumerated().map { index, card in
            let aspect = card.aspect > 0 ? card.aspect : 1.6
            let cardWidth = min(cellWidth, cellHeight * aspect), cardHeight = cardWidth / aspect
            return SessionGridFrame(x: gap + Double(index % columns) * (cellWidth + gap) + (cellWidth - cardWidth) / 2,
                                    y: gap + Double(index / columns) * (cellHeight + gap) + (cellHeight - cardHeight) / 2,
                                    width: cardWidth, height: cardHeight, scale: 1)
        }
        return SessionGridLayout(columns: columns, height: gap + Double(rows) * (cellHeight + gap), frames: frames)
    }

    /// Once per run: a grid asks on every layout pass, and `call` already logs each one without an answer.
    private static let loggedFallback: Void = Logger(subsystem: "com.cmuxterm.app.next", category: "window-rules")
        .error("window_grid_layout did not answer: session grids use an even grid without card scales")
}
