import CmuxNextActions
@testable import CmuxNextApp
import CmuxNextDaemon
import CmuxNextDesign
import CmuxNextPages
@testable import CmuxNextSidebar
import Testing

/// The grids' sidebar rows: one per grid, in order, after Home; the shown grid's row is selected, and any other
/// grid that wants the person draws a dot in its strongest state's color. With no grids, or with grids turned
/// off, the sidebar and its Cmd-1 to Cmd-9 are as before.
@MainActor
struct SessionGridSidebarTests {
    private static let home = LayoutItemID("itm_home")
    private static let first = SessionGridMemberKey(machine: "local", terminal: ResourceID(rawValue: "term_1"))
    private static let second = SessionGridMemberKey(machine: "local", terminal: ResourceID(rawValue: "term_2"))

    private let registry = ActionRegistry(catalog: [])
    /// In memory only.
    private let grids = SessionGridsService(services: nil)

    private func rows(page: TopPageRoute? = nil) -> [SidebarTransientItem] {
        SessionGridSidebarItems.rows(grids, registry: registry, page: page)
    }

    private static func page(_ gridID: String) -> TopPageRoute { .page(SessionGridPageProvider.pageID(gridID)) }

    /// The ids a band that holds `items` draws with `transient` placed in it.
    private static func placed(_ items: [LayoutItem], _ transient: [SidebarTransientItem]) -> [LayoutItemID] {
        let model = SidebarModel()
        model.transientTopItems = transient
        let section = LayoutSection(id: SidebarLayoutDocument.topSectionID, region: .top, look: .builtIn, items: items)
        return model.placingTransientItems(in: [section]).flatMap(\.items).map(\.id)
    }

    // MARK: Order

