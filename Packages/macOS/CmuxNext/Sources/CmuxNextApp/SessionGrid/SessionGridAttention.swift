import CmuxNextCompat
import CmuxNextDaemon
import CmuxNextSettings
import os

nonisolated extension SessionGridAttention {
    /// What a terminal wants by its agent record; nil: nothing. A finished turn counts until it is read (`unreadTurn`).
    init?(agent: AgentStatus?, unreadTurn: Bool) {
        guard let agent else { return nil }
        let kind: Kind
        switch agent.state {
        case .blocked:
            kind = switch agent.blockedKind {
            case "permission": .permission
            case "question": .question
            case "plan": .plan
            default: .other // an error, a kind this app does not know, or a daemon that sends none
            }
        case .idle, .done:
            guard unreadTurn else { return nil }
            kind = .finished
        default:
            return nil
        }
        self.init(kind: kind, sinceMs: agent.sinceMs)
    }
}

extension SessionGridAttention {
    @MainActor init?(_ tab: TabModel) {
        guard tab.isLiveTerminal else { return nil }
        let notification = tab.notification
        self.init(agent: tab.agent,
                  unreadTurn: tab.hasUnread && notification?.level == .info && NotificationSource(wire: notification?.source) == .agent)
    }
}

extension SessionGridsService {
    private static let attentionLogger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    /// Keeps ``attention`` to what the terminals of every grid want, until the task is cancelled. One per app.
    /// `tab` is read inside observation (``AppServices/tab(of:)``).
    func followAttention(tab: @escaping @MainActor (SessionGridMemberKey) -> TabModel?) -> Task<Void, Never> {
        // task-owner: the caller, for the life of the app; event-driven (Observation)
        Task { [weak self] in
            for await now in ObservationStream({ [weak self] in self?.currentAttention(tab: tab) ?? [:] }) {
                self?.showAttention(now)
            }
        }
    }

    func currentAttention(tab: (SessionGridMemberKey) -> TabModel?) -> [SessionGridMemberKey: SessionGridAttention] {
        var now: [SessionGridMemberKey: SessionGridAttention] = [:]
        for member in grids.flatMap(\.members) where now[member.id] == nil {
            now[member.id] = tab(member.id).flatMap { SessionGridAttention($0) }
        }
        return now
    }

    func showAttention(_ now: [SessionGridMemberKey: SessionGridAttention]) {
        guard now != attention else { return }
        for member in Set(now.keys).union(attention.keys) where now[member] != attention[member] {
            let kind = now[member].map { String(describing: $0.kind) } ?? "none"
            Self.attentionLogger.info("attention kind=\(kind, privacy: .public) terminal=\(member.terminal.rawValue, privacy: .public) machine=\(member.machine, privacy: .public)")
        }
        attention = now
    }
}

extension AppServices {
    /// The tab of a grid member; nil while its machine is unknown or has no such terminal.
    func tab(of member: SessionGridMemberKey) -> TabModel? {
        machines.daemon(machine: member.machine)?.store.tab(terminalResource: member.terminal)
    }
}
