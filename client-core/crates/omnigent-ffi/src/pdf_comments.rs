//! Comments on a PDF's selected text, anchored as the web anchors them.

pub use omnigent_core::pdf_comments::{
    EncodedPdfAnchor, PdfAnchor as PdfCommentAnchor, PdfRect as PdfCommentRect,
    anchor_display_text, decode_pdf_anchor, encode_pdf_anchor,
};
