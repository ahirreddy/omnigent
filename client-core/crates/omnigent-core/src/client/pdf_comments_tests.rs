//! PDF comment anchor encoding, UTF-16 offsets and display text.

use super::{PdfAnchor, PdfRect, anchor_display_text, decode_pdf_anchor, encode_pdf_anchor};
use crate::client::test_support::prelude::*;

#[test]
fn pdf_anchor_encoding_decoding_and_fallbacks() {
    let rect = |x, y, w, h| PdfRect { x, y, w, h };
    let anchor = PdfAnchor {
        page: 2,
        rects: vec![rect(0.125, 0.5, 0.25, 0.02), rect(0.1, 0.52, 0.3, 0.02)],
        text: "naïve 😀".into(),
    };
    let enc = encode_pdf_anchor(&anchor);
    let web = r#"__pdf__{"page":1,"rects":[{"x":0.1,"y":0.2,"w":0.3,"h":0.04}],"text":"Total"}"#;
    let dec = decode_pdf_anchor(web).unwrap();
    assert!(enc.anchor_content.starts_with("__pdf__{"));
    eqs! {
        (enc.start_index, enc.end_index, decode_pdf_anchor(&enc.anchor_content)) => (51_001_250, 51_001_258, Some(anchor));
        (dec.page, dec.rects.len(), decode_pdf_anchor("__pdf__{broken")) => (1, 1, None);
        (anchor_display_text(web).as_str(), anchor_display_text("  let x = 1  ").as_str(), anchor_display_text("__pdf__{broken").as_str()) => ("Total", "let x = 1", "__pdf__{broken");
    }
}
