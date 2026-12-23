import AppKit
import CmuxNextActions
@testable import CmuxNextApp
@testable import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextDesign
import CmuxNextFocus
@testable import CmuxNextSettings
import CmuxNextTestSupport
import Foundation
import Testing

/// The `grid.*` actions on grids kept in memory and a tree of three workspaces: `mixed` (one pane: a terminal,
/// a browser page and a second terminal), `split` (two panes, the second one focused last) and `pages` (a browser page).
@MainActor @Suite(.serialized, .closesItsWindows) struct SessionGridHandlersTests {
    @MainActor final class Fixture {
        static let mixed = WorkspaceKey.generate(), split = WorkspaceKey.generate(), pages = WorkspaceKey.generate()
        let services: AppServices
        let grids = SessionGridsService(services: nil)
        private let config = FileManager.default.temporaryDirectory.appending(path: "cmux-session-grid-\(UUID().uuidString).json")
        var registry: ActionRegistry { services.registry }

        init(setting: Bool? = true) async throws {
            _ = NSApplication.shared
            services = AppServices(environment: AppEnvironment.current([:]))
            services.windows.ordersWindowsIn = false
            try Data((setting.map { #"{"labs":{"sessionGrid":\#($0)}}"# } ?? "{}").utf8).write(to: config)
            let settings = SettingsController(writer: TestSettingsWriter(), registry: services.registry, design: DesignSettings(), fileURL: config,
                                              managedReader: FixedManagedPreferenceReader(ManagedPreferences()), managedWatchFiles: [])
            services.settings = settings
            await settings.reload()
            // Seeded, so the tests do not need the catalog build that has these rows.
            registry.seed(SessionGridHandlers.actions.map { ActionDescriptor(id: $0, title: $0.rawValue, category: .window) })
            SessionGridHandlers.bind(into: registry, context: AppActionContext(services: services), grids: { [grids] in grids })
            let shell = Self.pane(1, [TabSnapshot(surface: 1, tabResourceID: "tab_1", terminalResourceID: "term_1"),
                                      TabSnapshot(surface: 2, tabResourceID: "tab_page", kind: .browser, url: "https://example.com"),
                                      TabSnapshot(surface: 3, tabResourceID: "tab_3", terminalResourceID: "term_3")])
            let last = Self.pane(5, focusedAt: 9, [TabSnapshot(surface: 5, tabResourceID: "tab_5", terminalResourceID: "term_5")])
            let page = Self.pane(6, [TabSnapshot(surface: 6, tabResourceID: "tab_6", kind: .browser, url: "https://example.com")])
            services.daemon.store.apply(snapshot: DaemonTree(workspaces: [
                Self.workspace(1, Self.mixed, [shell]),
                Self.workspace(2, Self.split, [Self.pane(4, [TabSnapshot(surface: 4, tabResourceID: "tab_4", terminalResourceID: "term_4")]), last]),
                Self.workspace(3, Self.pages, [page]),
            ]))
        }

        deinit { try? FileManager.default.removeItem(at: config) }

        static func pane(_ id: UInt64, focusedAt: UInt64 = 1, _ tabs: [TabSnapshot]) -> PaneSnapshot {
            PaneSnapshot(id: PaneID(rawValue: id), focusedAt: focusedAt, tabs: tabs)
        }

        /// One screen per pane: each pane is then its screen's only leaf.
        static func workspace(_ id: UInt64, _ key: WorkspaceKey, _ panes: [PaneSnapshot]) -> WorkspaceSnapshot {
            WorkspaceSnapshot(id: WorkspaceHandle(rawValue: id), key: key, name: "w\(id)",
                              screens: panes.map { ScreenSnapshot(id: ScreenID(rawValue: $0.id.rawValue), layout: .leaf($0.id), panes: [$0]) })
        }

        /// The reason `id` was refused with, or nil when it ran.
        func run(_ id: ActionID, on target: ActionTargetRef? = nil, _ arguments: [String: ActionValue] = [:]) -> String? {
            registry.capturingRefusal { registry.perform(id, invocation: ActionInvocation(target: target, arguments: arguments, origin: .user)) }
        }

        func members(_ grid: String) -> [String]? { grids.grid(grid)?.members.map { $0.id.terminal.rawValue } }
        func grid(_ members: String...) throws -> String {
            try #require(grids.create(name: "Backend", members: members.map(Fixture.key)))
        }
        static func key(_ terminal: String) -> SessionGridMemberKey { SessionGridMemberKey(machine: "local", terminal: ResourceID(rawValue: terminal)) }
    }

    private static func tab(_ id: String) -> ActionTargetRef { ActionTargetRef(kind: .tab, id: id) }
    private static func workspace(_ key: WorkspaceKey) -> ActionTargetRef { ActionTargetRef(kind: .workspace, id: key.rawValue) }

    // MARK: The setting

    @Test(arguments: [nil, false, true] as [Bool?])
    func theSettingTurnsEveryActionOnAndOff(_ setting: Bool?) async throws {
        let app = try await Fixture(setting: setting)
        for id in SessionGridHandlers.actions {
            #expect(app.registry.unavailableReason(for: id) == (setting == true ? nil : SessionGridStrings.settingOff), "\(id) with \(String(describing: setting))")
        }
        guard setting != true else { return }
        _ = app.run("grid.new", ["name": .string("Backend")])
        #expect(app.grids.grids.isEmpty, "a grid was made while grids are off")
    }

    // MARK: The choices

    /// Nil would drop the whole submenu, and New Grid… with it.
    @Test func withNoGridsTheChoicesAreEmptyNotNil() async throws {
        let app = try await Fixture()
        #expect(app.registry.menuChoices?(ActionSuggestions.sessionGrids) == [ActionEnumCase]())
        let first = try app.grid(), second = try #require(app.grids.create(name: "Infra"))
        #expect(app.registry.menuChoices?(ActionSuggestions.sessionGrids)?.map(\.value) == [first, second])
        #expect(app.registry.argumentSuggestions?(ActionSuggestions.sessionGrids).map(\.title) == ["Backend", "Infra"])
    }

    @Test func otherSourcesKeepTheirAnswers() async throws {
        let app = try await Fixture()
        let registry = ActionRegistry(catalog: [])
        registry.argumentSuggestions = { [ActionEnumCase(value: $0, title: $0)] }
        registry.menuChoices = { $0 == "known" ? [] : nil }
        SessionGridHandlers.bind(into: registry, context: AppActionContext(services: app.services), grids: { [grids = app.grids] in grids })
        #expect(registry.argumentSuggestions?("other").map(\.value) == ["other"])
        #expect(registry.menuChoices?("known") == [ActionEnumCase]())
        #expect(registry.menuChoices?("other") == nil)
    }

    // MARK: Members

    @Test func aNewGridHoldsTheTargetedTerminal() async throws {
        let app = try await Fixture()
        #expect(app.run("grid.new", on: Self.tab("tab_3"), ["name": .string("Backend")]) == nil)
        #expect(app.run("grid.new", ["name": .string("Later")]) == nil)
        #expect(app.grids.grids.map(\.name) == ["Backend", "Later"])
        #expect(app.grids.grids.map { $0.members.map(\.id) } == [[Fixture.key("term_3")], []])
    }

    @Test func oneTerminalJoinsTwoGridsButEachOnce() async throws {
        let app = try await Fixture()
        let first = try app.grid(), second = try app.grid()
        #expect(app.run("grid.add", on: Self.tab("tab_1"), ["grid": .string(first)]) == nil)
        #expect(app.run("grid.add", on: Self.tab("tab_1"), ["grid": .string(second)]) == nil)
        #expect(app.run("grid.add", on: Self.tab("tab_1"), ["grid": .string(first)]) == SessionGridStrings.alreadyInGrid)
        #expect(app.members(first) == ["term_1"] && app.members(second) == ["term_1"])
    }

    @Test func onlyTerminalsJoin() async throws {
        let app = try await Fixture()
        let grid = try app.grid()
        #expect(app.run("grid.add", on: Self.tab("tab_page"), ["grid": .string(grid)]) == SessionGridStrings.onlyTerminals)
        #expect(app.run("grid.new", on: Self.tab("tab_page"), ["name": .string("Pages")]) == SessionGridStrings.onlyTerminals)
        #expect(app.members(grid) == [] && app.grids.grids.count == 1)
        #expect(app.run("grid.add", ["grid": .string(grid), "tabs": .string("tab_1,tab_page,tab_3")]) == nil)
        #expect(app.members(grid) == ["term_1", "term_3"], "the terminals of a mixed selection did not join")
    }

    @Test func aWorkspaceAddsItsFocusedTerminal() async throws {
        let app = try await Fixture()
        let grid = try app.grid()
        #expect(app.run("grid.add", on: Self.workspace(Fixture.split), ["grid": .string(grid)]) == nil)
        #expect(app.members(grid) == ["term_5"], "not the terminal of the pane focused last")
        #expect(app.run("grid.add", on: Self.workspace(Fixture.pages), ["grid": .string(grid)]) == SessionGridStrings.noTerminalInWorkspace)
        #expect(app.run("grid.remove", on: Self.workspace(Fixture.split), ["grid": .string(grid)]) == nil)
        #expect(app.members(grid) == [])
    }

    @Test func anIncognitoTerminalStaysOut() async throws {
        let app = try await Fixture()
        let grid = try app.grid()
        try #require(app.services.workspace(id: Fixture.mixed.rawValue)).applyState(ephemeral: true, status: nil, screenGroups: nil)
        #expect(app.run("grid.add", on: Self.tab("tab_1"), ["grid": .string(grid)]) == RefusalStrings.incognitoMismatch)
        #expect(app.run("grid.add", on: Self.workspace(Fixture.mixed), ["grid": .string(grid)]) == RefusalStrings.incognitoMismatch)
        #expect(app.members(grid) == [])
    }

    @Test func removeTakesOnlyTheNamedTerminal() async throws {
        let app = try await Fixture()
        let grid = try app.grid("term_1", "term_3"), other = try app.grid("term_1")
        #expect(app.run("grid.remove", on: Self.tab("tab_1"), ["grid": .string(grid)]) == nil)
        #expect(app.members(grid) == ["term_3"] && app.members(other) == ["term_1"])
    }

    // MARK: Grids

    @Test func renameAndDeleteActOnTheNamedGrid() async throws {
        let app = try await Fixture()
        let grid = try app.grid("term_1"), other = try app.grid("term_1")
        #expect(app.run("grid.rename", ["grid": .string(grid), "name": .string("  ")]) == RefusalStrings.nameArgumentRequired)
        #expect(app.run("grid.rename", ["grid": .string(grid), "name": .string("Release")]) == nil)
        #expect(app.grids.grids.map(\.name) == ["Release", "Backend"])
        #expect(app.run("grid.delete", ["grid": .string(grid)]) == nil)
        #expect(app.grids.grids.map(\.id) == [other])
    }

    @Test func tidyPutsEveryCardBackToFullSize() async throws {
        let app = try await Fixture()
        let grid = try app.grid("term_1", "term_3")
        app.grids.setScale(0.5, of: Fixture.key("term_1"), in: grid)
        #expect(app.grids.grid(grid)?.members.map(\.scale) == [0.5, 1])
        #expect(app.run("grid.tidy", ["grid": .string(grid)]) == nil)
        #expect(app.grids.grid(grid)?.members.map(\.scale) == [1, 1])
    }

    @Test(arguments: ["grid.add", "grid.remove", "grid.show", "grid.rename", "grid.delete", "grid.tidy"] as [ActionID])
    func aGridThatIsGoneIsRefused(_ id: ActionID) async throws {
        let app = try await Fixture()
        #expect(app.run(id, ["grid": .string("grid_gone"), "name": .string("x")]) == SessionGridStrings.noSuchGrid)
    }

    @Test func withNoGridShownTidyAndToggleAskForOne() async throws {
        let app = try await Fixture()
        _ = try app.grid("term_1")
        #expect(app.run("grid.tidy") == SessionGridStrings.noGridShown)
        #expect(app.run("grid.toggleCard") == SessionGridStrings.noGridShown)
        #expect(app.run("grid.delete") == SessionGridStrings.noGridShown, "a delete that names no grid took one")
        #expect(app.grids.grids.count == 1)
    }

    // MARK: The page

    /// A grid page over plain pictures in a real window.
    private static func shownPage(_ app: Fixture, _ members: String...) throws -> (window: WindowController, view: SessionGridView) {
        let gridID = try #require(app.grids.create(name: "Backend", members: members.map(Fixture.key)))
        let content = SessionGridPageProvider.Content(title: { _, _ in "Backend" }, makeView: { [grids = app.grids] gridID, _, _ in
            SessionGridView(gridID: gridID, grids: grids, source: SessionGridSource(
                info: { SessionGridCardInfo(title: $0.terminal.rawValue, state: .live) },
                makeContent: { _ in SessionGridViewTests.Picture() }, goToSession: { _ in }))
        })
        app.services.pages.register(SessionGridPageProvider(gridID: gridID, content: content, services: app.services))
        let window = try #require(app.services.windows.openWindow(workspaces: ["grid-page"]))
        try #require(TopPages.show(.page(SessionGridPageProvider.pageID(gridID)), services: app.services, in: window.state) != nil)
        return (window, try #require(SessionGridHandlers.shownGrid(in: window)))
    }

    private static func closeWindows(_ app: Fixture) {
        for controller in app.services.windows.controllers { controller.window?.close() }
        AppHarnessWindows.closeThoseThisTestOpened()
    }

    @Test func aPageHoldsItsRequestListAndNoneIsMadeWhileGridsAreOff() async throws {
        let on = try await Fixture(), grid = try on.grid()
        #expect(SessionGridPageContent.page(grid, grids: on.grids, services: on.services).requestList is SessionGridRequestListView)
        let off = try await Fixture(setting: false)
        #expect(!(SessionGridPageContent.content.makeView("grid_1", nil, off.services) is SessionGridView))
        #expect(SessionGridPageContent.content.title("grid_1", off.services) == "")
    }

    @Test func aCardStaysLiveWhileItsTerminalIsKnown() {
        let tab = TabModel(TabSnapshot(surface: 1, terminalResourceID: "term_1")), dead = TabModel(TabSnapshot(surface: 2, dead: true))
        #expect(SessionGridPageContent.state(of: tab, isTreeCurrent: true) == .live)
        #expect(SessionGridPageContent.state(of: tab, isTreeCurrent: false) == .live, "a lost link closed the card")
        #expect(SessionGridPageContent.state(of: dead, isTreeCurrent: true) == .ended)
        #expect(SessionGridPageContent.state(of: nil, isTreeCurrent: true) == .ended)
        #expect(SessionGridPageContent.state(of: nil, isTreeCurrent: false) == .offline)
    }

    @Test func turningGridsOffLeavesAndClosesTheirPages() async throws {
        let app = try await Fixture()
        defer { Self.closeWindows(app) }
        let (window, view) = try Self.shownPage(app, "term_1")
        #expect(view.window != nil)
        SessionGridPageContent.closePages(app.services)
        #expect(window.state.page == nil && window.topPages.views.isEmpty)
        #expect(view.window == nil, "a card still in a window keeps its attach")
    }

    // MARK: Keys on a grid page

    @Test func aGridRefusesSplitsAndZoomOpensTheCard() throws {
        let page = try SessionGridViewTests.Page()
        defer { page.window.closeAfterTest() }
        for id in SessionGridHandlers.splitActions {
            guard case .disabled(let reason)? = SessionGridHandlers.splitRoute(for: id, origin: .user, shown: page.view) else {
                Issue.record("\(id) was not refused on a grid")
                continue
            }
            #expect(reason == SessionGridStrings.noSplitsOnGrid)
        }
        guard case .run(let toggle)? = SessionGridHandlers.splitRoute(for: "toggleSplitZoom", origin: .user, shown: page.view) else {
            Issue.record("split zoom was not the grid's")
            return
        }
        toggle()
        #expect(page.view.enlarged == page.members[0])
        toggle()
        #expect(page.view.enlarged == nil)
    }

    @Test func otherActionsRunsAndPagesKeepTheirSplits() throws {
        let page = try SessionGridViewTests.Page()
        defer { page.window.closeAfterTest() }
        #expect(SessionGridHandlers.splitRoute(for: "newTab.default", origin: .user, shown: page.view) == nil)
        #expect(SessionGridHandlers.splitRoute(for: "splitRight", origin: .cli, shown: page.view) == nil)
        #expect(SessionGridHandlers.splitRoute(for: "splitRight", origin: .user, shown: nil) == nil)
        #expect(SessionGridHandlers.splitRoute(for: "toggleSplitZoom", origin: .user, shown: nil) == nil)
    }

    @Test(arguments: [.terminal(pane: "p", tab: "t"), .browserPage(pane: "p", tab: "t")] as [FocusState.Resolved])
    func aHiddenSurfaceGetsNoKeysOnAGrid(_ hidden: FocusState.Resolved) {
        var focus = FocusState()
        focus.resolved = hidden
        focus.context = FocusState.Context(terminal: true, browser: true)
        let context = KeyRouter.keyContext(for: focus, appContext: [], facts: KeyFacts(topPage: SessionGridKeys.topPage))
        #expect(context.bits.isDisjoint(with: [.terminalFocused, .browserFocused]))
        #expect(context[KeyContext.surfaceKind] == .string("grid") && context[KeyContext.topPage] == .string("grid"))
    }

    /// A click on the grid's sidebar row leaves the model on the sidebar, whose list takes Ctrl-N/P/J/K.
    @Test func aCardWithTheKeyboardIsATerminalAndNoList() {
        var focus = FocusState()
        focus.resolved = .sidebar
        let sidebar = KeyRouter.keyContext(for: focus, appContext: [], facts: KeyFacts(topPage: SessionGridKeys.topPage))
        #expect(sidebar[KeyContext.listFocus] == .bool(true))
        let card = KeyRouter.keyContext(for: focus, appContext: [], facts: KeyFacts(topPage: SessionGridKeys.topPage, typingOutsideFocusedTerminal: true))
        #expect(card[KeyContext.listFocus] == nil && !card.bits.contains(.terminalFocused))
        #expect(card[KeyContext.surfaceKind] == .string("terminal") && card[KeyContext.focus] == .string("content"))
    }

    @Test func theRouterSeesAnEnlargedCardsKeyboard() async throws {
        let app = try await Fixture()
        defer { Self.closeWindows(app) }
        let (window, view) = try Self.shownPage(app, "term_1")
        let shell = try #require(window.window), router = app.services.keyRouter
        #expect(router.facts(in: shell, controller: window).topPage == SessionGridKeys.topPage)
        #expect(!router.facts(in: shell, controller: window).typingOutsideFocusedTerminal)
        #expect(view.enlarge(Fixture.key("term_1")))
        #expect(router.facts(in: shell, controller: window).typingOutsideFocusedTerminal)
    }
}
