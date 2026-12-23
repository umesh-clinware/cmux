import Foundation

/// The user's grids of live terminal cards, kept in the home daemon's personal state (frontend
/// projection `session-grids`). A grid only names terminals: deleting one never touches a session.
public struct SessionGridsDocument: Codable, Sendable, Hashable {
    public static let schemaVersion: UInt32 = 1

    /// One terminal, by ids that survive a restore and a daemon restart.
    public struct MemberKey: Sendable, Hashable {
        /// The app's machine id (`local`, `ssh-…`, `server-…`), as the home daemon's app sees it.
        public let machine: String
        /// The terminal's public id (`term_…`).
        public let terminal: ResourceID

        public init(machine: String, terminal: ResourceID) {
            self.machine = machine
            self.terminal = terminal
        }
    }

    public struct Member: Codable, Sendable, Hashable, Identifiable {
        public static let scaleRange: ClosedRange<Double> = 0.5...3

        public let machine: String
        public let terminal: ResourceID
        /// The card's size against its slot; 1 fills it.
        public fileprivate(set) var scale: Double

        public var id: MemberKey { MemberKey(machine: machine, terminal: terminal) }

        fileprivate init(_ key: MemberKey) {
            machine = key.machine
            terminal = key.terminal
            scale = 1
        }
    }

    public struct Grid: Codable, Sendable, Hashable, Identifiable {
        public let id: String
        public fileprivate(set) var name: String
        public fileprivate(set) var members: [Member]
    }

    public private(set) var grids: [Grid]

    public init(grids: [Grid] = []) {
        self.grids = grids
    }

    public func grid(_ id: String) -> Grid? {
        grids.first { $0.id == id }
    }

    /// Appends an empty grid; a grid that has `id` already stays as it is (a write tried again).
    public mutating func addGrid(id: String, name: String) {
        guard grid(id) == nil else { return }
        grids.append(Grid(id: id, name: name, members: []))
    }

    public mutating func renameGrid(_ id: String, to name: String) {
        grids.modifyFirst(where: { $0.id == id }) { $0.name = name }
    }

    public mutating func removeGrid(_ id: String) {
        grids.removeAll { $0.id == id }
    }

    /// Appends the terminal's card; a terminal is in a grid at most once.
    public mutating func add(_ member: MemberKey, to gridID: String) {
        grids.modifyFirst(where: { $0.id == gridID }) { grid in
            guard !grid.members.contains(where: { $0.id == member }) else { return }
            grid.members.append(Member(member))
        }
    }

    public mutating func remove(_ member: MemberKey, from gridID: String) {
        grids.modifyFirst(where: { $0.id == gridID }) { $0.members.removeAll { $0.id == member } }
    }

    /// Sets one card's scale, held to ``Member/scaleRange``.
    public mutating func setScale(_ scale: Double, of member: MemberKey, in gridID: String) {
        guard scale.isFinite else { return }
        let held = min(max(scale, Member.scaleRange.lowerBound), Member.scaleRange.upperBound)
        grids.modifyFirst(where: { $0.id == gridID }) { grid in
            grid.members.modifyFirst(where: { $0.id == member }) { $0.scale = held }
        }
    }

    /// Every card of the grid back to scale 1.
    public mutating func tidy(_ gridID: String) {
        grids.modifyFirst(where: { $0.id == gridID }) { grid in
            for index in grid.members.indices { grid.members[index].scale = 1 }
        }
    }

    func jsonValue() throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(self))
    }

    /// The stored document, empty when nothing is stored; nil when this build cannot read what is.
    static func persisted(schemaVersion: UInt32, projection: JSONValue) -> SessionGridsDocument? {
        if projection == .null { return SessionGridsDocument() }
        guard schemaVersion == Self.schemaVersion else { return nil }
        return try? JSONDecoder().decode(SessionGridsDocument.self, from: JSONEncoder().encode(projection))
    }
}
