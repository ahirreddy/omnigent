//! `/rewind`: picker prompts, rewind request/decoding, composer restoration, and safety guards.

use serde_json::json;

use super::super::SessionError as E;
use super::super::test_support::{
    LOCAL, MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted,
    json_str, lines_after_connect, live, query_value, run, still_pending,
};
use super::*;
use crate::attachments::UploadState;
use crate::attachments::policy::MAX_UNCOMPRESSED_IMAGE_BYTES;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::HttpHeader;

type Core = ClientCore<RouteTransport>;

const SCRIPT: &str = "sessions/ComposerParity--RewindPromptsAndRewind.jsonl";
const ITEMS: &str = "/v1/sessions/conv_a/items";
const REWIND: &str = "/v1/sessions/conv_a/rewind";
const FILE_NEW: &str = "/v1/sessions/conv_rewound/resources/files/file_new/content";

fn opt(s: &str) -> Option<String> {
    (!s.is_empty()).then(|| s.to_owned())
}
fn rewound(c: &Core, id: &str, attachments: Vec<RewindAttachment>) -> Rewound {
    Rewound {
        connection_scope: rewind_scope(&lock(&c.state), id).unwrap(),
        session_id: id.into(),
        prompt: "Add a test for the parser".into(),
        attachments,
        attachments_incomplete: false,
    }
}
fn file(fid: &str, data: &str, filename: &str) -> RewindAttachment {
    RewindAttachment {
        is_image: false,
        file_id: opt(fid),
        image_url: None,
        file_data: opt(data),
        filename: filename.into(),
    }
}
fn get_typed(t: &RouteTransport, path: &str, ct: &str, body: &[u8]) {
    let reply = Reply::Typed {
        status: 200,
        content_type: ct.into(),
        body: body.to_vec(),
    };
    t.respond(Some("GET"), path, None, reply);
}

