import AppKit
import CmuxNextActions
import CmuxNextBridge
import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextFocus
import CmuxNextSettings
import os

/// The `grid.*` actions, and the live grid list that Add to Grid ▸ and the palette offer. `labs.sessionGrid`
/// (off by default) takes all of them, and the grids' sidebar rows with them, off every surface.
enum SessionGridHandlers {
    static let actions: Set<ActionID> = ["grid.new", "grid.add", "grid.remove", "grid.show", "grid.rename", "grid.delete", "grid.tidy", "grid.toggleCard"]
    private static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    /// `grids` is read when an action runs, so binding never makes the service; a test gives its own.
    static func bind(into registry: ActionRegistry, context ctx: AppActionContext, grids: (@MainActor () -> SessionGridsService)? = nil) {
        let services = ctx.services
        let grids = grids ?? { [services] in services.sessionGrids }
        registry.addSettingOffReason(actions) { [weak services] in
            services?.settings?.snapshot.showsSessionGrids == true ? nil : SessionGridStrings.settingOff
        }
        supplyChoices(registry, grids)

        registry.bindEffect("grid.new", effect: { invocation in
            // With no target it is an empty grid: only a tab or workspace the run names goes in.
            var members: [SessionGridMemberKey] = []
            if invocation.target != nil || invocation["tabs"] != nil {
                guard let named = terminals("grid.new", invocation, ctx) else { return .done }
                members = named
            }
            guard let id = grids().create(name: invocation["name"]?.stringValue, members: members) else { return .done }
            logger.info("grid.new done grid=\(id, privacy: .public) terminals=\(members.count, privacy: .public)")
            return .done
        })
        bindMembership(registry, ctx, grids)
        bindGrid("grid.show", registry, ctx, grids) { _, grid, _ in
            guard TopPages.show(.page(SessionGridPageProvider.pageID(grid.id)), services: services) != nil else {
                return refused("grid.show", SessionGridStrings.notReady, "the page did not show", grid: grid.id)
            }
            logger.info("grid.show done grid=\(grid.id, privacy: .public)")
            return .done
        }
        bindGrid("grid.rename", registry, ctx, grids) { invocation, grid, service in
            guard let name = invocation["name"]?.stringValue, name.contains(where: { !$0.isWhitespace }) else {
                return refused("grid.rename", RefusalStrings.nameArgumentRequired, "no name", grid: grid.id)
            }
            service.rename(grid.id, to: name)
            return .done
        }
        bindGrid("grid.delete", registry, ctx, grids) { _, grid, service in
            guard service.delete(grid.id) else { return .done }
            let page = TopPageRoute.page(SessionGridPageProvider.pageID(grid.id))
            for window in services.windows.controllers {
                if window.shownTopPage == page { window.leaveTopPage() }
                window.topPages.close(page)
            }
            return .done
        }
        bindGrid("grid.tidy", registry, ctx, grids) { _, grid, service in
            service.tidy(grid.id)
            return .done
        }
        registry.bindEffect("grid.toggleCard", effect: { _ in
            guard let page = shownGrid(in: services.windows.active) else { return refused("grid.toggleCard", SessionGridStrings.noGridShown, "no grid shown") }
            page.toggleCard()
            return .done
        })
    }

    private static func bindMembership(_ registry: ActionRegistry, _ ctx: AppActionContext, _ grids: @escaping @MainActor () -> SessionGridsService) {
        bindGrid("grid.add", registry, ctx, grids) { invocation, grid, service in
            guard let named = terminals("grid.add", invocation, ctx) else { return .done }
            let new = named.filter { member in !grid.members.contains { $0.id == member } }
            guard !new.isEmpty else { return refused("grid.add", SessionGridStrings.alreadyInGrid, "already in the grid", grid: grid.id) }
            // False: the service refused it, and would refuse the rest.
            for member in new { guard service.add(member, to: grid.id) else { return .done } }
            logger.info("grid.add done grid=\(grid.id, privacy: .public) added=\(new.count, privacy: .public) of=\(named.count, privacy: .public)")
            return .done
        }
        bindGrid("grid.remove", registry, ctx, grids) { invocation, grid, service in
            guard let named = terminals("grid.remove", invocation, ctx) else { return .done }
            let held = named.filter { member in grid.members.contains { $0.id == member } }
            for member in held { guard service.remove(member, from: grid.id) else { return .done } }
            logger.info("grid.remove done grid=\(grid.id, privacy: .public) removed=\(held.count, privacy: .public) of=\(named.count, privacy: .public)")
            return .done
        }
    }

