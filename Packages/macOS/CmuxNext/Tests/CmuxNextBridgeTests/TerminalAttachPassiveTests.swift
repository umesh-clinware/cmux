import CmuxNextBridge
import CmuxNextDaemon
import Foundation
import Testing

/// A grid card's attach has no size (a nil `initialSize`): whatever the person does in the card, it never claims,
/// takes over or hides, so the daemon never resizes the real terminal for it.
struct TerminalAttachPassiveTests {
    @Test(.timeLimit(.minutes(1)))
    func anAttachWithNoSizeSendsNoClaimAndNoResize() async {
        let (log, logInput) = AsyncStream<String>.makeStream()
        let link = PassiveLink(log: logInput)
        let driver = TerminalAttachDriver<PassiveLink>(initialSize: nil, opener: { size in
            logInput.yield("open \(size.map { "\($0.cols)x\($0.rows)" } ?? "no size")")
            return link
        }, onGridSent: { size, _ in logInput.yield("grid \(size.cols)x\(size.rows)") })
        var lines = log.makeAsyncIterator()

        driver.start()
        let opened = await lines.next()
        #expect(opened == "open no size")

        // The card still learns the terminal's grid, from the replay.
        link.feed.yield(.replay(TerminalReplay(cols: 120, rows: 40, data: Data())))
        var learned = false
        while let step = await driver.nextStep() {
            if case .grid(columns: 120, rows: 40) = step { learned = true }
            if case .replay = step { break }
        }
        #expect(learned, "the card never learned the terminal's grid")

        // Everything a person or the app can do to a live view of it, but a resize.
        driver.focused()
        driver.input(Data("a".utf8))
        let typed = await lines.next()
        #expect(typed == "input")
        driver.takeOver(setLatest: true)
        driver.setVisible(false)
        driver.setVisible(true)
        // Another client resizes the terminal; the person then types and clicks in the card.
        link.feed.yield(.resized(TerminalReplay(cols: 90, rows: 30, data: Data())))
        while let step = await driver.nextStep() {
            if case .grid(columns: 90, rows: 30) = step { break }
        }
        driver.focused()
        driver.input(Data("b".utf8))
        let typedAgain = await lines.next()
        #expect(typedAgain == "input", "the card sent something about the terminal's size")

        driver.close()
        let closed = await lines.next()
        #expect(closed == "detach", "effects apply in order, so nothing about the size went out before the close")
    }
}

/// A link that logs what the driver sends on it; `feed` plays its stream.
nonisolated private final class PassiveLink: TerminalAttachLink {
    let events: AsyncStream<TerminalChannelEvent>
    let feed: AsyncStream<TerminalChannelEvent>.Continuation
    private let log: AsyncStream<String>.Continuation

    init(log: AsyncStream<String>.Continuation) {
        let (events, feed) = AsyncStream<TerminalChannelEvent>.makeStream()
        self.events = events
        self.feed = feed
        self.log = log
    }

    func sendInput(_ data: Data) { log.yield("input") }
    func sendClaim(reporting size: CellSize) { log.yield("claim \(size.cols)x\(size.rows)") }
    func sendTakeOver(reporting size: CellSize, setLatest: Bool) { log.yield("takeOver \(size.cols)x\(size.rows)") }
    func sendHidden(_ hidden: Bool) { log.yield(hidden ? "hide" : "unhide") }
    func sendSnapshotRequest(reason: SnapshotRequestReason) {}
    func detachNow() {
        log.yield("detach")
        feed.finish()
    }
}
