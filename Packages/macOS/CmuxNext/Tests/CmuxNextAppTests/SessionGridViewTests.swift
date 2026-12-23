import AppKit
@testable import CmuxNextApp
import CmuxNextDaemon
import CmuxNextDesign
import CmuxNextTestSupport
import Testing

/// The grid page over plain pictures: no daemon and no terminal, so any other kind of card would pass too.
@MainActor @Suite(.serialized, .closesItsWindows) struct SessionGridViewTests {
    /// A picture of a fixed shape that records the keys it gets.
    final class Picture: NSView, SessionGridCardContent {
        var naturalSize = NSSize(width: 1000, height: 500)
        var onNaturalSizeChange: (() -> Void)?
        var isInteractive = false
        var keys: [UInt16] = []
        var focusTarget: NSView { self }
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
    }

    @MainActor final class Page {
        let grids = SessionGridsService(services: nil)
        let members: [SessionGridMemberKey]
        let gridID: String
        let view: SessionGridView
        let window: NSWindow
        var pictures: [SessionGridMemberKey: Picture] = [:]
        var made = 0
        var states: [SessionGridMemberKey: SessionGridCardInfo.State]

        init(_ count: Int = 2, states: [Int: SessionGridCardInfo.State] = [:]) throws {
            members = (0..<count).map { SessionGridMemberKey(machine: "local", terminal: ResourceID(rawValue: "term_\($0)")) }
            gridID = try #require(grids.create(name: "Backend", members: members))
            self.states = Dictionary(uniqueKeysWithValues: members.enumerated().map { ($1, states[$0] ?? .live) })
            weak var page: Page?
            view = SessionGridView(gridID: gridID, grids: grids, source: SessionGridSource(
                info: { SessionGridCardInfo(title: $0.terminal.rawValue, state: page?.states[$0] ?? .ended) },
                makeContent: { member in
                    let picture = Picture()
                    page?.pictures[member] = picture
                    page?.made += 1
                    return picture
                },
                goToSession: { _ in }))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            page = self
            window.contentView = view
            settle()
        }

        func settle() {
            view.refresh()
            view.needsLayout = true
            window.layoutIfNeeded()
        }

