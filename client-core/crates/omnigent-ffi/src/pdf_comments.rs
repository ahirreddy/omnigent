//! Comments on a PDF's selected text, anchored as the web anchors them.

use omnigent_core::pdf_comments as core;
pub use omnigent_core::pdf_comments::{
    EncodedPdfAnchor, PdfAnchor as PdfCommentAnchor, PdfRect as PdfCommentRect,
};

/// The PDF selection a comment `anchor` stands for; `None` for an anchor on file text.
#[uniffi::export]
#[must_use]
pub fn decode_pdf_anchor(anchor: String) -> Option<PdfCommentAnchor> {
    core::decode_pdf_anchor(&anchor)
}

/// The anchor and offsets a new comment on `anchor` stores.
#[uniffi::export]
#[must_use]
pub fn encode_pdf_anchor(anchor: PdfCommentAnchor) -> EncodedPdfAnchor {
    core::encode_pdf_anchor(&anchor)
}

/// A comment anchor as the comments panel shows it: a PDF selection's text, else the anchor.
#[uniffi::export]
#[must_use]
pub fn anchor_display_text(anchor: String) -> String {
    core::anchor_display_text(&anchor)
}
