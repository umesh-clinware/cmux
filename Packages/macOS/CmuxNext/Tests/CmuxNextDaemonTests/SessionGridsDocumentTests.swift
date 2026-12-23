import Foundation
import Testing
@testable import CmuxNextDaemon

@Suite struct SessionGridsDocumentTests {
    private let claude = SessionGridsDocument.MemberKey(machine: "local", terminal: "term_claude")
    private let remote = SessionGridsDocument.MemberKey(machine: "ssh-build", terminal: "term_claude")

    private func twoGrids() -> SessionGridsDocument {
        var document = SessionGridsDocument()
        document.addGrid(id: "backend", name: "Backend")
        document.addGrid(id: "reviews", name: "Reviews")
        document.add(claude, to: "backend")
        document.add(claude, to: "reviews")
        return document
    }

    @Test func aDocumentSurvivesTheWire() throws {
        var document = twoGrids()
        document.setScale(1.5, of: claude, in: "backend")
        let wire = try document.jsonValue()
        #expect(wire["grids"]?.arrayValue?.first == .object([
            "id": .string("backend"), "name": .string("Backend"),
            "members": .array([.object(["machine": .string("local"), "terminal": .string("term_claude"), "scale": .number(1.5)])]),
        ]))
        #expect(SessionGridsDocument.persisted(schemaVersion: 1, projection: wire) == document)
    }

    @Test func whatThisBuildCannotReadIsNotADocument() throws {
        let wire = try twoGrids().jsonValue()
        #expect(SessionGridsDocument.persisted(schemaVersion: 2, projection: wire) == nil)
        #expect(SessionGridsDocument.persisted(schemaVersion: 1, projection: .object(["grids": .string("x")])) == nil)
        #expect(SessionGridsDocument.persisted(schemaVersion: 0, projection: .null) == SessionGridsDocument())
    }

    @Test func addingATerminalTwiceChangesNothing() {
        var document = twoGrids()
        document.setScale(2, of: claude, in: "backend")
        let before = document
        document.add(claude, to: "backend")
        document.addGrid(id: "backend", name: "Again")
        #expect(document == before)
    }

    @Test func oneTerminalCanBeInTwoGrids() {
        var document = twoGrids()
        #expect(document.grids.map { $0.members.map(\.id) } == [[claude], [claude]])
        document.remove(claude, from: "backend")
        #expect(document.grids.map { $0.members.map(\.id) } == [[], [claude]])
    }

    @Test func theSameTerminalIDOnTwoMachinesIsTwoMembers() {
        var document = twoGrids()
        document.add(remote, to: "backend")
        #expect(document.grid("backend")?.members.map(\.id) == [claude, remote])
    }

    @Test func removingAGridLeavesTheOthers() {
        var document = twoGrids()
        let reviews = document.grid("reviews")
        document.removeGrid("backend")
        #expect(document.grids == [reviews].compactMap { $0 })
    }

    @Test func aScaleIsHeldToItsRangeAndTidyResetsIt() {
        var document = twoGrids()
        document.setScale(9, of: claude, in: "backend")
        #expect(document.grid("backend")?.members.first?.scale == 3)
        document.setScale(0.1, of: claude, in: "backend")
        #expect(document.grid("backend")?.members.first?.scale == 0.5)
        document.setScale(.nan, of: claude, in: "backend")
        #expect(document.grid("backend")?.members.first?.scale == 0.5)
        document.setScale(2, of: claude, in: "reviews")
        document.tidy("backend")
        #expect(document.grid("backend")?.members.first?.scale == 1)
        #expect(document.grid("reviews")?.members.first?.scale == 2)
    }

    // MARK: The store, over a fake daemon that keeps one projection

    @Test func aRevisionConflictReloadsAndReapplies() async throws {
        let (connection, store) = Self.store(schema: 1, conflicts: 1)
        defer { Task { await connection.close() } }
        try await connection.start()
        #expect(try await store.load().grids.map(\.id) == ["stored"])
        let saved = try await store.update { $0.addGrid(id: "mine", name: "Mine") }
        #expect(saved.grids.map(\.id) == ["stored", "other-1", "mine"])
        #expect(try await store.load() == saved)
    }

    /// A no-op against the empty document of a store that never loaded would answer "no grids".
    @Test func anEditBeforeTheFirstLoadReadsTheStoredGrids() async throws {
        let (connection, store) = Self.store(schema: 1, conflicts: 0)
        defer { Task { await connection.close() } }
        try await connection.start()
        let saved = try await store.update { $0.renameGrid("stored", to: "Renamed") }
        #expect(saved.grids.map(\.name) == ["Renamed"])
    }

    @Test func aConflictOnEveryTryGivesUp() async throws {
        let (connection, store) = Self.store(schema: 1, conflicts: .max)
        defer { Task { await connection.close() } }
        try await connection.start()
        try await store.load()
        await #expect(throws: DaemonError.self) {
            try await store.update { $0.addGrid(id: "mine", name: "Mine") }
        }
        // One write and three retries, each beaten by another save; the reloads kept what others saved.
        #expect(await store.document.grids.map(\.id) == ["stored", "other-1", "other-2", "other-3"])
    }

    /// The daemon answers a subject nobody wrote with schema 0, revision 0 and null.
    @Test func theFirstGridIsSavedWhenNothingIsStored() async throws {
        let (connection, store) = Self.store(schema: 0, conflicts: 0)
        defer { Task { await connection.close() } }
        try await connection.start()
        #expect(try await store.load() == SessionGridsDocument())
        let saved = try await store.update { $0.addGrid(id: "mine", name: "Mine") }
        #expect(saved.grids.map(\.id) == ["mine"])
        #expect(try await store.load() == saved)
    }

    /// The fake daemon takes any write, so only the store keeps grids it cannot read.
    @Test func gridsThisBuildCannotReadShowAsNoneAndAreNotOverwritten() async throws {
        let (connection, store) = Self.store(schema: 2, conflicts: 0)
        defer { Task { await connection.close() } }
        try await connection.start()
        #expect(try await store.load() == SessionGridsDocument())
        await #expect(throws: DaemonError.self) {
            try await store.update { $0.addGrid(id: "mine", name: "Mine") }
        }
        let stored = try await connection.frontendProjection(subject: SessionGridsStore.subject)
        #expect(stored.projection["grids"]?.arrayValue?.map { $0["id"] } == [.string("stored")])
    }

    /// A store on a fake daemon that holds one grid, `stored`, of `schema` (nothing for schema 0). Another app saves a grid just
    /// before each of the first `conflicts` writes.
    private static func store(schema: Int, conflicts: Int) -> (DaemonConnection, SessionGridsStore) {
        let bridge = DaemonBridge.fakePython(["-c", bridgeScript, String(schema), String(conflicts)])
        let endpoint = DaemonEndpoint(socketPath: "/tmp/cmux-session-grids-\(UUID().uuidString).sock", bridge: bridge)
        let connection = DaemonConnection(endpoint: endpoint, configuration: .init(requiredCapabilities: [], terminalEnvironment: nil))
        return (connection, SessionGridsStore(connection: connection))
    }

    private static let bridgeScript = #"""
    import json, sys
    schema, conflicts = int(sys.argv[1]), int(sys.argv[2])
    revision, writes = 1, 0
    projection = {'grids':[{'id':'stored','name':'Stored','members':[]}]}
    if schema == 0:
        revision, projection = 0, None
    print('{"ok":true}', file=sys.stderr, flush=True)
    for line in sys.stdin:
        frame = json.loads(line)
        command = frame.get('cmd')
        reply = {'id':frame.get('id'),'ok':True,'data':{}}
        if command == 'identify':
            reply['data'] = {'app':'cmux-tui','protocol':12,'generation':'session-grids-test','capabilities':[]}
        elif command in ('get-frontend-projection', 'put-frontend-projection'):
            if command == 'put-frontend-projection':
                writes += 1
                if writes <= conflicts:
                    revision += 1
                    projection['grids'].append({'id':f'other-{writes}','name':'Other','members':[]})
                expected = frame['expected_projection_revision']
                if expected == revision:
                    revision, projection, schema = revision + 1, frame['projection'], frame['schema_version']
                else:
                    reply = {'id':frame.get('id'),'ok':False,
                             'error':f'projection revision conflict: expected {expected}, current {revision}'}
            if reply['ok']:
                reply['data'] = {'frontend':'cmux-next','scope':'personal','subject_key':'session-grids',
                                 'schema_version':schema,'projection_revision':revision,'projection':projection}
        print(json.dumps(reply), flush=True)
    """#
}
