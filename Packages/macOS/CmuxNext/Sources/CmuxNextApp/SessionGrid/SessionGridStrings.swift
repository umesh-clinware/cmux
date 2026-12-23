import Foundation

/// The grid view's text (Resources/SessionGrid.xcstrings).
nonisolated enum SessionGridStrings {
    private static func t(_ key: StaticString, _ value: String.LocalizationValue) -> String {
        String(localized: key, defaultValue: value, table: "SessionGrid", bundle: .module.inAppLanguage)
    }

    /// The name of a new grid nobody named.
    static func gridName(_ number: Int) -> String {
        String(format: t("sessionGrid.gridName", "Grid %@"), String(number))
    }

    /// What the terminal wants, for its card, its request row and accessibility.
    static func kind(_ kind: SessionGridAttention.Kind) -> String {
        switch kind {
        case .permission: t("sessionGrid.kind.permission", "Needs permission")
        case .question: t("sessionGrid.kind.question", "Has a question")
        case .plan: t("sessionGrid.kind.plan", "Plan ready to review")
        case .other: t("sessionGrid.kind.other", "Needs attention")
        case .finished: t("sessionGrid.kind.finished", "Finished")
        }
    }

    // An empty grid
    static var emptyTitle: String { t("sessionGrid.empty.title", "No sessions in this grid") }
    static var emptyDetail: String { t("sessionGrid.empty.detail", "Right-click a terminal and choose Add to Grid.") }

    // Cards
    static var sessionEnded: String { t("sessionGrid.card.ended", "Session ended") }
    static var notConnected: String { t("sessionGrid.card.offline", "Not connected") }
    static var removeFromGrid: String { t("sessionGrid.card.remove", "Remove from Grid") }
    static var openLarge: String { t("sessionGrid.card.openLarge", "Open Large") }
    static var backToGrid: String { t("sessionGrid.card.minimize", "Back to Grid") }
    static var goToSession: String { t("sessionGrid.card.goToSession", "Go to Session") }
    static var resizeCard: String { t("sessionGrid.card.resize", "Resize Card") }

    // The request list
    static var requests: String { t("sessionGrid.requests.title", "Requests") }
    static var noRequests: String { t("sessionGrid.requests.empty", "Nothing is waiting for you") }
    static var openRequest: String { t("sessionGrid.requests.open", "Open") }
    static var showRequests: String { t("sessionGrid.requests.show", "Show Requests") }
    static var hideRequests: String { t("sessionGrid.requests.hide", "Hide Requests") }

    // Refusals
    static var requestChanged: String {
        t("sessionGrid.refusal.requestChanged", "This request changed, so no answer was sent. Check it and answer again.")
    }
    static var notReady: String {
        t("sessionGrid.refusal.notReady", "Grids are not available right now. Try again in a moment.")
    }
    static var notSaved: String { t("sessionGrid.refusal.notSaved", "The grid change could not be saved.") }
    static var noSuchGrid: String { t("sessionGrid.refusal.noSuchGrid", "This grid no longer exists.") }
    static var noGridShown: String { t("sessionGrid.refusal.noGridShown", "Open a grid first.") }
    static var onlyTerminals: String { t("sessionGrid.refusal.onlyTerminals", "Only terminals can be added to a grid.") }
    static var alreadyInGrid: String { t("sessionGrid.refusal.alreadyInGrid", "This session is already in the grid.") }
    static var noTerminalInWorkspace: String {
        t("sessionGrid.refusal.noTerminalInWorkspace", "No terminal is selected in this workspace.")
    }
    static var noSplitsOnGrid: String {
        t("sessionGrid.refusal.noSplitsOnGrid", "A grid cannot be split. Go to the session first.")
    }
    static var settingOff: String {
        t("sessionGrid.refusal.settingOff", "Grids are a Labs feature: turn them on in Settings > Advanced > Labs.")
    }
}
