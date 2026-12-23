// cmux NEXT action catalog data. Edit by hand: this is the source of truth.
//! The `SessionGridActionCatalog` actions: grids of live sessions, one sidebar row and page each.
//! The category is `window`: `HandlerCoverage` traps a Debug launch on a tab or terminal row the App
//! has no handler for, and this catalog lands before the App's.

use super::args;
use crate::model::*;
use crate::text::t;

const GROUP: &str = "SessionGridActionCatalog";

#[rustfmt::skip]
pub static ACTIONS: &[Action] = &[
    Action {
        id: "grid.new",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.new", "New Grid…"),
        keywords: &["grid", "sessions", "create"],
        category: "window",
        symbol: "plus.rectangle",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menus: &[Placement::at("tab", "organize", 303).folder("group"), Placement::at("workspaceRow", "organize", 209).folder("group")], ..SurfacePlan::DEFAULT },
        arguments: &[args::NAME, args::TABS.optional()],
        targets: &["tab", "workspace"],
        cli_name: "grid new",
        ..Action::DEFAULT
    },
    Action {
        id: "grid.add",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.add", "Add to Grid…"),
        keywords: &["grid", "sessions", "member", "selected"],
        category: "window",
        symbol: "square.grid.2x2",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menus: &[Placement::at("tab", "organize", 304).folder("group"), Placement::at("workspaceRow", "organize", 210).folder("group"), Placement::at("terminalSelection", "organize", 200).style("choices")], ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID, args::TABS.optional()],
        targets: &["tab", "workspace"],
        cli_name: "grid add",
        ..Action::DEFAULT
    },
    Action {
        id: "grid.remove",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.remove", "Remove from Grid…"),
        keywords: &["grid", "sessions", "member"],
        category: "window",
        symbol: "minus.rectangle",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menu_exemption: Some("pointerMenuTrim"), ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID, args::TABS.optional()],
        targets: &["tab", "workspace"],
        cli_name: "grid remove",
        ..Action::DEFAULT
    },
    Action {
        id: "grid.show",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.show", "Show Grid…"),
        keywords: &["grid", "sessions", "open", "attention"],
        category: "window",
        symbol: "square.grid.2x2",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menu_exemption: Some("noTargetSurface"), ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID],
        cli_name: "grid show",
        focuses: true,
        ..Action::DEFAULT
    },
    Action {
        id: "grid.rename",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.rename", "Rename Grid…"),
        keywords: &["grid", "title"],
        category: "window",
        symbol: "pencil",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menu_exemption: Some("noTargetSurface"), ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID, args::NAME],
        cli_name: "grid rename",
        ..Action::DEFAULT
    },
    Action {
        id: "grid.delete",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.delete", "Delete Grid…"),
        keywords: &["grid", "remove"],
        category: "window",
        symbol: "trash",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menu_exemption: Some("noTargetSurface"), ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID, args::CONFIRM.optional()],
        cli_name: "grid delete",
        is_destructive: true,
        ..Action::DEFAULT
    },
    Action {
        id: "grid.tidy",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.tidy", "Tidy Grid"),
        keywords: &["grid", "arrange", "reset", "size"],
        category: "window",
        symbol: "rectangle.grid.2x2",
        surface_plan: SurfacePlan { cli: Some(Decision::Offered), context_menu_exemption: Some("noTargetSurface"), ..SurfacePlan::DEFAULT },
        arguments: &[args::GRID.optional()],
        cli_name: "grid tidy",
        ..Action::DEFAULT
    },
    Action {
        id: "grid.toggleCard",
        group: GROUP,
        title: t("ActionCatalog", "action.grid.toggleCard", "Enlarge/Minimize Grid Card"),
        keywords: &["grid", "card", "zoom", "large"],
        category: "window",
        symbol: "arrow.up.left.and.arrow.down.right",
        surfaces: PALETTE | KEYBOARD,
        surface_plan: SurfacePlan { cli: Some(Decision::Exempt("guiOnly")), context_menu_exemption: Some("noTargetSurface"), ..SurfacePlan::DEFAULT },
        cli_name: "grid toggle-card",
        ..Action::DEFAULT
    },
];