    /// Binds an action on the grid its `grid` argument names (Tidy Grid: else the shown one).
    private static func bindGrid(_ id: ActionID, _ registry: ActionRegistry, _ ctx: AppActionContext, _ grids: @escaping @MainActor () -> SessionGridsService,
                                 _ effect: @escaping @MainActor (ActionInvocation, SessionGrid, SessionGridsService) -> ActionEffect) {
        registry.bindEffect(id, effect: { invocation in
            guard let gridID = invocation["grid"]?.stringValue ?? (id == "grid.tidy" ? SessionGridSidebarItems.gridID(on: ctx.services.windows.active?.shownTopPage) : nil) else {
                return refused(id, SessionGridStrings.noGridShown, "no grid named")
            }
            let service = grids()
            guard let grid = service.grid(gridID) else {
                return service.isLoaded ? refused(id, SessionGridStrings.noSuchGrid, "no such grid", grid: gridID)
                    : refused(id, SessionGridStrings.notReady, "the grids are not read yet", grid: gridID)
            }
            return effect(invocation, grid, service)
        })
    }

    /// An empty list, never nil, with no grids: Add to Grid ▸ then still holds New Grid….
    private static func supplyChoices(_ registry: ActionRegistry, _ grids: @escaping @MainActor () -> SessionGridsService) {
        let choices: @MainActor () -> [ActionEnumCase] = { grids().grids.map { ActionEnumCase(value: $0.id, title: $0.name) } }
        let suggestions = registry.argumentSuggestions
        registry.argumentSuggestions = { $0 == ActionSuggestions.sessionGrids ? choices() : suggestions?($0) ?? [] }
        let menuChoices = registry.menuChoices
        registry.menuChoices = { $0 == ActionSuggestions.sessionGrids ? choices() : menuChoices?($0) }
    }

    /// The grid page `window` shows: its content is the ``SessionGridView`` itself.
    static func shownGrid(in window: WindowController?) -> SessionGridView? {
        guard let window, let route = window.shownTopPage else { return nil }
        return (window.topPages.views[route] as? InternalPageView)?.content as? SessionGridView
    }

    private static func refused(_ action: ActionID, _ reason: String, _ why: String, grid: String = "-") -> ActionEffect {
        logger.notice("\(action.rawValue, privacy: .public) refused: \(why, privacy: .public) grid=\(grid, privacy: .public)")
        return .refused(reason)
    }

    // MARK: Split shortcuts

    /// The actions of Ghostty's split keybinds (``TerminalHostActionRoute``), without split zoom.
    static let splitActions: Set<ActionID> = [
        "splitRight", "splitDown", "splitLeft", "splitUp", "equalizeSplits",
        "focusLeft", "focusRight", "focusUp", "focusDown", "focusPreviousPane", "focusNextPane",
        "resizePaneLeft", "resizePaneRight", "resizePaneUp", "resizePaneDown",
    ]

    /// Puts ``splitRoute(for:origin:shown:)`` behind the registry's key window hook, after the one there now.
    static func routeSplits(_ services: AppServices) {
        let earlier = services.registry.keyWindowRoute
        services.registry.keyWindowRoute = { [weak services] id, invocation in
            earlier?(id, invocation) ?? splitRoute(for: id, origin: invocation.origin, shown: shownGrid(in: services?.windows.active))
        }
    }

    /// On a grid page a card is another workspace's terminal, so a person's split would change what they cannot see:
    /// it is refused, and split zoom opens or closes the large card. Menu validation asks this too, so it logs nothing.
    static func splitRoute(for id: ActionID, origin: ActionOrigin, shown: @autoclosure () -> SessionGridView?) -> KeyWindowRoute? {
        let isZoom = id == "toggleSplitZoom"
        guard origin == .user, isZoom || splitActions.contains(id), let page = shown() else { return nil }
        guard isZoom else { return .disabled(reason: SessionGridStrings.noSplitsOnGrid) }
        return .run { [weak page] in
            logger.info("toggleSplitZoom toggles the grid's card grid=\(page?.gridID ?? "-", privacy: .public)")
            page?.toggleCard()
        }
    }

    // MARK: The terminals of a run

