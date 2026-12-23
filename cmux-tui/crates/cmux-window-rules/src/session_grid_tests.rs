use super::*;

const GAP: f64 = 12.0;
const EPSILON: f64 = 1e-6;
/// Desktop, wide and short, narrow and tall, short enough to scroll, and narrower than its gaps.
const PAGES: [(f64, f64); 5] =
    [(1600.0, 900.0), (2400.0, 500.0), (320.0, 1400.0), (700.0, 200.0), (20.0, 600.0)];
const ASPECTS: [f64; 5] = [1.6, 0.6, 3.2, 1.0, 5.0];

fn page(size: (f64, f64), cards: Vec<Card>) -> Page {
    Page { width: size.0, height: size.1, gap: GAP, cards }
}

fn same(count: usize, aspect: f64) -> Vec<Card> {
    vec![Card { aspect, scale: 1.0 }; count]
}

/// `count` cards whose shapes and scales cycle through the given values.
fn mixed(count: usize, scales: &[f64]) -> Vec<Card> {
    ASPECTS
        .iter()
        .cycle()
        .zip(scales.iter().cycle())
        .take(count)
        .map(|(aspect, scale)| Card { aspect: *aspect, scale: *scale })
        .collect()
}

fn overlap(a: &Frame, b: &Frame) -> bool {
    a.x + a.width > b.x + EPSILON
        && b.x + b.width > a.x + EPSILON
        && a.y + a.height > b.y + EPSILON
        && b.y + b.height > a.y + EPSILON
}

fn check(page: &Page) {
    let layout = layout(page);
    assert_eq!(layout.frames.len(), page.cards.len(), "{page:?}");
    for (index, (frame, card)) in layout.frames.iter().zip(&page.cards).enumerate() {
        assert!(frame.width > 0.0 && frame.height > 0.0, "{frame:?} in {page:?}");
        assert!((frame.width / frame.height - card.aspect).abs() < EPSILON, "{frame:?} {card:?}");
        assert!(frame.x >= 0.0 && frame.x + frame.width <= page.width + EPSILON, "{frame:?}");
        assert!(frame.y >= 0.0 && frame.y + frame.height <= layout.height + EPSILON, "{frame:?}");
        assert!(frame.scale <= card.scale + EPSILON, "{frame:?} {card:?}");
        for other in &layout.frames[index + 1..] {
            assert!(!overlap(frame, other), "{frame:?} and {other:?} in {page:?}");
        }
    }
}

#[test]
fn every_count_shape_page_and_scale_keeps_the_cards_apart_and_in_the_page() {
    let scales: [&[f64]; 5] = [&[1.0], &[0.5], &[3.0], &[0.5, 3.0], &[1.0, 1.0, 1.7]];
    for count in 1..=12 {
        for size in PAGES {
            for scales in scales {
                check(&page(size, mixed(count, scales)));
            }
            for aspect in ASPECTS {
                check(&page(size, same(count, aspect)));
            }
        }
    }
}

#[test]
fn the_columns_give_the_biggest_cards() {
    let columns = |size, count| layout(&page(size, same(count, 1.6))).columns;
    let desktop: Vec<usize> = (1..=12).map(|count| columns((1600.0, 900.0), count)).collect();
    assert_eq!(desktop, [1, 2, 2, 2, 3, 3, 3, 3, 3, 4, 4, 4]);
    assert_eq!(columns((2400.0, 500.0), 3), 3);
    assert_eq!(columns((320.0, 1400.0), 3), 1);
}

#[test]
fn cards_at_full_scale_make_whole_rows_that_fit_the_page() {
    for count in 1..=12 {
        for aspect in ASPECTS {
            let layout = layout(&page((1600.0, 900.0), same(count, aspect)));
            let mut tops: Vec<f64> = layout.frames.iter().map(|frame| frame.y).collect();
            tops.dedup();
            assert_eq!(tops.len(), count.div_ceil(layout.columns), "{count} at {aspect}");
            assert!(layout.height <= 900.0 + EPSILON, "{count} at {aspect}: {}", layout.height);
        }
    }
}

