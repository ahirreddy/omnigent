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
fn rewind_prompts_and_session_contract() {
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
    assert_eq!(query_value(&reqs[0], "order").as_deref(), Some("desc"));
    assert_eq!(query_value(&reqs[1], "after").as_deref(), Some("msg_skill"));
    let r = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    assert!(r.session_id == "conv_rewound" && r.prompt == "Add a test for the parser");
    assert!(r.attachments[0].is_image && r.attachments[0].file_id.as_deref() == Some("file_new"));
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"item_id":"msg_3"}"#)
    );
    let t = RouteTransport::local();
    let pages = (0..=REWIND_PROMPT_PAGES).map(|i| {
        let more = i < REWIND_PROMPT_PAGES;
        format!(r#"{{"object":"list","data":[{{"id":"msg_{i}","type":"message","role":"user","content":[{{"type":"input_text","text":"p{i}"}}]}}],"last_id":"msg_{i}","has_more":{more}}}"#)
    });
    t.queue_ok("GET", ITEMS, pages);
    let busy = r#"{"error":{"code":"invalid_input","message":"Stop the current turn first."}}"#;
    t.queue(
        "POST",
        REWIND,
        [(400, busy), (200, r#"{"prompt":"no id"}"#)],
    );
    let c = connected(t);
    let first = run(c.rewind_prompts("conv_a", None)).unwrap();
    assert_eq!(
        (first.prompts.len(), first.older_cursor.as_deref()),
        (REWIND_PROMPT_PAGES, Some("msg_4"))
    );
    let older = run(c.rewind_prompts("conv_a", first.older_cursor.as_deref())).unwrap();
    assert!(older.prompts[0].item_id == "msg_5" && older.older_cursor.is_none());
    c.transport()
        .ok(ITEMS, r#"{"data":[],"last_id":"msg_1","has_more":true}"#);
    assert_eq!(
        run(c.rewind_prompts("conv_a", Some("msg_1"))),
        Err(E::InvalidPagination)
    );
    let r400 = run(c.rewind_session("conv_a", "msg_3"));
    assert!(matches!(r400, Err(E::Rejected { status: 400, message }) if message.contains("Stop")));
    assert!(matches!(
        run(c.rewind_session("conv_a", "msg_3")),
        Err(E::DeliveryUncertain { .. })
    ));
    cache_row(
        &c,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(run(c.rewind_session("conv_a", "msg_3")), Err(E::ReadOnly));
}

#[test]
fn restore_rewound_prompt_and_copied_files_retry() {
    let t = RouteTransport::local();
    get_typed(&t, FILE_NEW, "image/png", b"\x89PNG");
    let c = connected(t);
    c.update_composer("conv_rewound", "my own words").unwrap();
    let inline = file("", "data:text/plain;base64,aGVsbG8=", "notes.txt");
    let skip_r = rewound(&c, "conv_rewound", vec![inline.clone()]);
    assert_eq!(
        run(c.restore_rewound_prompt(&skip_r)).unwrap(),
        RestoredPrompt::default()
    );
    c.update_composer("conv_rewound", "").unwrap();
    let img = RewindAttachment {
        is_image: true,
        ..file("file_new", "", "diagram.png")
    };
    let atts = vec![img, inline, file("file_gone", "", "gone.pdf")];
    let res = run(c.restore_rewound_prompt(&rewound(&c, "conv_rewound", atts))).unwrap();
    assert!(
        res.text_restored && res.unrestored.len() == 1 && res.unrestored[0].filename == "gone.pdf"
    );
    assert_eq!(
        c.composer_text("conv_rewound").unwrap(),
        "Add a test for the parser"
    );
    let draft = c.attachment_draft("conv_rewound").unwrap();
    assert_eq!(draft.items()[0].file().filename(), "diagram.png");
    assert_eq!(draft.items()[1].file().data(), b"hello");

    let dl = "/v1/sessions/conv_a/resources/files/file_copy/content";
    let up = "/v1/sessions/conv_a/resources/files";
    let ev = "/v1/sessions/conv_a/events";
    let t = RouteTransport::local();
    t.writable_session("[]");
    get_typed(&t, dl, "application/octet-stream", &[0xff, 0x00]);
    t.on(
        "POST",
        up,
        201,
        r#"{"id":"file_inline","session_id":"conv_a"}"#,
    );
    t.queue("POST", ev, [(400, "{}"), (200, r#"{"queued":true}"#)]);
    let c = live(t);
    let f1 = file("file_copy", "", "archive.zip");
    let f2 = file("unused", "data:text/plain;base64,YQ==", "inline.txt");
    let fork = rewound(&c, "conv_a", vec![f1, f2]);
    assert_eq!(run(c.restore_rewound_prompt(&fork)).unwrap().unrestored, []);
    let draft = c.attachment_draft("conv_a").unwrap();
    assert!(matches!(draft.items()[0].state(), UploadState::Uploaded(r) if r.id == "file_copy"));
    run(c.upload_attachment("conv_a", draft.items()[1].id(), "boundary")).unwrap();
    assert!(matches!(
        run(c.send_message("conv_a", &fork.prompt)),
        Err(E::Rejected { status: 400, .. })
    ));
    run(c.send_message("conv_a", &fork.prompt)).unwrap();
    let want = json!([{"type":"input_file","file_id":"file_copy","filename":"archive.zip"},{"type":"input_file","file_id":"file_inline","filename":"inline.txt"},{"type":"input_text","text":fork.prompt}]);
    let w = c.transport().writes();
    assert_eq!(body_json(&w[1])["data"]["content"], want);
    assert_eq!(body_json(&w[2])["data"]["content"], want);
}

#[test]
fn copied_content_policy_and_restore_guards() {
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
    assert!(copied_file(resp(200, 1, "1"), "model.sample", &pol).is_ok());
    assert!(copied_file(resp(200, 1, "1"), "excluded.zip", &pol).is_err());
    let over = MAX_UNCOMPRESSED_IMAGE_BYTES + 1;
    let err_sz = copied_file(resp(200, 1, &over.to_string()), "image.tiff", &pol).unwrap_err();
    assert!(err_sz.contains("5 MB"));
    let t = RouteTransport::local();
    t.load(SCRIPT).ok(FILE_NEW, "data");
    let gate = t.gate("GET", FILE_NEW);
    let c = connected(t);
    let fork = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let wrong = Rewound {
        session_id: "conv_other".into(),
        ..fork.clone()
    };
    assert_eq!(run(c.restore_rewound_prompt(&wrong)), Err(E::NotConnected));
    let mut pending = Box::pin(c.restore_rewound_prompt(&fork));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    assert_eq!(run(pending), Err(E::NotConnected));
    let owner = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let hosted_fork = rewound(&owner, "conv_rewound", vec![file("file_copy", "", "a.zip")]);
    let other_t = RouteTransport::with_prefix(MOUNT, false);
    other_t.queue_ok(
        "GET",
        &format!("{MOUNT}/v1/me"),
        [r#"{"user_id":"other","is_admin":false}"#],
    );
    let other = connected_hosted(other_t);
    assert_eq!(
        run(other.restore_rewound_prompt(&hosted_fork)),
        Err(E::NotConnected)
    );
    assert_eq!(lines_after_connect(&other).len(), 0);
}
