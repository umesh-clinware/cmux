import AppKit
import CmuxNextCompat
import CmuxNextDaemon
import CmuxNextDaemonService
import CmuxNextWakeups
import os

extension GridLiveTerminalView: SessionGridCardContent {}

/// The app's grid pages: live cards beside the request list. `labs.sessionGrid` starts and ends all of it.
enum SessionGridPageContent {
    private static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "session-grids")

    static let content = SessionGridPageProvider.Content(
        title: { gridID, services in isOn(services) ? services.sessionGrids.grid(gridID)?.name ?? "" : "" },
        makeView: { gridID, window, services in
            // A saved window or Back can name a grid's page while the setting is off: the window leaves it again.
            guard isOn(services) else {
                logger.notice("grid page not made: grids are off grid=\(gridID, privacy: .public)")
                MainDelivery().later { [weak services] in if let services { closePages(services) } } // the window is still showing it
                return NSView()
            }
            let view = page(gridID, grids: services.sessionGrids, services: services)
            view.onName = { [weak window, weak view] name in
                guard let window, SessionGridHandlers.shownGrid(in: window) === view else { return }
                window.root.titlebar.title = name
            }
            return view
        })

    private static func isOn(_ services: AppServices) -> Bool {
        services.settings?.snapshot.showsSessionGrids == true
    }

    /// The bare ``SessionGridView``: ``SessionGridHandlers/shownGrid(in:)`` finds it by its type.
    static func page(_ gridID: String, grids: SessionGridsService, services: AppServices) -> SessionGridView {
        let view = SessionGridView(gridID: gridID, grids: grids, source: SessionGridSource(
            info: { [weak services] member in
                guard let services else { return SessionGridCardInfo(title: "", state: .offline) }
                let tab = services.tab(of: member), daemon = services.machines.daemon(machine: member.machine)
                let isTreeCurrent = daemon.map { $0.isLive && $0.store.isLoaded && !$0.store.isProvisional } ?? false
                return SessionGridCardInfo(title: tab?.displayTitle ?? "", state: state(of: tab, isTreeCurrent: isTreeCurrent))
            },
            makeContent: { [weak services] member in
                guard let services, let tab = services.tab(of: member), let daemon = services.machines.daemon(machine: member.machine) else { return nil }
                return GridLiveTerminalView(tab: tab, daemon: daemon, services: services)
            },
            goToSession: { [weak services] member in
                guard let services else { return }
                goToSession(member, services)
            }))
        let requests = SessionGridRequests(gridID: gridID, grids: grids, source: .live(services))
        requests.onOpenTerminal = { [weak view] member in
            guard let view, !view.enlarge(member) else { return }
            view.source.goToSession(member)
        }
        view.requestList = SessionGridRequestListView(requests: requests)
        logger.info("grid page made grid=\(gridID, privacy: .public)")
        return view
    }

    /// A known tab stays live over a lost link or a terminal still starting: its card waits with the last picture.
    /// With no tab, only a current tree says the session ended.
    static func state(of tab: TabModel?, isTreeCurrent: Bool) -> SessionGridCardInfo.State {
        guard let tab else { return isTreeCurrent ? .ended : .offline }
        return tab.kind == .pty && !tab.dead ? .live : .ended
    }

    private static func goToSession(_ member: SessionGridMemberKey, _ services: AppServices) {
        let terminal = member.terminal.rawValue
        guard let tab = services.tab(of: member) else {
            logger.notice("grid card's session not shown: no such terminal now terminal=\(terminal, privacy: .public) machine=\(member.machine, privacy: .public)")
            return services.registry.refuse(SessionGridStrings.notConnected)
        }
        guard services.revealTab(tab.id, onMachine: member.machine) else {
            logger.warning("grid card's session not shown: its tab was not revealed terminal=\(terminal, privacy: .public) tab=\(tab.id, privacy: .public)")
            return services.registry.refuse(SessionGridStrings.notConnected)
        }
        logger.info("grid card's session shown terminal=\(terminal, privacy: .public) tab=\(tab.id, privacy: .public)")
    }

    // MARK: The setting

    /// Follows `labs.sessionGrid`, once the launch made the settings: attention is read only while it is on, and off closes every grid page.
    static func follow(_ services: AppServices) {
        guard let settings = services.settings else {
            logger.info("grids setting not followed: the app has no settings")
            return
        }
        // task-owner: the app's life; event-driven (Observation)
        Task { [weak services, weak settings] in
            var attention: OwnedTask?
            for await on in ObservationStream({ [weak settings] in settings?.snapshot.showsSessionGrids == true }) {
                guard let services else { return }
                logger.info("grids setting on=\(on, privacy: .public)")
                if !on {
                    attention = nil
                    closePages(services)
                } else if attention == nil {
                    attention = services.sessionGrids.followAttention { [weak services] in services?.tab(of: $0) }.owned()
                }
            }
        }
    }

    /// Leaves and closes the grid pages of every window; a card out of its window ends its attach.
    static func closePages(_ services: AppServices) {
        for window in services.windows.controllers {
            if SessionGridSidebarItems.gridID(on: window.state.page) != nil { window.leaveTopPage() }
            for route in Array(window.topPages.views.keys) {
                guard let gridID = SessionGridSidebarItems.gridID(on: route) else { continue }
                window.topPages.close(route)
                logger.info("grid page closed: grids are off grid=\(gridID, privacy: .public)")
            }
        }
    }
}