    /// The terminals of the run's tabs, or of its workspace's focused tab; other tabs among them are skipped. Nil once refused.
    private static func terminals(_ action: ActionID, _ invocation: ActionInvocation, _ ctx: AppActionContext) -> [SessionGridMemberKey]? {
        let found: (tabs: [TabModel], pane: PaneModel), none: String
        if invocation.target?.kind == .workspace, invocation["tabs"] == nil {
            none = SessionGridStrings.noTerminalInWorkspace
            guard let workspace = ctx.scope(invocation).workspace else {
                logger.notice("\(action.rawValue, privacy: .public) refused: no such workspace")
                return nil
            }
            guard let focused = focusedTab(in: workspace, ctx.services) else {
                logger.notice("\(action.rawValue, privacy: .public) refused: the workspace has no tab workspace=\(workspace.id, privacy: .public)")
                return ctx.refuse(none)
            }
            found = ([focused.tab], focused.pane)
        } else {
            none = SessionGridStrings.onlyTerminals
            guard let acting = ctx.actionTabs(invocation) else {
                logger.notice("\(action.rawValue, privacy: .public) refused: no tab to act on")
                return nil
            }
            found = acting
        }
        let daemon = ctx.services.daemon(for: found.pane)
        if let workspace = daemon.store.workspace(containing: found.pane.handle), ctx.services.windows.isIncognito(workspace: workspace) {
            logger.notice("\(action.rawValue, privacy: .public) refused: an incognito workspace")
            return ctx.refuse(RefusalStrings.incognitoMismatch)
        }
        let members = found.tabs.compactMap { tab in
            tab.kind == .pty ? tab.terminalResourceID.map { SessionGridMemberKey(machine: daemon.machineID, terminal: $0) } : nil
        }
        if members.count < found.tabs.count {
            logger.info("\(action.rawValue, privacy: .public) skipped tabs that are no terminal count=\(found.tabs.count - members.count, privacy: .public)")
        }
        guard !members.isEmpty else {
            logger.notice("\(action.rawValue, privacy: .public) refused: no terminal among its tabs")
            return ctx.refuse(none)
        }
        var seen: Set<SessionGridMemberKey> = []
        return members.filter { seen.insert($0).inserted } // two tabs can show one terminal
    }

    /// The tab `workspace` shows in its focused pane: as the person's window remembers it, else as the daemon does.
    private static func focusedTab(in workspace: WorkspaceModel, _ services: AppServices) -> (tab: TabModel, pane: PaneModel)? {
        let panes = workspace.screens.flatMap(\.panes)
        let selections = services.windows.controllersActingFirst.map { $0.state.selection }
        let remembered = selections.compactMap { selection in
            selection.focusedPane(in: workspace.id).flatMap { id in panes.first { $0.id == id } }
        }.first
        guard let pane = remembered ?? panes.max(by: { $0.focusedAt < $1.focusedAt }) else { return nil }
        let selected = selections.compactMap { selection in
            selection.selection(in: pane.id).flatMap { id in pane.tabs.first { $0.id == id } }
        }.first
        let byDaemon = pane.tabs.indices.contains(pane.defaultTabIndex) ? pane.tabs[pane.defaultTabIndex] : pane.tabs.first
        return (selected ?? byDaemon).map { ($0, pane) }
    }
}

/// The keys on a grid page. The page parks the workspace, but the focus model still names that workspace's surface
/// and never a card, so its bits would run a card's keys (Copy, Paste, a browser's) on the hidden surface.
enum SessionGridKeys {
    /// The page's `topPage`, and its `surfaceKind` while no card has the keyboard.
    nonisolated static let topPage = "grid"

    static func topPageName(_ route: TopPageRoute?) -> String? {
        SessionGridSidebarItems.gridID(on: route) == nil ? nil : topPage
    }

    /// Whether the enlarged card has the keyboard in `window`, the key window; nil when no grid shows.
    static func cardHasKeyboard(_ window: NSWindow, in controller: WindowController) -> Bool? {
        guard let grid = SessionGridHandlers.shownGrid(in: controller) else { return nil }
        return window === controller.window && grid.enlarged.flatMap(grid.card)?.holdsKeyboard == true
    }

    /// The card is the terminal outside the one the model names.
    nonisolated static func cardHasKeys(_ facts: KeyFacts) -> Bool {
        facts.topPage == topPage && facts.typingOutsideFocusedTerminal
    }

    /// The focus a key's context is read from: on a grid neither a hidden surface nor, while a card has the keys, anything else.
    nonisolated static func focus(_ focus: FocusState, facts: KeyFacts) -> FocusState {
        cardHasKeys(facts) || (facts.topPage == topPage && focus.resolved.pane != nil) ? FocusState() : focus
    }
}
