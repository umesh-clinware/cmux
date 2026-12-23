import CmuxNextAgentActivity
import CmuxNextAgentPane
@testable import CmuxNextApp
@testable import CmuxNextDaemon
import CmuxNextDesign
import CmuxNextWindowRules
import Foundation
import Testing

/// What a grid says its terminals want, and the answers its request list sends: only to the dialog the row showed.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
struct SessionGridAttentionTests {
    private static let member = SessionGridMemberKey(machine: "local", terminal: "term_1")

    private static func dialog(_ command: String) -> String {
        " Bash command\n   \(command)\n Do you want to proceed?\n ❯ 1. Yes\n   2. No (esc)\n\n Esc to cancel"
    }

    /// One terminal in one grid, its screen, and what was sent to it. No daemon.
    @MainActor final class Session {
        let store = DaemonStore()
        let lanes = AgentLaneStore()
        let grids = SessionGridsService(services: nil)
        let gridID: String
        var screen = "❯ "
        /// The screen the read before an answer gets, when it is another one.
        var screenAtAnswer: String?
        var failure: (any Error)?
        var reads = 0
        var sent: [[String]] = []
        /// Per refusal, whether it named an error.
        var refusals: [Bool] = []
        var opened: [String] = []
        let answerer = Answerer()
        private var following: Task<Void, Never>?
        private(set) lazy var requests = SessionGridRequests(gridID: gridID, grids: grids, lanes: lanes, source: .init(
            tab: { [store] in store.tab(terminalResource: $0.terminal) },
            screen: { [unowned self] _ in
                reads += 1
                return screen
            },
            answer: { [unowned self] _, pick in
                if let failure { throw failure }
                guard let keys = pick(screenAtAnswer ?? screen) else { return false }
                sent.append(keys)
                return true
            },
            chatAnswerer: { [answerer] in answerer },
            openChat: { [unowned self] in opened.append($0) },
            refuse: { [unowned self] in refusals.append($0 != nil) }), retries: [.zero])

        init(notification: TabNotification? = nil) throws {
            gridID = try #require(grids.create(name: "Backend", members: [SessionGridAttentionTests.member]))
            store.apply(.connected(DaemonIdentity(generation: "boot"), generationChanged: true))
            let pane = PaneSnapshot(id: 1, tabs: [TabSnapshot(surface: 1, terminalResourceID: "term_1", notification: notification)])
            let screen = ScreenSnapshot(id: 1, layout: .leaf(1), panes: [pane])
            store.apply(snapshot: DaemonTree(workspaces: [WorkspaceSnapshot(id: 1, key: nil, name: "w", screens: [screen])]))
            following = grids.followAttention { [store] in store.tab(terminalResource: $0.terminal) }
        }

        deinit { following?.cancel() }

        func report(_ state: AgentState, _ kind: String? = nil, since: UInt64 = 1, updated: UInt64 = 1) {
            store.apply(.agentChanged(AgentStatus(surface: 1, state: state, source: "hook", agent: "claude", updatedAtMs: updated, sinceMs: since, blockedKind: kind)))
        }

        var attention: SessionGridAttention? { grids.attention[SessionGridAttentionTests.member] }

        var shown: WindowRules.TerminalApproval? {
            guard case .dialog(let dialog)? = requests.rows.first?.offer else { return nil }
            return dialog
        }

        /// Asks for permission with `screen` drawn, and waits until the row offers its dialog.
        func ask(_ screen: String) async throws -> WindowRules.TerminalApproval {
            self.screen = screen
            requests.start()
            report(.blocked, "permission")
            #expect(await SessionGridAttentionTests.until { self.shown != nil })
            return try #require(shown)
        }
    }

    final class Answerer: AgentApprovalAnswering {
        var pending: AgentApproval?
        var answers: [Bool] = []

        func pendingApproval(session: String) async -> AgentApproval? { pending?.session == session ? pending : nil }

