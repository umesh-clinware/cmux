import CmuxNextCompat
import CmuxNextDaemon
import Foundation
import Observation
import os

/// The person's grids and what their terminals want, for every window of this app. The home daemon's
/// `session-grids` projection keeps the grids (``SessionGridsStore``), read on each connect. An edit
/// shows in its own turn and is saved after it, in order; one that cannot be saved is undone and refused.
@Observable
final class SessionGridsService {
    private(set) var grids: [SessionGrid] = []
    /// False until the stored grids were read once: a missing grid may still arrive.
    private(set) var isLoaded = false
    /// What each terminal wants now, by member; the attention source writes it.
    var attention: [SessionGridMemberKey: SessionGridAttention] = [:]
    /// The attention last looked at in this app run, by member.
    private var seen: [SessionGridMemberKey: SessionGridAttention] = [:]

    /// Nil in tests: the grids then live in memory only.
    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private var saved: (connection: ObjectIdentifier, store: SessionGridsStore)?
    @ObservationIgnored private var observation: Task<Void, Never>?
    /// The grids as the daemon last confirmed them: what shows once nothing is queued.
    @ObservationIgnored private var confirmed: [SessionGrid] = []
    /// The last queued read or write; each waits for the one before it.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var queued = 0
    @ObservationIgnored private let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    init(services: AppServices?) {
        self.services = services
        guard let daemon = services?.daemon else {
            isLoaded = true
            return
        }
        observation = Task { [weak self] in
            for await live in ObservationStream({ daemon.isLive }) where live { self?.load() }
        }
    }

    // cx-t7hu: not an isolated deinit; its runtime hop traps when released inside an action's task-local scope.
    nonisolated deinit {
        observation?.cancel()
    }

    func grid(_ id: String) -> SessionGrid? {
        grids.first { $0.id == id }
    }

    // MARK: Edits (each false when nothing changed, or when it was refused: the grids cannot be saved now)

    /// Makes a grid of `members`, named `name` or "Grid N"; its id, or nil when it cannot be saved now.
    @discardableResult
    func create(name: String? = nil, members: [SessionGridMemberKey] = []) -> String? {
        let id = "grid_" + UUID().uuidString.replacing("-", with: "").lowercased()
        let name = Self.cleaned(name) ?? defaultName()
        let created = edit("create", grid: id) { document in
            document.addGrid(id: id, name: name)
            for member in members { document.add(member, to: id) }
        }
        return created ? id : nil
    }

    @discardableResult
    func rename(_ id: String, to name: String) -> Bool {
        guard let name = Self.cleaned(name) else { return false }
        return edit("rename", grid: id) { $0.renameGrid(id, to: name) }
    }

    @discardableResult
    func delete(_ id: String) -> Bool {
        edit("delete", grid: id) { $0.removeGrid(id) }
    }

    @discardableResult
    func add(_ member: SessionGridMemberKey, to id: String) -> Bool {
        edit("add", grid: id, member: member) { $0.add(member, to: id) }
    }

    @discardableResult
    func remove(_ member: SessionGridMemberKey, from id: String) -> Bool {
        edit("remove", grid: id, member: member) { $0.remove(member, from: id) }
    }

    /// Saves the scale a drag ended on; the document holds it to ``SessionGridMember/scaleRange``.
    @discardableResult
    func setScale(_ scale: Double, of member: SessionGridMemberKey, in id: String) -> Bool {
        edit("scale", grid: id, member: member) { $0.setScale(scale, of: member, in: id) }
    }

    @discardableResult
    func tidy(_ id: String) -> Bool {
        edit("tidy", grid: id) { $0.tidy(id) }
    }

    // MARK: Attention

    /// The strongest attention among the grid's terminals.
    func strongestAttention(in id: String) -> SessionGridAttention.Kind? {
        grid(id)?.members.compactMap { attention[$0.id]?.kind }.max()
    }

    /// Whether the member's outline blinks: a request nobody looked at yet.
    func blinks(_ member: SessionGridMemberKey) -> Bool {
        guard let now = attention[member] else { return false }
        return now.kind.blinks && seen[member] != now
    }

