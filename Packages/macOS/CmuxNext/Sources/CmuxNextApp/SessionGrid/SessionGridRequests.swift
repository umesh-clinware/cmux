import CmuxNextAgentActivity
import CmuxNextAgentPane
import CmuxNextCompat
import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextWindowRules
import Foundation
import Observation
import os

/// What waits for the person in one grid: its terminals' requests and this Mac's waiting agent chats, oldest first.
///
///     asks (Observation) --> read the screen or the chat's prompt --> offer --> row with answers
///     press --> offer gone --> read again --> same dialog? --> its keys
///
/// An answer goes out only while the same request is still pending. Without an offer the row only opens. The Feed's
/// refusal of this Mac's own requests is untouched: chats answer through the approval banners' answerer.
@Observable
final class SessionGridRequests {
    nonisolated enum ID: Hashable, Sendable {
        case terminal(SessionGridMemberKey)
        case chat(String)
    }

    /// The one request a row can answer.
    nonisolated enum Offer: Equatable, Sendable {
        case dialog(WindowRules.TerminalApproval)
        case permission(AgentApproval)
    }

    nonisolated struct Row: Equatable, Sendable {
        var id: ID
        var title: String
        var kind: SessionGridAttention.Kind
        var offer: Offer?
    }

    /// One wait: another `request` is a new one, another `revision` means what it shows may have changed.
    private nonisolated struct Ask: Equatable, Sendable {
        nonisolated enum Request: Equatable, Sendable {
            case terminal(SessionGridAttention)
            case chat(since: Date?, step: String?)
        }

        var id: ID
        var title: String
        var sinceMs: UInt64
        var request: Request
        var revision: [UInt64]
    }

    /// What the list takes from the app.
    struct Source {
        /// Read inside observation.
        var tab: (SessionGridMemberKey) -> TabModel?
        var screen: (SessionGridMemberKey) async throws -> String
        /// Reads the member's screen again and sends it the keys `pick` returns for it; false, and nothing sent, when it returns nil.
        var answer: (SessionGridMemberKey, _ pick: @escaping @Sendable (String) -> [String]?) async throws -> Bool
        /// Nil without a local agent service.
        var chatAnswerer: () async -> (any AgentApprovalAnswering)?
        var openChat: (String) -> Void
        /// Tells the person an answer did not go out: the error, or nil when the request changed.
        var refuse: ((any Error)?) -> Void
    }

    /// Opens a terminal's row; the page enlarges its card.
    @ObservationIgnored var onOpenTerminal: ((SessionGridMemberKey) -> Void)?