        func answer(_ approval: AgentApproval, allow: Bool) async -> Bool {
            guard pending == approval else { return false }
            pending = nil
            answers.append(allow)
            return true
        }
    }

    private static func until(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    // MARK: Attention

    @Test(arguments: [
        ("permission", SessionGridAttention.Kind.permission, GroupColor.red, true), ("question", .question, .orange, true),
        ("plan", .plan, .purple, true), ("error", .other, .grey, false), ("new_kind", .other, .grey, false), (nil, .other, .grey, false),
    ] as [(String?, SessionGridAttention.Kind, GroupColor, Bool)])
    func aBlockedTerminalShowsItsKind(_ wire: String?, _ kind: SessionGridAttention.Kind, _ color: GroupColor, _ blinks: Bool) throws {
        let status = AgentStatus(surface: 1, state: .blocked, updatedAtMs: 5, sinceMs: 4, blockedKind: wire)
        let attention = try #require(SessionGridAttention(agent: status, unreadTurn: true))
        #expect(attention == SessionGridAttention(kind: kind, sinceMs: 4))
        #expect(attention.kind.color == color)
        #expect(attention.kind.blinks == blinks)
    }

    @Test func onlyAnUnreadFinishedTurnIsGreen() {
        for state in [AgentState.idle, .done] {
            let status = AgentStatus(surface: 1, state: state, updatedAtMs: 5)
            #expect(SessionGridAttention(agent: status, unreadTurn: true)?.kind == .finished)
            #expect(SessionGridAttention(agent: status, unreadTurn: false) == nil)
        }
        #expect(SessionGridAttention(agent: AgentStatus(surface: 1, state: .working, updatedAtMs: 5), unreadTurn: true) == nil)
        #expect(SessionGridAttention(agent: nil, unreadTurn: true) == nil)
        #expect(SessionGridAttention.Kind.finished.color == .green)
    }

    @Test(arguments: [(NotificationLevel.info, "agent", true), (.info, "terminal", false), (.warning, "agent", false)])
    func onlyTheAgentsOwnNoticeMarksATurnFinished(_ level: NotificationLevel, _ source: String, _ finished: Bool) throws {
        let session = try Session(notification: TabNotification(notification: NotificationID(rawValue: 4), unread: true, level: level, source: source))
        session.report(.idle)
        let tab = try #require(session.store.tab(terminalResource: "term_1"))
        #expect((SessionGridAttention(tab)?.kind == .finished) == finished)
    }

    @Test func lookingStopsTheBlinkAndKeepsTheOutline() async throws {
        let session = try Session(), grids = session.grids
        session.report(.blocked, "permission")
        #expect(await Self.until { grids.blinks(Self.member) })
        grids.markSeen(Self.member)
        #expect(!grids.blinks(Self.member))
        #expect(session.attention?.kind == .permission, "looking took the outline too")

        session.report(.blocked, "permission", updated: 2)
        session.report(.blocked, "question", since: 3, updated: 3)
        #expect(await Self.until { session.attention?.kind == .question })
        #expect(grids.blinks(Self.member), "the next request must blink again")

        session.report(.working, since: 4, updated: 4)
        #expect(await Self.until { session.attention == nil })
    }

    // MARK: Answering a terminal

    @Test func aPressSendsThePickedOptionsKeysOnce() async throws {
        let session = try Session()
        let dialog = try await session.ask(Self.dialog("touch /tmp/x"))
        #expect(dialog.command == "touch /tmp/x")
        let no = try #require(dialog.options.last)
        session.requests.answer(Self.member, with: no, of: dialog.id)
        session.requests.answer(Self.member, with: no, of: dialog.id)
        #expect(session.shown == nil, "the buttons go with the press")
        #expect(!session.grids.blinks(Self.member))
        let reads = session.reads
        #expect(await Self.until { session.sent.count == 1 && session.reads > reads })
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.sent == [["down", "enter"]])
        #expect(session.shown == nil, "the answered dialog, still drawn, was offered again")
        #expect(session.refusals.isEmpty)

        session.screen = Self.dialog("rm /tmp/x")
        session.report(.blocked, "permission", updated: 2)
        #expect(await Self.until { session.shown?.command == "rm /tmp/x" }, "the next dialog of the same wait has its own answers")
    }

