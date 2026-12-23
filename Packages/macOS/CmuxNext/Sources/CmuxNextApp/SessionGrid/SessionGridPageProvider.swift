import AppKit
import CmuxNextPages

/// The top page of one grid (`grid:<id>`). ``TopPages/provider(_:services:)`` makes one per grid on
/// first use, with the app's ``content``.
final class SessionGridPageProvider: InternalPageProvider {
    /// What a grid page shows: its view and its titlebar title, by grid id.
    struct Content {
        var title: (_ gridID: String, AppServices) -> String
        var makeView: (_ gridID: String, WindowController?, AppServices) -> NSView
    }

    /// The app's grid page content, set once at launch. Nil: no `grid:` page opens.
    static var content: Content?

    private static let prefix = "grid:"

    static func pageID(_ gridID: String) -> InternalPageID { InternalPageID(rawValue: prefix + gridID) }

    /// The grid that page `id` shows; nil for another page.
    static func gridID(of id: InternalPageID) -> String? {
        guard id.rawValue.hasPrefix(prefix), id.rawValue.count > prefix.count else { return nil }
        return String(id.rawValue.dropFirst(prefix.count))
    }

    private let gridID: String
    private let content: Content
    private weak var services: AppServices?

    init(gridID: String, content: Content, services: AppServices) {
        self.gridID = gridID
        self.content = content
        self.services = services
    }

    var page: InternalPageID { Self.pageID(gridID) }
    var title: String { services.map { content.title(gridID, $0) } ?? "" }
    var symbol: String { "square.grid.2x2" }

    func makeView(for key: String, in window: WindowController?) -> NSView {
        services.map { content.makeView(gridID, window, $0) } ?? NSView()
    }
}
