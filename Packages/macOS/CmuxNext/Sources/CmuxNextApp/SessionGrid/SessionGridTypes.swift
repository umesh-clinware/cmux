import CmuxNextDaemon
import CmuxNextDesign

typealias SessionGrid = SessionGridsDocument.Grid
typealias SessionGridMember = SessionGridsDocument.Member
typealias SessionGridMemberKey = SessionGridsDocument.MemberKey

/// Why a terminal wants the person. `sinceMs` and `kind` tell one request from the next, so a value
/// the person has looked at stays seen until the terminal asks again.
nonisolated struct SessionGridAttention: Hashable, Sendable {
    /// Weakest first: a grid shows its strongest.
    enum Kind: Int, Comparable, Sendable {
        /// A finished turn nobody read.
        case finished
        /// An error, or a daemon that does not say what it waits for.
        case other
        case plan
        case question
        case permission

        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        var color: GroupColor {
            switch self {
            case .finished: .green
            case .other: .grey
            case .plan: .purple
            case .question: .orange
            case .permission: .red
            }
        }

        /// Whether it blinks until looked at; the others are steady.
        var blinks: Bool { self >= .plan }
    }

    let kind: Kind
    /// When the terminal entered this state (Unix ms); nil from a daemon that does not say.
    let sinceMs: UInt64?
}