    @Test(arguments: ["rm -rf /tmp/x", nil] as [String?])
    func aChangedOrVanishedDialogGetsNoKeys(_ other: String?) async throws {
        let session = try Session()
        let dialog = try await session.ask(Self.dialog("touch /tmp/x"))
        session.screenAtAnswer = other.map(Self.dialog) ?? "❯ "
        session.requests.answer(Self.member, with: try #require(dialog.options.first), of: dialog.id)
        #expect(await Self.until { !session.refusals.isEmpty })
        #expect(session.sent.isEmpty)
        #expect(session.refusals == [false])
    }

    @Test func aFailedAnswerIsToldAndNotOfferedAgain() async throws {
        let session = try Session()
        let dialog = try await session.ask(Self.dialog("touch /tmp/x"))
        session.failure = DaemonError.notConnected
        session.requests.answer(Self.member, with: try #require(dialog.options.first), of: dialog.id)
        #expect(await Self.until { session.refusals == [true] })
        let reads = session.reads
        session.report(.blocked, "permission", updated: 2)
        #expect(await Self.until { session.reads > reads })
        #expect(session.shown == nil, "its keys may have gone out")
    }

    @Test func anUnreadableDialogOnlyOpens() async throws {
        let session = try Session()
        var opened: [SessionGridMemberKey] = []
        session.requests.onOpenTerminal = { opened.append($0) }
        session.requests.start()
        session.report(.blocked, "question")
        #expect(await Self.until { session.reads > 0 && !session.requests.rows.isEmpty })
        let row = try #require(session.requests.rows.first)
        #expect(row.kind == .question)
        #expect(row.offer == nil)

        let view = SessionGridRequestRowView(id: row.id, requests: session.requests)
        view.show(row)
        #expect(view.buttons.map { $0.accessibilityLabel() } == [SessionGridStrings.openRequest])
        view.buttons.first?.onPress?()
        #expect(opened == [Self.member])
        #expect(!session.grids.blinks(Self.member))
        #expect(session.sent.isEmpty)
    }

    @Test func aStoppedListReadsNoScreen() async throws {
        let session = try Session()
        _ = try await session.ask(Self.dialog("touch /tmp/x"))
        session.requests.stop()
        #expect(session.requests.rows.isEmpty)
        let reads = session.reads
        session.report(.blocked, "permission", since: 2, updated: 2)
        #expect(await Self.until { session.attention?.sinceMs == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.reads == reads)
    }

    // MARK: Agent chats

    @Test func aChatAnswersOnlyThePermissionItsRowShowed() async throws {
        let session = try Session()
        let approval = AgentApproval(session: "s1", permission: "p1", digest: "d1", summary: "Run tests")
        session.answerer.pending = approval
        func lane(_ id: String, peer: String? = nil) -> AgentActivityLane {
            AgentActivityLane(id: id, name: id, title: id, peer: peer, parent: nil, state: .input, since: Date(timeIntervalSince1970: 1), error: nil)
        }
        session.lanes.lanes = ["s1": lane("s1"), "far": lane("far", peer: "other-mac")]
        session.requests.start()
        #expect(await Self.until { session.requests.rows.first?.offer == .permission(approval) })
        #expect(session.requests.rows.map(\.id) == [.chat("s1")], "another Mac's chat answers there")
        #expect(session.requests.rows.first?.kind == .permission)

        session.requests.answer(chat: "s1", permission: "p0", allow: true)
        session.requests.answer(chat: "s1", permission: "p1", allow: false)
        #expect(await Self.until { session.answerer.answers == [false] })
        #expect(session.refusals.isEmpty)
        session.requests.open(.chat("s1"))
        #expect(session.opened == ["s1"])
    }
}