    private let gridID: String
    private let grids: SessionGridsService
    private let lanes: AgentLaneStore
    private let source: Source
    /// The waits between reads of a screen that shows no dialog yet: an agent reports before it draws one.
    private let retries: [Duration]
    private var asks: [Ask] = []
    private var offers: [ID: Offer] = [:]
    /// The dialog last answered in each wait: while it is still drawn, no second press may answer it.
    @ObservationIgnored private var answered: [SessionGridMemberKey: String] = [:]
    @ObservationIgnored private var reads: [ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var following: OwnedTask?
    @ObservationIgnored private let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    init(gridID: String, grids: SessionGridsService, lanes: AgentLaneStore = .shared, source: Source,
         retries: [Duration] = [.zero, .milliseconds(300), .seconds(1), .seconds(3)]) {
        self.gridID = gridID
        self.grids = grids
        self.lanes = lanes
        self.source = source
        self.retries = retries
    }

    var rows: [Row] {
        asks.map { ask in
            let offer = offers[ask.id]
            let kind: SessionGridAttention.Kind = switch ask.request {
            case .terminal(let attention): attention.kind
            case .chat: offer == nil ? .other : .permission
            }
            return Row(id: ask.id, title: ask.title, kind: kind, offer: offer)
        }
    }

    // MARK: Following

    /// Reads screens and prompts only between `start` and `stop`: while the list is on screen.
    func start() {
        guard following == nil else { return }
        logger.info("grid requests followed grid=\(self.gridID, privacy: .public)")
        // task-owner: `following`; event-driven (Observation)
        following = Task { [weak self] in
            for await asks in ObservationStream({ [weak self] in self?.current() ?? [] }) { self?.sync(asks) }
        }.owned()
    }

    func stop() {
        guard following != nil else { return }
        logger.info("grid requests no longer followed grid=\(self.gridID, privacy: .public) rows=\(self.asks.count, privacy: .public)")
        following = nil
        sync([])
    }

    private func current() -> [Ask] {
        let terminals = (grids.grid(gridID)?.members ?? []).compactMap { member -> Ask? in
            guard let attention = grids.attention[member.id], attention.kind != .finished, let tab = source.tab(member.id) else { return nil }
            return Ask(id: .terminal(member.id), title: tab.displayTitle, sinceMs: attention.sinceMs ?? 0, request: .terminal(attention),
                       revision: [tab.agent?.updatedAtMs ?? 0, tab.lastOutputMs ?? 0])
        }
        let chats = lanes.waitingSessions.compactMap { session -> Ask? in
            // Another Mac's chat answers there, and one that only watches a terminal asks in that terminal.
            guard let lane = lanes.lane(session), lane.state == .input, lane.peer == nil, !lane.watches else { return nil }
            return Ask(id: .chat(session), title: lane.title, sinceMs: UInt64(max(lane.since?.timeIntervalSince1970 ?? 0, 0) * 1000),
                       request: .chat(since: lane.since, step: lane.step), revision: [])
        }.sorted { $0.title < $1.title }
        return (terminals + chats).sorted { $0.sinceMs < $1.sinceMs }
    }

    private func sync(_ next: [Ask]) {
        guard next != asks else { return }
        let before = Dictionary(asks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        asks = next
        for id in before.keys where !next.contains(where: { $0.id == id }) { forget(id) }
        for ask in next {
            let old = before[ask.id]
            if old?.request != ask.request {
                forget(ask.id)
                logger.info("grid request \(self.name(ask.id), privacy: .public) waits grid=\(self.gridID, privacy: .public)")
                read(ask.id)
            } else if old?.revision != ask.revision {
                read(ask.id)
            }
        }
    }

    private func forget(_ id: ID) {
        reads.removeValue(forKey: id)?.cancel()
        if offers[id] != nil { offers[id] = nil }
        if case .terminal(let member) = id { answered[member] = nil }
    }

    private func read(_ id: ID) {
        reads[id]?.cancel()
        // task-owner: `reads`: a few reads per change of a waiting request, cancelled when it ends or the list leaves
        reads[id] = Task { [weak self] in
            switch id {
            case .terminal(let member): await self?.readDialog(member)
            case .chat(let session): await self?.readPermission(session)
            }
        }
    }

    private func readDialog(_ member: SessionGridMemberKey) async {
        for wait in retries {
            // wakeup-allow: at most `retries` bounded waits per change of a waiting request
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            let screen: String
            do {
                screen = try await source.screen(member)
            } catch {
                guard !Task.isCancelled else { return }
                logger.warning("grid request screen not read terminal=\(member.terminal.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
            guard !Task.isCancelled else { return }
            let dialog = WindowRules().terminalApproval(screen: screen).flatMap { $0.id == answered[member] ? nil : $0 }
            show(dialog.map(Offer.dialog), for: .terminal(member))
            if let dialog {
                logger.info("grid request has a dialog options=\(dialog.options.count, privacy: .public) terminal=\(member.terminal.rawValue, privacy: .public)")
                return
            }
        }
        logger.info("grid request only opens: no dialog to answer on its screen terminal=\(member.terminal.rawValue, privacy: .public)")
    }

    private func readPermission(_ session: String) async {
        guard let answerer = await source.chatAnswerer() else {
            logger.info("grid request only opens: no local agent service session=\(session, privacy: .public)")
            return
        }
        let approval = await answerer.pendingApproval(session: session)
        guard !Task.isCancelled else { return }
        logger.info("grid request answerable=\(approval != nil, privacy: .public) session=\(session, privacy: .public)")
        show(approval.map(Offer.permission), for: .chat(session))
    }

    private func show(_ offer: Offer?, for id: ID) {
        if offers[id] != offer { offers[id] = offer }
    }

    // MARK: The person's part

    /// The row was selected: its terminal counts as looked at, and its card or chat opens.
    func open(_ id: ID) {
        logger.info("grid request opened \(self.name(id), privacy: .public) grid=\(self.gridID, privacy: .public)")
        switch id {
        case .terminal(let member):
            grids.markSeen(member)
            onOpenTerminal?(member)
        case .chat(let session):
            source.openChat(session)
        }
    }

    /// Picks `option` of the dialog `dialog`, the one the row showed.
    func answer(_ member: SessionGridMemberKey, with option: WindowRules.TerminalApproval.Option, of dialog: String) {
        let id = ID.terminal(member)
        guard case .dialog(let shown)? = offers[id], shown.id == dialog else {
            logger.info("grid answer skipped: its row no longer shows that dialog terminal=\(member.terminal.rawValue, privacy: .public)")
            return
        }
        reads.removeValue(forKey: id)?.cancel()
        offers[id] = nil
        answered[member] = dialog
        grids.markSeen(member)
        // task-owner: one answer per press
        Task { [weak self, source] in
            do {
                let sent = try await source.answer(member) { WindowRules().terminalApprovalKeys(screen: $0, option: option, of: dialog) }
                self?.finished(member, dialog, sent: sent)
            } catch {
                // The keys may have gone out, so this dialog is not offered again; its row still opens.
                self?.logger.error("grid answer failed terminal=\(member.terminal.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
                source.refuse(error)
            }
        }
    }

    private func finished(_ member: SessionGridMemberKey, _ dialog: String, sent: Bool) {
        if sent {
            logger.info("grid answer sent terminal=\(member.terminal.rawValue, privacy: .public)")
        } else {
            logger.warning("grid answer not sent: the screen no longer shows that dialog terminal=\(member.terminal.rawValue, privacy: .public)")
            if answered[member] == dialog { answered[member] = nil }
            source.refuse(nil)
        }
        readAgain(.terminal(member))
    }

    /// Allows once or denies the chat's tool permission `permission`, the one the row showed.
    func answer(chat session: String, permission: String, allow: Bool) {
        let id = ID.chat(session)
        guard case .permission(let approval)? = offers[id], approval.permission == permission else {
            logger.info("grid answer skipped: its row no longer shows that prompt session=\(session, privacy: .public)")
            return
        }
        reads.removeValue(forKey: id)?.cancel()
        offers[id] = nil
        // task-owner: one answer per press
        Task { [weak self, source] in
            let sent = await source.chatAnswerer()?.answer(approval, allow: allow) ?? false
            self?.logger.info("grid answer sent=\(sent, privacy: .public) session=\(session, privacy: .public)")
            if !sent { source.refuse(nil) }
            self?.readAgain(id)
        }
    }

    private func readAgain(_ id: ID) {
        if asks.contains(where: { $0.id == id }) { read(id) }
    }

    private func name(_ id: ID) -> String {
        switch id {
        case .terminal(let member): "terminal=\(member.terminal.rawValue)"
        case .chat(let session): "session=\(session)"
        }
    }
}

extension SessionGridRequests.Source {
    /// The app's terminals and this Mac's agent chats.
    static func live(_ services: AppServices) -> Self {
        var answerer: (any AgentApprovalAnswering)?
        return Self(
            tab: { [weak services] in services?.tab(of: $0) },
            screen: { [weak services] member in
                guard let tab = services?.tab(of: member), let connection = services?.machines.daemon(machine: member.machine)?.connection else {
                    throw DaemonError.notConnected
                }
                return try await connection.request(ReadScreenRequest(surface: tab.surface)).text
            },
            answer: { [weak services] member, pick in
                guard let tab = services?.tab(of: member), let daemon = services?.machines.daemon(machine: member.machine),
                      let generation = daemon.store.generation else { throw DaemonError.notConnected }
                let surface = tab.surface
                return try await daemon.perform("send-key") { connection in
                    let screen = try await connection.request(ReadScreenRequest(surface: surface)).text
                    // A surface id names another terminal after a daemon restart.
                    guard connection.identity?.generation == generation, let keys = pick(screen) else { return false }
                    try await connection.sendKeys(surface, keys)
                    return true
                }
            },
            chatAnswerer: { [weak services] in
                if answerer == nil, let services, let environment = await QuitAgents.warm(services).value {
                    answerer = AcpmuxApprovalAnswerer(environment: environment)
                }
                return answerer
            },
            openChat: { [weak services] session in
                if let services { SidebarPriorityFeed.open(session: session, services: services) }
            },
            refuse: { [weak services] error in
                if let error {
                    services?.registry.refuse(thrown: error)
                } else {
                    services?.registry.refuse(SessionGridStrings.requestChanged)
                }
            })
    }
}
