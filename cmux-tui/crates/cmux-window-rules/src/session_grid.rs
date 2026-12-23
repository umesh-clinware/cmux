//! Where a session grid's cards sit: the column count that gives the biggest cards, each card in
//! its terminal's shape times its own scale, wrapped into rows. Page coordinates: y grows down
//! from the top of the page, before scrolling.

use serde::{Deserialize, Serialize};

/// The smallest and largest scale a card is drawn at (1.0 fills its slot).
pub const SCALE_RANGE: (f64, f64) = (0.5, 3.0);
/// The lowest a slot gets before the page scrolls instead of shrinking the cards further.
pub const MINIMUM_SLOT_HEIGHT: f64 = 120.0;
/// The shape of a card whose terminal size is not known (`aspect` 0).
pub const DEFAULT_ASPECT: f64 = 1.6;
/// Float error allowed before a row counts as full, in points.
const TOLERANCE: f64 = 1e-6;

#[derive(Clone, Copy, Debug, PartialEq, Deserialize)]
pub struct Card {
    /// Width over height.
    pub aspect: f64,
    pub scale: f64,
}

/// The visible page and its cards in order; `gap` is between cards and along the page's edges.
#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Page {
    pub width: f64,
    pub height: f64,
    pub gap: f64,
    pub cards: Vec<Card>,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    /// The scale drawn: the card's own, kept in range and to the page's width.
    pub scale: f64,
}

/// One frame per card, in the cards' order. `height` is the content's, gaps included; `columns`
/// is the count at scale 1.0.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Layout {
    pub columns: usize,
    pub height: f64,
    pub frames: Vec<Frame>,
}

/// The columns come from the cards at scale 1.0, so resizing one card never regroups the grid.
/// A card keeps at least its slot, so shrinking it moves no other card; a row that no longer
/// fits wraps.
pub fn layout(page: &Page) -> Layout {
    if page.cards.is_empty() {
        return Layout::default();
    }
    let width = if page.width.is_finite() { page.width.max(1.0) } else { 1.0 };
    // `max` and `min` drop a NaN, `clamp` keeps it.
    let gap = page.gap.max(0.0).min(width / 4.0);
    let usable = width - gap * 2.0;
    let (columns, slot_width, slot_height) = slots(page, usable, gap);

    let mut frames = Vec::with_capacity(page.cards.len());
    let mut row: Vec<Cell> = Vec::new();
    let mut row_width = 0.0;
    let mut top = gap;
    for card in &page.cards {
        let cell = cell(card, slot_width, slot_height, usable);
        if !row.is_empty() && row_width + gap + cell.width > usable + TOLERANCE {
            top += place(&row, gap, top, &mut frames) + gap;
            row.clear();
            row_width = 0.0;
        }
        row_width += cell.width + if row.is_empty() { 0.0 } else { gap };
        row.push(cell);
    }
    top += place(&row, gap, top, &mut frames) + gap;
    Layout { columns, height: top, frames }
}

/// The column count whose cards cover the most at scale 1.0, and its slot size. Per row count
/// only the fewest columns matter: more would only make the slots narrower.
fn slots(page: &Page, usable: f64, gap: f64) -> (usize, f64, f64) {
    let count = page.cards.len();
    let mut best = (1, usable, MINIMUM_SLOT_HEIGHT);
    let mut best_area = 0.0;
    for rows in 1..=count {
        let columns = count.div_ceil(rows);
        let width = (usable - gap * (columns as f64 - 1.0)) / columns as f64;
        if width <= 0.0 {
            continue;
        }
        let height =
            ((page.height - gap * (rows as f64 + 1.0)) / rows as f64).max(MINIMUM_SLOT_HEIGHT);
        let area: f64 = page
            .cards
            .iter()
            .map(|card| {
                let (width, height) = fit(card, width, height);
                width * height
            })
            .sum();
        // An equal area keeps the fewer rows, so the page scrolls less.
        if area > best_area * (1.0 + TOLERANCE) {
            best = (columns, width, height);
            best_area = area;
        }
    }
    best
}

/// The largest size of the card's shape inside a slot.
fn fit(card: &Card, slot_width: f64, slot_height: f64) -> (f64, f64) {
    let known = card.aspect.is_finite() && card.aspect > 0.0;
    let aspect = if known { card.aspect } else { DEFAULT_ASPECT };
    let width = slot_width.min(slot_height * aspect);
    (width, width / aspect)
}

/// The room a card takes in its row and the size it is drawn at, centered in that room.
struct Cell {
    width: f64,
    height: f64,
    card_width: f64,
    card_height: f64,
    scale: f64,
}

fn cell(card: &Card, slot_width: f64, slot_height: f64, usable: f64) -> Cell {
    let (width, height) = fit(card, slot_width, slot_height);
    let (least, most) = SCALE_RANGE;
    let wanted = if card.scale.is_finite() { card.scale } else { 1.0 };
    let scale = wanted.clamp(least, most).min(usable / width);
    let (card_width, card_height) = (width * scale, height * scale);
    Cell {
        width: slot_width.max(card_width),
        height: height.max(card_height),
        card_width,
        card_height,
        scale,
    }
}

/// Appends one row's frames from `top` down and returns its height.
fn place(row: &[Cell], gap: f64, top: f64, frames: &mut Vec<Frame>) -> f64 {
    let height = row.iter().map(|cell| cell.height).fold(0.0, f64::max);
    let mut x = gap;
    for cell in row {
        frames.push(Frame {
            x: x + (cell.width - cell.card_width) / 2.0,
            y: top + (height - cell.card_height) / 2.0,
            width: cell.card_width,
            height: cell.card_height,
            scale: cell.scale,
        });
        x += cell.width + gap;
    }
    height
}

#[cfg(test)]
#[path = "session_grid_tests.rs"]
mod tests;
