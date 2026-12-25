//! Comments on a PDF's selected text, anchored as the web's `pdfCommentHelpers` anchors them.

use serde_json::{Value, json};

pub const PDF_ANCHOR_PREFIX: &str = "__pdf__";
const PAGE_STRIDE: f64 = 1_000_000.0;
const FRACTION_STEPS: f64 = 10_000.0;

client_records! {
    [Clone, Copy, PartialEq] uniffi("PdfCommentRect") pub struct PdfRect { x: f64, y: f64, w: f64, h: f64 }
    [Clone, PartialEq] uniffi("PdfCommentAnchor") pub struct PdfAnchor { page: u32, rects: Vec<PdfRect>, text: String }
    [Clone, PartialEq, Eq] uniffi pub struct EncodedPdfAnchor { start_index: u64, end_index: u64, anchor_content: String }
}

fns! {
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn decode_pdf_anchor(anchor: &str) -> Option<PdfAnchor> => {
        let value: Value = serde_json::from_str(anchor.strip_prefix(PDF_ANCHOR_PREFIX)?).ok()?;
        let page = u32::try_from(value.get("page")?.as_u64()?).ok()?;
        let rects = value.get("rects")?.as_array()?.iter().map(|r| {
            let side = |k: &str| r.get(k).and_then(Value::as_f64);
            Some(PdfRect { x: side("x")?, y: side("y")?, w: side("w")?, h: side("h")? })
        }).collect::<Option<Vec<_>>>()?;
        Some(PdfAnchor { page, rects, text: value.get("text")?.as_str()?.to_owned() })
    };
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn encode_pdf_anchor(anchor: &PdfAnchor) -> EncodedPdfAnchor => {
        let rects: Vec<Value> = anchor.rects.iter().map(|r| json!({"x": r.x, "y": r.y, "w": r.w, "h": r.h})).collect();
        let payload = json!({"page": anchor.page, "rects": rects, "text": anchor.text});
        let page = f64::from(anchor.page.saturating_sub(1)) * PAGE_STRIDE;
        let offset = anchor.rects.first().map_or(0.0, |f| (f.y * FRACTION_STEPS).round().mul_add(FRACTION_STEPS, (f.x * FRACTION_STEPS).round()));
        let start_index = whole(page + offset);
        let length = anchor.text.encode_utf16().fold(0_u64, |n, _| n + 1);
        EncodedPdfAnchor { start_index, end_index: start_index.saturating_add(length), anchor_content: format!("{PDF_ANCHOR_PREFIX}{payload}") }
    };
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn anchor_display_text(anchor: &str) -> String =>
        decode_pdf_anchor(anchor).map_or_else(|| anchor.trim().to_owned(), |d| d.text);
    #[allow(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "range-checked float to integer conversion; `as` saturates and NaN is rejected first"
    )]
    fn whole(value: f64) -> u64 => if value.is_nan() || value <= 0.0 { 0 } else { value.round() as u64 };
}

#[cfg(test)]
#[path = "pdf_comments_tests.rs"]
mod tests;