    /// The person looked at the terminal: its request stops blinking until it asks again.
    func markSeen(_ member: SessionGridMemberKey) {
        // A finished turn is read once it is looked at, as in its own tab.
        if attention[member]?.kind == .finished, let services, let tab = services.tab(of: member) {
            logger.info("finished turn read terminal=\(member.terminal.rawValue, privacy: .public)")
            services.notifications.acknowledge(tab)
            return
        }
        guard blinks(member), let now = attention[member] else { return }
        seen[member] = now
        logger.info("attention seen terminal=\(member.terminal.rawValue, privacy: .public) kind=\(String(describing: now.kind), privacy: .public)")
    }

    // MARK: Saving

    /// The store on the home daemon's current connection, or nil offline.
    private func store() -> SessionGridsStore? {
        guard let daemon = services?.daemon, daemon.isLive, let connection = daemon.connection else { return nil }
        let id = ObjectIdentifier(connection)
        if let saved, saved.connection == id { return saved.store }
        let store = SessionGridsStore(connection: connection)
        saved = (id, store)
        return store
    }

    private func load() {
        guard let store = store() else {
            logger.warning("grids load skipped: the home daemon is not connected")
            return
        }
        enqueue("load", store) { try await $0.load() }
    }

    private func edit(_ what: String, grid: String, member: SessionGridMemberKey? = nil,
                      _ change: @escaping @Sendable (inout SessionGridsDocument) -> Void) -> Bool {
        let terminal = member?.terminal.rawValue ?? "-"
        let store = store()
        guard services == nil || (isLoaded && store != nil) else {
            logger.warning("grid \(what, privacy: .public) refused: loaded=\(self.isLoaded, privacy: .public) connected=\(store != nil, privacy: .public) grid=\(grid, privacy: .public)")
            services?.registry.refuse(SessionGridStrings.notReady)
            if store != nil { load() } // the read on connect failed: this one lets the next try work
            return false
        }
        var next = SessionGridsDocument(grids: grids)
        change(&next)
        guard next.grids != grids else {
            logger.info("grid \(what, privacy: .public) skipped: nothing to change grid=\(grid, privacy: .public) terminal=\(terminal, privacy: .public)")
            return false
        }
        grids = next.grids
        logger.info("grid \(what, privacy: .public) grid=\(grid, privacy: .public) terminal=\(terminal, privacy: .public) grids=\(next.grids.count, privacy: .public)")
        if let store { enqueue(what, store) { try await $0.update(change) } }
        return true
    }

    /// Runs `body` after the reads and writes before it. The confirmed grids show once nothing is
    /// queued, so an edit made meanwhile never flickers back and a failed one is undone.
    private func enqueue(_ what: String, _ store: SessionGridsStore,
                         _ body: @escaping @Sendable (SessionGridsStore) async throws -> SessionGridsDocument) {
        let previous = work
        queued += 1
        // task-owner: the save chain (`work`): one read, or one CAS write with bounded retries
        work = Task { [weak self] in
            await previous?.value
            do {
                let document = try await body(store)
                self?.finished(what, .success(document))
            } catch {
                self?.finished(what, .failure(error))
            }
        }
    }

    private func finished(_ what: String, _ result: Result<SessionGridsDocument, any Error>) {
        queued -= 1
        switch result {
        case .success(let document):
            logger.info("grids \(what, privacy: .public) done grids=\(document.grids.count, privacy: .public)")
            confirmed = document.grids
            if !isLoaded { isLoaded = true }
        case .failure(let error):
            logger.error("grids \(what, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            if what != "load" { services?.registry.refuse(SessionGridStrings.notSaved) }
        }
        if queued == 0, isLoaded, grids != confirmed { grids = confirmed }
    }

    private static func cleaned(_ name: String?) -> String? {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    /// "Grid N", with the first number no grid's name has.
    private func defaultName() -> String {
        let taken = Set(grids.map(\.name))
        var number = 1
        while taken.contains(SessionGridStrings.gridName(number)) { number += 1 }
        return SessionGridStrings.gridName(number)
    }
}
