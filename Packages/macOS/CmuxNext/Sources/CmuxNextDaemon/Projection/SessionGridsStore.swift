import Foundation
import os

/// Loads and saves the user's grids (``SessionGridsDocument``) in the home daemon's personal
/// frontend projection, with compare-and-swap like ``SavedHostsStore``. Use only on the home (local) daemon:
/// grids are personal state. The daemon keeps a newer build's grids by refusing a write of an older schema.
public actor SessionGridsStore {
    public static let subject = "session-grids"

    private static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")
    private let connection: DaemonConnection
    private var revision: UInt64 = 0
    private var isLoaded = false
    /// False while this build cannot read what is stored: a write would replace it.
    private var isReadable = true
    public private(set) var document = SessionGridsDocument()

    public init(connection: DaemonConnection) {
        self.connection = connection
    }

    /// Fetches the stored document (empty when none, or when it cannot be read).
    @discardableResult
    public func load() async throws -> SessionGridsDocument {
        let projection = try await connection.frontendProjection(subject: Self.subject)
        revision = projection.projectionRevision
        let stored = SessionGridsDocument.persisted(schemaVersion: projection.schemaVersion, projection: projection.projection)
        if stored == nil {
            Self.logger.warning("stored grids unreadable, read as empty schema=\(projection.schemaVersion, privacy: .public) revision=\(projection.projectionRevision, privacy: .public)")
        }
        isReadable = stored != nil
        document = stored ?? SessionGridsDocument()
        isLoaded = true
        return document
    }

    /// Applies `change` to the latest document and writes it when it changed. A revision conflict
    /// (another app saved first) reloads and reapplies, at most three times. Throws while the stored
    /// document cannot be read, so it is never overwritten.
    @discardableResult
    public func update(_ change: @Sendable (inout SessionGridsDocument) -> Void) async throws -> SessionGridsDocument {
        if !isLoaded { try await load() }
        var attempts = 0
        // wakeup-allow: bounded CAS retry (3 attempts), each reloads the document from the daemon
        while true {
            guard isReadable else {
                Self.logger.warning("grids save refused: the stored grids are unreadable revision=\(self.revision, privacy: .public)")
                throw DaemonError.malformedResponse("unreadable \(Self.subject) projection")
            }
            var next = document
            change(&next)
            if next == document { return next }
            do {
                let stored = try await connection.putFrontendProjection(
                    subject: Self.subject, schemaVersion: SessionGridsDocument.schemaVersion,
                    projection: try next.jsonValue(), expectedRevision: revision)
                revision = stored.projectionRevision
                document = next
                return next
            } catch DaemonError.command(_, let message, _, _, _) where message.contains("revision conflict") && attempts < 3 {
                attempts += 1
                Self.logger.info("grids save conflict, reloading attempt=\(attempts, privacy: .public)")
                try await load()
            }
        }
    }
}