        func card(_ index: Int) throws -> SessionGridCardView { try #require(view.card(members[index])) }
        func picture(_ index: Int) throws -> Picture { try #require(pictures[members[index]]) }
        func scale(_ index: Int) -> Double? { grids.grid(gridID)?.members[index].scale }

        /// Drags the card's corner by `delta` (right and down), without letting go.
        func drag(_ index: Int, by delta: CGSize) throws {
            let handle = try card(index).resizeHandle
            let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            handle.onDrag?(.began(start))
            handle.onDrag?(.moved(NSPoint(x: start.x + delta.width, y: start.y - delta.height)))
        }

        func ask(_ index: Int, _ kind: SessionGridAttention.Kind, sinceMs: UInt64 = 1) {
            grids.attention[members[index]] = SessionGridAttention(kind: kind, sinceMs: sinceMs)
            settle()
        }
    }

    private static func shape(_ picture: NSView) -> Double { picture.frame.width / picture.frame.height }

    private static func withReduceMotion(_ reduce: Bool, _ body: () throws -> Void) rethrows {
        Motion.reduceMotionOverride = reduce
        defer { Motion.reduceMotionOverride = nil }
        try body()
    }

    // MARK: Resize and Tidy

    @Test func aDragKeepsTheShapeAndStoresOnlyAScale() throws {
        let page = try Page()
        let before = try page.card(0).frame
        try page.drag(0, by: CGSize(width: before.width * -0.3, height: before.height * -0.3))
        page.window.layoutIfNeeded()
        let held = try page.card(0)
        #expect(held.frame.width < before.width)
        #expect(held.frame.origin == before.origin, "the corner opposite the pointer moved")
        #expect(abs(Self.shape(try page.picture(0)) - 2) < 0.001)
        #expect(page.scale(0) == 1, "a drag saves nothing before it ends")

        held.resizeHandle.onDrag?(.ended)
        page.settle()
        let scale = try #require(page.scale(0))
        #expect(abs(scale - 0.7) < 0.01)
        #expect(page.scale(1) == 1)
        #expect(abs(Self.shape(try page.picture(0)) - 2) < 0.001)
        #expect(page.made == 2, "a resize made a picture again")
    }

    @Test func aDragStopsAtTheSmallestScaleAndAtThePagesWidth() {
        let member = SessionGridMemberKey(machine: "local", terminal: "term_0")
        var resize = SessionGridResize(member: member, card: CGRect(x: 0, y: 0, width: 400, height: 200), slot: CGSize(width: 400, height: 200),
                                       scale: 1, start: .zero, usableWidth: 1000)
        resize.drag(to: CGPoint(x: 5000, y: 5000))
        #expect(resize.scale == 2.5)
        #expect(resize.slot == CGSize(width: 1000, height: 500))
        resize.drag(to: CGPoint(x: -5000, y: -5000))
        #expect(resize.scale == SessionGridMember.scaleRange.lowerBound)
    }

    @Test func aPressOnTheCornerWithoutADragStoresNothing() throws {
        let page = try Page()
        page.grids.setScale(3, of: page.members[0], in: page.gridID)
        page.settle()
        try page.drag(0, by: .zero)
        try page.card(0).resizeHandle.onDrag?(.ended)
        #expect(page.scale(0) == 3)
    }

    @Test func tidyPutsEveryCardBackToItsSlot() throws {
        let page = try Page(4)
        let before = page.view.cards.map(\.frame)
        page.grids.setScale(2, of: page.members[1], in: page.gridID)
        page.grids.setScale(0.5, of: page.members[2], in: page.gridID)
        page.settle()
        page.grids.tidy(page.gridID)
        page.settle()
        #expect(page.grids.grid(page.gridID)?.members.map(\.scale) == [1, 1, 1, 1])
        #expect(page.view.cards.map(\.frame) == before)
    }

    // MARK: Enlarge

    @Test func minimizingReturnsTheCardToItsSlot() throws {
        let page = try Page()
        let before = try page.card(0).frame, picture = try page.picture(0)
        #expect(page.view.enlarge(page.members[0]))
        page.window.layoutIfNeeded()
        #expect(try page.card(0).frame.width > before.width)
        #expect(picture.isInteractive && page.window.firstResponder === picture)

        page.view.minimize()
        page.window.layoutIfNeeded()
        #expect(try page.card(0).frame == before)
        #expect(!picture.isInteractive)
        #expect(page.window.firstResponder === page.view, "the keyboard stayed in a small card")
        #expect(try page.card(0).content === picture && page.made == 2, "enlarging made another picture")
    }

    @Test func escapeGoesToTheSessionAndNeverMinimizes() throws {
        let page = try Page()
        page.view.enlarge(page.members[0])
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber,
                                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(!page.view.performKeyEquivalent(with: escape))
        page.window.firstResponder?.keyDown(with: escape)
        #expect(try page.picture(0).keys == [53])
        #expect(page.view.enlarged == page.members[0])
    }

    @Test func aSmallCardTakesTheClickAndAnEnlargedOnePassesItOn() throws {
        let page = try Page()
        let card = try page.card(0), picture = try page.picture(0), document = page.view.document
        let inside = { document.convert(NSPoint(x: picture.bounds.midX, y: picture.bounds.midY), from: picture) }
        #expect(card.hitTest(inside()) === card)
        page.view.enlarge(page.members[0])
        page.window.layoutIfNeeded()
        #expect(card.hitTest(inside()) === picture)
        let outside = document.convert(NSPoint(x: 1, y: 1), to: document.superview)
        #expect(document.hitTest(outside) === document)
        document.onOutsidePress?()
        #expect(page.view.enlarged == nil)
    }

    @Test func theToggleOpensTheLastCardAgain() throws {
        let page = try Page()
        page.view.enlarge(page.members[1])
        #expect(page.view.toggleCard() && page.view.enlarged == nil)
        #expect(page.view.toggleCard() && page.view.enlarged == page.members[1])
    }

    @Test func aRemovedMemberTakesItsEnlargedCardWithIt() throws {
        let page = try Page()
        page.view.enlarge(page.members[0])
        page.grids.remove(page.members[0], from: page.gridID)
        page.settle()
        #expect(page.view.enlarged == nil)
        #expect(page.view.cards.map(\.member) == [page.members[1]])
        #expect(try page.picture(0).window == nil)
    }

    @Test func anEnlargedCardWhoseSessionEndsLeavesTheKeyboardToThePage() throws {
        let page = try Page()
        page.view.enlarge(page.members[0])
        page.states[page.members[0]] = .ended
        page.settle()
        #expect(page.view.enlarged == nil)
        #expect(try page.card(0).content == nil)
        #expect(page.window.firstResponder === page.view)
    }

    @Test func anEndedSessionHasNoPictureAndDoesNotOpen() throws {
        let page = try Page(states: [0: .ended])
        #expect(try page.card(0).content == nil)
        #expect(page.made == 1)
        #expect(!page.view.enlarge(page.members[0]))
        #expect(try page.card(0).accessibilityLabel()?.contains(SessionGridStrings.sessionEnded) == true)
    }

    @Test func aPlainViewIsAPictureToo() throws {
        let grids = SessionGridsService(services: nil)
        let member = SessionGridMemberKey(machine: "local", terminal: "term_plain")
        let gridID = try #require(grids.create(members: [member]))
        let plain = NSView()
        let view = SessionGridView(gridID: gridID, grids: grids, source: SessionGridSource(
            info: { _ in SessionGridCardInfo(title: "Plain", state: .live) }, makeContent: { _ in plain }, goToSession: { _ in }))
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.refresh()
        view.layoutSubtreeIfNeeded()
        #expect(plain.isDescendant(of: view) && plain.frame.width > 0)
        #expect(view.enlarge(member))
    }

    /// A page restored at launch has no name yet, and a rename must reach the titlebar.
    @Test func thePageTellsItsNameWhenItChanges() throws {
        let page = try Page()
        var names: [String] = []
        page.view.onName = { names.append($0) }
        page.settle()
        page.grids.rename(page.gridID, to: "Release")
        page.settle()
        #expect(names == ["Release"])
    }

    // MARK: Outline

    @Test(.enabled("needs animations on") { await Motion.indicators.isEnabled })
    func anUnseenRequestBlinksUntilTheCardIsOpened() throws {
        try Self.withReduceMotion(false) {
            let page = try Page()
            page.view.isWindowVisible = true
            page.ask(0, .permission)
            let outline = try page.card(0).outline
            #expect(outline.isBlinking && !outline.layer.isHidden)
            #expect(try page.card(1).outline.layer.isHidden)

            page.view.enlarge(page.members[0])
            page.settle()
            #expect(!outline.isBlinking && !outline.layer.isHidden, "looking stops the blink, not the outline")

            page.view.minimize()
            page.ask(0, .permission, sinceMs: 2)
            #expect(outline.isBlinking, "a new request blinks again")
        }
    }

    @Test func nothingBlinksInACoveredWindow() throws {
        try Self.withReduceMotion(false) {
            let page = try Page()
            page.view.isWindowVisible = true
            page.ask(0, .question)
            page.view.isWindowVisible = false
            let outline = try page.card(0).outline
            #expect(!outline.isBlinking && !outline.layer.isHidden)
        }
    }

    @Test func theOutlineIsSteadyUnderReduceMotion() throws {
        try Self.withReduceMotion(true) {
            let page = try Page()
            page.view.isWindowVisible = true
            page.ask(0, .plan)
            let outline = try page.card(0).outline
            #expect(!outline.isBlinking && !outline.layer.isHidden)
        }
    }

    @Test func aFinishedTurnIsSteady() throws {
        try Self.withReduceMotion(false) {
            let page = try Page()
            page.view.isWindowVisible = true
            page.ask(0, .finished)
            let outline = try page.card(0).outline
            #expect(!outline.isBlinking && !outline.layer.isHidden)
        }
    }
}