#[test]
fn rewind_prompts_paginates_caps_at_five_pages_and_validates() {
    let t = RouteTransport::local();
    t.load(SCRIPT);
    let c = connected(t);
    let page = run(c.rewind_prompts("conv_a", None)).unwrap();
    let listed: Vec<_> = page
        .prompts
        .iter()
        .map(|p| (p.item_id.as_str(), p.text.as_str()))
        .collect();
    let want = [
        ("msg_3", "Add a test for the parser"),
        ("msg_2", ""),
        ("msg_1", "Fix the parser\nand its tests"),
    ];
    assert_eq!(listed, want);
    assert!(page.prompts[0].created_at == Some(1_763_460_003.0) && page.older_cursor.is_none());
    let reqs = c.transport().taken().split_off(2);
    assert!(reqs.len() == 2 && query_value(&reqs[0], "order").as_deref() == Some("desc"));
    assert_eq!(query_value(&reqs[1], "after").as_deref(), Some("msg_skill"));
    let t = RouteTransport::local();
    let pages = (0..=REWIND_PROMPT_PAGES).map(|i| {
        let more = i < REWIND_PROMPT_PAGES;
        format!(r#"{{"object":"list","data":[{{"id":"msg_{i}","type":"message","role":"user","content":[{{"type":"input_text","text":"prompt {i}"}}]}}],"last_id":"msg_{i}","has_more":{more}}}"#)
    });
    t.queue_ok("GET", ITEMS, pages);
    let c = connected(t);
    let tr = c.transport();
    let p = |cur| run(c.rewind_prompts("conv_a", cur));
    let first = p(None).unwrap();
    assert_eq!(first.prompts.len(), REWIND_PROMPT_PAGES);
    assert_eq!(first.older_cursor.as_deref(), Some("msg_4"));
    let older = p(first.older_cursor.as_deref()).unwrap();
    assert!(older.prompts[0].item_id == "msg_5" && older.older_cursor.is_none());
    tr.ok(ITEMS, r#"{"data":[],"last_id":"msg_1","has_more":true}"#);
    assert_eq!(p(Some("msg_1")), Err(E::InvalidPagination));
    tr.ok(ITEMS, r#"{"has_more":false}"#);
    assert!(matches!(p(None), Err(E::MalformedResponse { .. })));
    let bad = run(c.rewind_prompts("../x", None));
    assert!(matches!(bad, Err(E::InvalidIdentifier { .. })));
}

#[test]
fn rewind_session_posts_decodes_and_maps_errors() {
    let t = RouteTransport::local();
    t.load(SCRIPT);
    let c = connected(t);
    let r = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    assert!(r.session_id == "conv_rewound" && r.attachments.len() == 1);
    assert_eq!(r.prompt, "Add a test for the parser");
    assert!(r.attachments[0].is_image && r.attachments[0].file_id.as_deref() == Some("file_new"));
    assert_eq!(lines_after_connect(&c), [format!("POST {REWIND}")]);
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"item_id":"msg_3"}"#)
    );
    let older = Rewound::from_value(&json_str(r#"{"session_id":"conv_b","prompt":"Hi"}"#)).unwrap();
    assert_eq!(older.attachments.len(), 0);
    assert!(!older.attachments_incomplete);
    let raw = r#"{"session_id":"conv_b","prompt":"","attachments_incomplete":true,"attachments":[{"type":"input_file","file_id":null,"file_data":"data:application/pdf;base64,AAAA","filename":"a.pdf"}]}"#;
    let inline = Rewound::from_value(&json_str(raw)).unwrap();
    assert!(inline.attachments_incomplete && !inline.attachments[0].is_image);
    let bad = json_str(r#"{"session_id":"c","attachments":[{"type":"x"}]}"#);
    assert!(Rewound::from_value(&bad).is_err());
    let c = connected(RouteTransport::local());
    let ro = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#;
    cache_row(&c, ro);
    assert_eq!(run(c.rewind_session("conv_a", "msg_3")), Err(E::ReadOnly));
    assert_eq!(lines_after_connect(&c).len(), 0);
    let t = RouteTransport::local();
    let busy = r#"{"error":{"code":"invalid_input","message":"Stop the current turn first."}}"#;
    t.queue(
        "POST",
        REWIND,
        [(400, busy), (200, r#"{"prompt":"no id"}"#)],
    );
    let c = connected(t);
    let rw = |id| run(c.rewind_session("conv_a", id));
    let r400 = rw("msg_3");
    assert!(matches!(r400, Err(E::Rejected { status: 400, message }) if message.contains("Stop")));
    assert!(matches!(rw("msg_3"), Err(E::DeliveryUncertain { .. })));
    assert!(matches!(rw("bad id"), Err(E::InvalidIdentifier { .. })));
}

#[test]
fn restore_rewound_prompt_stages_files_and_respects_existing_draft() {
    let t = RouteTransport::local();
    get_typed(&t, FILE_NEW, "image/png", b"\x89PNG");
    let c = connected(t);
    c.update_composer("conv_rewound", "my own words").unwrap();
    let inline = file("", "data:text/plain;base64,aGVsbG8=", "notes.txt");
    let skip =
        run(c.restore_rewound_prompt(&rewound(&c, "conv_rewound", vec![inline.clone()]))).unwrap();
    assert_eq!(skip, RestoredPrompt::default());
    assert_eq!(lines_after_connect(&c).len(), 0);
    c.update_composer("conv_rewound", "").unwrap();
    let img = RewindAttachment {
        is_image: true,
        ..file("file_new", "", "diagram.png")
    };
    let atts = vec![
        img,
        inline,
        file("file_gone", "", "gone.pdf"),
        file("", "data:text/plain,hello", "plain.txt"),
    ];
    let res = run(c.restore_rewound_prompt(&rewound(&c, "conv_rewound", atts))).unwrap();
    assert!(res.text_restored);
    let missed: Vec<_> = res.unrestored.iter().map(|m| m.filename.as_str()).collect();
    assert_eq!(missed, ["gone.pdf", "plain.txt"]);
    let txt = c.composer_text("conv_rewound").unwrap();
    assert_eq!(txt, "Add a test for the parser");
    let draft = c.attachment_draft("conv_rewound").unwrap();
    let staged: Vec<_> = draft
        .items()
        .iter()
        .map(|i| (i.file().filename(), i.file().data()))
        .collect();
    assert_eq!(staged[0], ("diagram.png", b"\x89PNG".as_slice()));
    assert_eq!(staged[1], ("notes.txt", b"hello".as_slice()));
}

#[test]
fn copied_opaque_files_keep_their_session_ids_on_send_and_retry() {
    const DL: &str = "/v1/sessions/conv_a/resources/files/file_copy/content";
    const UP: &str = "/v1/sessions/conv_a/resources/files";
    const EV: &str = "/v1/sessions/conv_a/events";
    let t = RouteTransport::local();
    t.writable_session("[]");
    get_typed(&t, DL, "application/octet-stream", &[0xff, 0x00]);
    let up_body = r#"{"id":"file_inline","session_id":"conv_a"}"#;
    t.on("POST", UP, 201, up_body);
    t.queue("POST", EV, [(400, "{}"), (200, r#"{"queued":true}"#)]);
    let c = live(t);
    let f1 = file("file_copy", "", "archive.zip");
    let f2 = file("unused", "data:text/plain;base64,YQ==", "inline.txt");
    let fork = rewound(&c, "conv_a", vec![f1, f2]);
    assert_eq!(run(c.restore_rewound_prompt(&fork)).unwrap().unrestored, []);
    let draft = c.attachment_draft("conv_a").unwrap();
    assert!(matches!(draft.items()[0].state(), UploadState::Uploaded(r) if r.id == "file_copy"));
    assert_eq!(draft.items()[1].state(), &UploadState::Staged);
    run(c.upload_attachment("conv_a", draft.items()[1].id(), "boundary")).unwrap();
    let send = || run(c.send_message("conv_a", &fork.prompt));
    assert!(matches!(send(), Err(E::Rejected { status: 400, .. })));
    send().unwrap();
    let want = json!([{"type":"input_file","file_id":"file_copy","filename":"archive.zip"},{"type":"input_file","file_id":"file_inline","filename":"inline.txt"},{"type":"input_text","text":fork.prompt}]);
    let w = c.transport().writes();
    assert_eq!(body_json(&w[1])["data"]["content"], want);
    assert_eq!(body_json(&w[2])["data"]["content"], want);
    let got_lines = lines_after_connect(&c).join(" ");
    assert_eq!(got_lines, format!("GET {DL} POST {UP} POST {EV} POST {EV}"));
}

#[test]
fn copied_content_policy_and_restore_connection_guards() {
    let pol = FilesystemAttachments {
        extensions: vec![".sample".into()],
        all_types: false,
    };
    let resp = |status: u16, size: usize, len: &str| HttpResponse {
        status,
        headers: vec![
            HttpHeader::new("Content-Type", "application/octet-stream"),
            HttpHeader::new("Content-Length", len),
        ],
        body: vec![0; size],
    };
    let cf = |r, name| copied_file(r, name, &pol);
    assert!(cf(resp(200, 1, "1"), "model.sample").is_ok());
    assert!(cf(resp(200, 1, "1"), "excluded.zip").is_err());
    assert!(
        cf(resp(200, 1, "bad"), "model.sample")
            .unwrap_err()
            .contains("Content-Length")
    );
    let over = MAX_UNCOMPRESSED_IMAGE_BYTES + 1;
    for r in [resp(200, 1, &over.to_string()), resp(200, over, "1")] {
        assert!(cf(r, "image.tiff").unwrap_err().contains("5 MB"));
    }
    for st in [302, 401, 403, 404] {
        let got = cf(resp(st, 0, "0"), "model.sample").unwrap_err();
        assert_eq!(got, check_content_status(st).unwrap_err().to_string());
    }
    let t = RouteTransport::local();
    t.load(SCRIPT).ok(FILE_NEW, "data");
    let gate = t.gate("GET", FILE_NEW);
    let c = connected(t);
    let fork = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let restore = |core: &Core, r: &Rewound| run(core.restore_rewound_prompt(r));
    let wrong = Rewound {
        session_id: "conv_other".into(),
        ..fork.clone()
    };
    assert_eq!(restore(&c, &wrong), Err(E::NotConnected));
    let mut pending = Box::pin(c.restore_rewound_prompt(&fork));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    assert!(run(pending) == Err(E::NotConnected) && restore(&c, &fork) == Err(E::NotConnected));
    assert!(
        !c.attachment_draft("conv_rewound")
            .unwrap()
            .has_attachments()
    );
    let owner = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let hosted_fork = rewound(
        &owner,
        "conv_rewound",
        vec![file("file_copy", "", "archive.zip")],
    );
    let other_t = RouteTransport::with_prefix(MOUNT, false);
    let other_me = r#"{"user_id":"other","is_admin":false}"#;
    other_t.queue_ok("GET", &format!("{MOUNT}/v1/me"), [other_me]);
    let other = connected_hosted(other_t);
    assert_eq!(restore(&other, &hosted_fork), Err(E::NotConnected));
    assert_eq!(lines_after_connect(&other).len(), 0);
}
