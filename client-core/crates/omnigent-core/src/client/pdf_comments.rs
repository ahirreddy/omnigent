//! Comments on a PDF's selected text, anchored as the web's `pdfCommentHelpers` anchors them.

use crate::macros::pub_structs;
use serde_json::{Value, json};

/// Marks a comment anchor as a PDF selection rather than file text.
pub const PDF_ANCHOR_PREFIX: &str = "__pdf__";

const PAGE_STRIDE: f64 = 1_000_000.0;
const FRACTION_STEPS: f64 = 10_000.0;

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "PdfCommentRect"))] pub struct PdfRect => "A rectangle on a page: fractions of its width and height, from its top left corner." {
        pub x: f64 => "Left edge.",
        pub y: f64 => "Top edge.",
        pub w: f64 => "Width.",
        pub h: f64 => "Height.",
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "PdfCommentAnchor"))] pub struct PdfAnchor => "A PDF selection a comment is on." {
        pub page: u32 => "The 1-based page.",
        pub rects: Vec<PdfRect> => "The selected lines on that page.",
        pub text: String => "The selected text.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct EncodedPdfAnchor => "What a new PDF comment stores: its offsets and anchor." {
        pub start_index: u64 => "Where it sorts: by page, then from the top, then from the left.",
        pub end_index: u64 => "The start plus the text's length in UTF-16 units, as the web counts it.",
        pub anchor_content: String => "The prefixed anchor.",
    }
}

/// The selection `anchor` stands for; `None` for an anchor on file text or one that doesn't parse.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn decode_pdf_anchor(anchor: &str) -> Option<PdfAnchor> {
    let value: Value = serde_json::from_str(anchor.strip_prefix(PDF_ANCHOR_PREFIX)?).ok()?;
    let page = u32::try_from(value.get("page")?.as_u64()?).ok()?;
    let rects = value
        .get("rects")?
        .as_array()?
        .iter()
        .map(|rect| {
            let side = |key: &str| rect.get(key).and_then(Value::as_f64);
            Some(PdfRect {
                x: side("x")?,
                y: side("y")?,
                w: side("w")?,
                h: side("h")?,
            })
        })
        .collect::<Option<Vec<_>>>()?;
    let text = value.get("text")?.as_str()?.to_owned();
    Some(PdfAnchor { page, rects, text })
}

/// The anchor and offsets a new comment on `anchor` stores (web `encodePdfAnchor`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn encode_pdf_anchor(anchor: &PdfAnchor) -> EncodedPdfAnchor {
    let rects: Vec<Value> = anchor
        .rects
        .iter()
        .map(|rect| json!({"x": rect.x, "y": rect.y, "w": rect.w, "h": rect.h}))
        .collect();
    let payload = json!({"page": anchor.page, "rects": rects, "text": anchor.text});
    let page = f64::from(anchor.page.saturating_sub(1)) * PAGE_STRIDE;
    let offset = anchor.rects.first().map_or(0.0, |first| {
        (first.y * FRACTION_STEPS)
            .round()
            .mul_add(FRACTION_STEPS, (first.x * FRACTION_STEPS).round())
    });
    let start_index = whole(page + offset);
    let length = anchor.text.encode_utf16().fold(0_u64, |count, _| count + 1);
    EncodedPdfAnchor {
        start_index,
        end_index: start_index.saturating_add(length),
        anchor_content: format!("{PDF_ANCHOR_PREFIX}{payload}"),
    }
}

/// A comment anchor as the comments panel and messages show it: a PDF selection's text, else the anchor trimmed (web `displayAnchorContent`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn anchor_display_text(anchor: &str) -> String {
    decode_pdf_anchor(anchor).map_or_else(|| anchor.trim().to_owned(), |decoded| decoded.text)
}

#[allow(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "range-checked float to integer conversion; `as` saturates and NaN is rejected first"
)]
fn whole(value: f64) -> u64 {
    if value.is_nan() || value <= 0.0 {
        0
    } else {
        value.round() as u64
    }
}

#[cfg(test)]
#[path = "pdf_comments_tests.rs"]
mod tests;
