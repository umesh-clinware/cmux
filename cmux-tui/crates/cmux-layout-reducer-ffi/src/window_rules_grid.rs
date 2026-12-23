//! The session grid's op (`window_grid_layout`): the cards' frames for one page.

use cmux_window_rules::session_grid::{self, Page};

use crate::ERR_INVALID;

pub(crate) fn respond_grid(request: &[u8]) -> Result<Vec<u8>, i32> {
    let page: Page = serde_json::from_slice(request).map_err(|_| ERR_INVALID)?;
    serde_json::to_vec(&session_grid::layout(&page)).map_err(|_| ERR_INVALID)
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use crate::{ERR_INVALID, respond_op_module};

    #[test]
    fn the_grid_layout_answers_through_the_json_channel() {
        let request = br#"{"width":1000,"height":500,"gap":0,
            "cards":[{"aspect":1,"scale":1},{"aspect":1,"scale":0.5}]}"#;
        let reply = respond_op_module(b"window_grid_layout", request).unwrap().unwrap();
        let reply: Value = serde_json::from_slice(&reply).unwrap();
        assert_eq!(
            reply,
            json!({ "columns": 2, "height": 500.0, "frames": [
                { "x": 0.0, "y": 0.0, "width": 500.0, "height": 500.0, "scale": 1.0 },
                { "x": 625.0, "y": 125.0, "width": 250.0, "height": 250.0, "scale": 0.5 },
            ] })
        );
    }

    #[test]
    fn a_request_without_its_page_is_refused() {
        let reply = respond_op_module(b"window_grid_layout", br#"{"cards":[]}"#).unwrap();
        assert_eq!(reply, Err(ERR_INVALID));
    }
}