#[test]
fn shrinking_a_card_moves_no_other_card() {
    let full = page((1600.0, 900.0), same(6, 1.6));
    let mut shrunk = full.clone();
    shrunk.cards[1].scale = 0.5;
    let (full, shrunk) = (layout(&full), layout(&shrunk));
    assert_eq!(shrunk.frames[1].width, full.frames[1].width / 2.0);
    assert_eq!(shrunk.height, full.height);
    for index in [0, 2, 3, 4, 5] {
        assert_eq!(shrunk.frames[index], full.frames[index]);
    }
}

#[test]
fn a_row_that_no_longer_fits_wraps_and_the_page_grows() {
    let full = page((1600.0, 900.0), same(6, 1.6));
    let mut grown = full.clone();
    grown.cards[0].scale = 2.0;
    let (full, grown) = (layout(&full), layout(&grown));
    assert_eq!(grown.columns, full.columns);
    assert_eq!(grown.frames[2].x, full.frames[0].x);
    assert!(grown.frames[2].y > grown.frames[1].y);
    assert!(grown.height > full.height);
}

#[test]
fn a_card_stops_at_the_page_width_and_says_the_scale_it_got() {
    let mut cards = same(1, 4.0);
    cards[0].scale = 3.0;
    let layout = layout(&page((1000.0, 900.0), cards));
    assert_eq!(layout.frames[0].width, 1000.0 - GAP * 2.0);
    assert_eq!(layout.frames[0].scale, 1.0);
}

#[test]
fn scales_outside_the_range_are_kept_in_it() {
    let frame =
        |scale| layout(&page((4000.0, 400.0), vec![Card { aspect: 1.0, scale }])).frames[0].scale;
    assert_eq!((frame(0.0), frame(9.0)), SCALE_RANGE);
}

#[test]
fn a_short_page_scrolls_instead_of_making_cards_unreadable() {
    let layout = layout(&page((320.0, 200.0), same(12, 1.6)));
    assert!(layout.height > 200.0);
    assert!(layout.frames.iter().all(|frame| frame.height >= MINIMUM_SLOT_HEIGHT - EPSILON));
}

#[test]
fn no_cards_an_unknown_shape_and_a_page_not_laid_out_yet_still_answer() {
    assert_eq!(layout(&page((1600.0, 900.0), Vec::new())), Layout::default());
    let unknown = layout(&page((1600.0, 900.0), same(1, 0.0))).frames[0];
    assert!((unknown.width / unknown.height - DEFAULT_ASPECT).abs() < EPSILON);
    let unsized_page = layout(&page((0.0, 0.0), same(3, 1.6)));
    assert_eq!(unsized_page.frames.len(), 3);
    assert!(unsized_page.frames.iter().all(|frame| frame.width.is_finite() && frame.width > 0.0));
}

#[test]
fn a_value_that_is_no_number_counts_as_not_known() {
    let good = page((1600.0, 900.0), same(3, DEFAULT_ASPECT));
    for value in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        let mut bad = good.clone();
        bad.cards[1] = Card { aspect: value, scale: value };
        assert_eq!(layout(&bad), layout(&good), "{value}");
        let nowhere = Page { width: value, height: value, gap: value, cards: same(3, 1.6) };
        let layout = layout(&nowhere);
        assert!(layout.height.is_finite(), "{value}: {layout:?}");
        for frame in layout.frames {
            assert!(frame.x.is_finite() && frame.y.is_finite(), "{value}: {frame:?}");
            assert!(frame.width > 0.0 && frame.width.is_finite(), "{value}: {frame:?}");
        }
    }
}

#[test]
fn extreme_shapes_stay_finite_apart_and_in_the_page() {
    for size in PAGES {
        for aspect in [1e-3, 1e3] {
            let cards = [aspect, 1.6, aspect].map(|aspect| Card { aspect, scale: 3.0 });
            let page = page(size, cards.to_vec());
            let layout = layout(&page);
            for (index, frame) in layout.frames.iter().enumerate() {
                assert!(frame.width > 0.0 && frame.height > 0.0, "{frame:?} in {page:?}");
                assert!(
                    frame.x >= 0.0 && frame.x + frame.width <= page.width + EPSILON,
                    "{frame:?}"
                );
                assert!(layout.frames[index + 1..].iter().all(|other| !overlap(frame, other)));
            }
        }
    }
}