    @Test func rowsKeepTheGridOrderAfterHomeAndChannels() throws {
        let ids = try (1...3).map { try #require(grids.create(name: "Grid \($0)")) }
        let expected = ids.map { SessionGridSidebarItems.rowID($0) }
        let drawn = rows()
        #expect(drawn.map(\.info.title) == ["Grid 1", "Grid 2", "Grid 3"])
        #expect(expected.allSatisfy { $0.isTransient })

        let store = LayoutItem(id: LayoutItemID("itm_app_store"), ref: .app("cmux/app-store"))
        for ref in [SidebarLayoutDocument.homeRef, .builtIn(.home)] {
            let items = [LayoutItem(id: Self.home, ref: ref), store]
            #expect(Self.placed(items, drawn) == [Self.home] + expected + [store.id])
            #expect(Self.placed(items, [.channels] + drawn) == [Self.home, SidebarTransientItem.channelsID] + expected + [store.id])
        }
        #expect(Self.placed([store], drawn) == expected + [store.id], "with Home removed the grids changed order")
    }

    @Test func aRowNamesItsGridOnly() {
        #expect(SessionGridSidebarItems.gridID(ofRow: SessionGridSidebarItems.rowID("grid_a")) == "grid_a")
        #expect(SessionGridSidebarItems.gridID(ofRow: SidebarTransientItem.channelsID) == nil)
        #expect(SessionGridSidebarItems.gridID(ofRow: Self.home) == nil)
        #expect(SessionGridSidebarItems.gridID(on: Self.page("grid_a")) == "grid_a")
        #expect(SessionGridSidebarItems.gridID(on: .home) == nil)
        #expect(SessionGridSidebarItems.gridID(on: nil) == nil)
    }

    // MARK: Selection

    @Test func theShownGridsRowIsSelected() {
        let layout = SidebarLayoutDocument.defaults
        func selected(_ page: TopPageRoute?) -> SidebarItem? {
            SidebarNavigation.selectedItem(page: page, workspace: "ws-1", layout: layout)
        }
        #expect(selected(Self.page("grid_a")) == .topItem(SessionGridSidebarItems.rowID("grid_a")))
        #expect(selected(.home) == .topItem(Self.home))
        #expect(selected(.page(InternalPageID(rawValue: "history"))) == nil)
        #expect(selected(nil) == .workspace(WorkspaceID("ws-1")))
    }

    // MARK: The dot

    @Test func theDotIsTheStrongestStateOfAGridNotShown() throws {
        let id = try #require(grids.create(name: "Backend", members: [Self.first, Self.second]))
        let calm = try #require(rows().first?.info)
        #expect(calm.color == nil && calm.agentColor == nil && !calm.textOnly && calm.accessibilityTitle == nil)

        grids.attention[Self.first] = SessionGridAttention(kind: .finished, sinceMs: 1)
        #expect(rows().first?.info.color == .green)
        grids.attention[Self.second] = SessionGridAttention(kind: .question, sinceMs: 2)
        let asking = try #require(rows().first?.info)
        #expect(asking.color == .orange)
        #expect(asking.accessibilityTitle?.contains(SessionGridStrings.kind(.question)) == true, "VoiceOver does not hear the dot")

        let row = SidebarItemRowView()
        row.configure(asking, style: .builtIn)
        #expect(row.showsSwatchDot, "Home's section draws no dot for it")

        #expect(rows(page: Self.page(id)).first?.info == calm, "the shown grid still draws a dot")
        #expect(rows(page: Self.page("grid_other")).first?.info == asking)
        grids.attention = [:]
        #expect(rows().first?.info == calm)
    }

    // MARK: Unchanged without grids

    @Test func withNoGridsOrGridsOffTheSidebarIsAsBefore() throws {
        let model = SidebarModel()
        let items = model.itemOrder.items, transient = model.transientTopItems
        #expect(rows().isEmpty)
        model.transientTopItems = transient + rows()
        #expect(model.transientTopItems == transient)
        #expect(model.itemOrder.items == items)

        grids.create(name: "Backend")
        #expect(rows().count == 1)
        registry.addSettingOffReason(["grid.show"]) { "off" }
        var made = 0
        func service() -> SessionGridsService {
            made += 1
            return grids
        }
        #expect(SessionGridSidebarItems.rows(service(), registry: registry, page: nil).isEmpty)
        #expect(made == 0, "grids turned off still made their service")
    }

    /// A grid's row is a stop where it draws, as Channels is: Cmd-2 is the first grid, and the items after it move on.
    @Test func gridsTakeTheNumbersAfterHome() throws {
        let model = SidebarModel()
        let before = model.itemOrder.items
        try #require(before.first == .topItem(Self.home), "Home is not the first stop: \(before)")
        let ids = try (1...2).map { try #require(grids.create(name: "Grid \($0)")) }
        model.transientTopItems = rows()
        var expected = before
        expected.insert(contentsOf: ids.map { SidebarItem.topItem(SessionGridSidebarItems.rowID($0)) }, at: 1)
        #expect(model.itemOrder.items == expected)
        #expect(model.itemOrder.pick(2, .defaults) == .topItem(SessionGridSidebarItems.rowID(ids[0])))
    }

    // MARK: Menu

    @Test func aRowsMenuRunsItsActionsOnItsGrid() throws {
        let actions: [ActionID] = ["grid.rename", "grid.tidy", "grid.delete"]
        let registry = ActionRegistry(catalog: actions.map { ActionDescriptor(id: $0, title: $0.rawValue, category: .window) })
        let menu = try #require(SessionGridSidebarItems.menu(for: SessionGridSidebarItems.rowID("grid_a"), registry: registry))
        let runs = menu.items.compactMap { ActionRegistry.menuRun(of: $0) }
        #expect(runs.map(\.id) == actions)
        #expect(runs.allSatisfy { $0.arguments == ["grid": .string("grid_a")] })

        #expect(SessionGridSidebarItems.menu(for: SidebarTransientItem.channelsID, registry: registry) == nil)
        registry.addSettingOffReason(Set(actions)) { "off" }
        #expect(SessionGridSidebarItems.menu(for: SessionGridSidebarItems.rowID("grid_a"), registry: registry) == nil)
    }
}
