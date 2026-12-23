import AppKit
import CmuxNextActions
import CmuxNextSidebar
import os

/// The grids' sidebar rows: client-only top items after Home (and Channels), one per grid in order. A row
/// opens its grid's page, and draws a dot in place of its icon while a grid this window does not show wants
/// the person.
@MainActor
enum SessionGridSidebarItems {
    private static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")
    private static let prefix = LayoutItemID.transientPrefix + "grid:"

    static func rowID(_ gridID: String) -> LayoutItemID { LayoutItemID(prefix + gridID) }

    /// The grid that sidebar item `id` stands for; nil for any other item.
    static func gridID(ofRow id: LayoutItemID) -> String? {
        id.rawValue.hasPrefix(prefix) ? String(id.rawValue.dropFirst(prefix.count)) : nil
    }

    /// The grid that `page` shows; nil for any other page.
    static func gridID(on page: TopPageRoute?) -> String? {
        guard case .page(let id)? = page else { return nil }
        return SessionGridPageProvider.gridID(of: id)
    }

    /// The rows in a window that shows `page`; none, and the service is never made, while a setting turns grids off.
    /// `page` is read only for a grid that wants the person, so a calm sidebar's feed does not follow page switches.
    static func rows(_ grids: @autoclosure () -> SessionGridsService, registry: ActionRegistry,
                     page: @autoclosure () -> TopPageRoute?) -> [SidebarTransientItem] {
        guard registry.settingOffReason("grid.show") == nil else { return [] }
        let service = grids(), channels = SidebarTransientItem.channels
        var rows: [SidebarTransientItem] = []
        var anchors = [channels.item.ref] + channels.after
        for grid in service.grids {
            var info = SidebarItemInfo(title: grid.name, symbol: "square.grid.2x2")
            if let kind = service.strongestAttention(in: grid.id), grid.id != gridID(on: page()) {
                // `color` with `textOnly` is the dot; the looks without a title tint their glyph with `agentColor`.
                (info.color, info.agentColor, info.textOnly) = (kind.color, kind.color, true)
                info.tooltip = SessionGridStrings.kind(kind)
                info.accessibilityTitle = "\(grid.name), \(SessionGridStrings.kind(kind))"
            }
            // Each row draws right after the one before it, so the order holds with Home shown or removed.
            let row = SidebarTransientItem(id: rowID(grid.id), info: info, after: anchors)
            anchors = [row.item.ref]
            rows.append(row)
        }
        return rows
    }

    /// A click on the row: the grid's page, in the window of `state`.
    static func open(_ gridID: String, services: AppServices, in state: WindowState?) {
        guard services.sessionGrids.grid(gridID) != nil else {
            logger.warning("grid row not opened: no such grid grid=\(gridID, privacy: .public)")
            services.registry.refuse(SessionGridStrings.noSuchGrid)
            return
        }
        guard TopPages.show(.page(SessionGridPageProvider.pageID(gridID)), services: services, in: state) != nil else {
            logger.warning("grid row not opened: the page did not show grid=\(gridID, privacy: .public)")
            return
        }
        logger.info("grid row opened grid=\(gridID, privacy: .public)")
    }

    /// The row's right-click menu; nil for any other item, and while its actions are off.
    static func menu(for id: LayoutItemID, registry: ActionRegistry) -> NSMenu? {
        guard let gridID = gridID(ofRow: id) else { return nil }
        let menu = registry.makeContextMenu(for: .sidebarItem, entries: [.action("grid.rename"), .action("grid.tidy"), .separator, .action("grid.delete")],
                                            arguments: ["grid": .string(gridID)])
        return menu.items.isEmpty ? nil : menu
    }
}
