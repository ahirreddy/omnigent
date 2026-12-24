//! PDF comment anchor encoding, UTF-16 offsets and display text.

use super::{PdfAnchor, PdfRect, anchor_display_text, decode_pdf_anchor, encode_pdf_anchor};

#[test]
fn pdf_anchor_encoding_decoding_and_fallbacks() {
    let rect = |x, y, w, h| PdfRect { x, y, w, h };
    let rects = vec![rect(0.125, 0.5, 0.25, 0.02), rect(0.1, 0.52, 0.3, 0.02)];
    let anchor = PdfAnchor {
        page: 2,
        rects,
        text: "naïve 😀".into(),
    };
    let enc = encode_pdf_anchor(&anchor);
    assert!(enc.start_index == 51_001_250 && enc.end_index == 51_001_258);
    assert!(enc.anchor_content.starts_with("__pdf__{"));
    assert_eq!(decode_pdf_anchor(&enc.anchor_content), Some(anchor));
    let web = r#"__pdf__{"page":1,"rects":[{"x":0.1,"y":0.2,"w":0.3,"h":0.04}],"text":"Total"}"#;
    let dec = decode_pdf_anchor(web).unwrap();
    assert!(dec.page == 1 && dec.rects.len() == 1 && decode_pdf_anchor("__pdf__{broken").is_none());
    for (raw, want) in [
        (web, "Total"),
        ("  let x = 1  ", "let x = 1"),
        ("__pdf__{broken", "__pdf__{broken"),
    ] {
        assert_eq!(anchor_display_text(raw), want);
    }
}
