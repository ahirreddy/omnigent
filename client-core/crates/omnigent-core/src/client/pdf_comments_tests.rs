//! PDF comment anchor encoding, UTF-16 offsets and display text.

use super::{PdfAnchor, PdfRect, anchor_display_text, decode_pdf_anchor, encode_pdf_anchor};

fn anchor() -> PdfAnchor {
    PdfAnchor {
        page: 2,
        rects: vec![
            PdfRect {
                x: 0.125,
                y: 0.5,
                w: 0.25,
                h: 0.02,
            },
            PdfRect {
                x: 0.1,
                y: 0.52,
                w: 0.3,
                h: 0.02,
            },
        ],
        text: "naïve 😀".into(),
    }
}

#[test]
fn selection_encodes_with_utf16_offsets_and_round_trips() {
    let encoded = encode_pdf_anchor(&anchor());
    assert_eq!(encoded.start_index, 51_001_250);
    assert_eq!(encoded.end_index, 51_001_250 + 8);
    assert!(encoded.anchor_content.starts_with("__pdf__{"));
    assert_eq!(decode_pdf_anchor(&encoded.anchor_content), Some(anchor()));
}

#[test]
fn web_anchor_decodes_and_falls_back_on_malformed_or_plain_text() {
    let web = r#"__pdf__{"page":1,"rects":[{"x":0.1,"y":0.2,"w":0.3,"h":0.04}],"text":"Total"}"#;
    let decoded = decode_pdf_anchor(web).unwrap();
    assert_eq!((decoded.page, decoded.rects.len()), (1, 1));
    assert_eq!(anchor_display_text(web), "Total");
    assert_eq!(anchor_display_text("  let x = 1  "), "let x = 1");
    assert_eq!(decode_pdf_anchor("__pdf__{broken"), None);
    assert_eq!(anchor_display_text("__pdf__{broken"), "__pdf__{broken");
}
