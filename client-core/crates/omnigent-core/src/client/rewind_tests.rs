//! `/rewind`: picker prompts, rewind request/decoding, composer restoration, and safety guards.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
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
use crate::testing::{asserts, chk, eqs};
use serde_json::json;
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
    t.respond(
        Some("GET"),
        path,
        None,
        Reply::Typed {
            status: 200,
            content_type: ct.into(),
            body: body.to_vec(),
        },
    );
}

#[test]
fn rewind_prompts_and_session_contract() {
    let t = RouteTransport::local();
    t.load(SCRIPT);
    let c = connected(t);
    let page = run(c.rewind_prompts("conv_a", None)).unwrap();
    let reqs = c.transport().taken().split_off(2);
    let r = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let t2 = RouteTransport::local();
    let pages = (0..=REWIND_PROMPT_PAGES).map(|i| format!(r#"{{"object":"list","data":[{{"id":"msg_{i}","type":"message","role":"user","content":[{{"type":"input_text","text":"p{i}"}}]}}],"last_id":"msg_{i}","has_more":{}}}"#, i < REWIND_PROMPT_PAGES));
    t2.queue_ok("GET", ITEMS, pages);
    t2.queue(
        "POST",
        REWIND,
        [
            (
                400,
                r#"{"error":{"code":"invalid_input","message":"Stop the current turn first."}}"#,
            ),
            (200, r#"{"prompt":"no id"}"#),
        ],
    );
    let c2 = connected(t2);
    let first = run(c2.rewind_prompts("conv_a", None)).unwrap();
    let older = run(c2.rewind_prompts("conv_a", first.older_cursor.as_deref())).unwrap();
    c2.transport()
        .ok(ITEMS, r#"{"data":[],"last_id":"msg_1","has_more":true}"#);
    let (bad_pg, r400, r_unc) = (
        run(c2.rewind_prompts("conv_a", Some("msg_1"))),
        run(c2.rewind_session("conv_a", "msg_3")),
        run(c2.rewind_session("conv_a", "msg_3")),
    );
    cache_row(
        &c2,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    asserts! { page.older_cursor.is_none(); r.attachments[0].is_image; older.older_cursor.is_none(); }
    chk! { r400 => Err(E::Rejected { status: 400, message }) if message.contains("Stop"); r_unc => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        page.prompts.iter().map(|p| (p.item_id.as_str(), p.text.as_str())).collect::<Vec<_>>() => [("msg_3", "Add a test for the parser"), ("msg_2", ""), ("msg_1", "Fix the parser\nand its tests")];
        (page.prompts[0].created_at, query_value(&reqs[0], "order").as_deref(), query_value(&reqs[1], "after").as_deref()) => (Some(1_763_460_003.0), Some("desc"), Some("msg_skill"));
        (r.session_id.as_str(), r.prompt.as_str(), r.attachments[0].file_id.as_deref(), c.transport().last_body()) => ("conv_rewound", "Add a test for the parser", Some("file_new"), json_str(r#"{"item_id":"msg_3"}"#));
        (first.prompts.len(), first.older_cursor.as_deref(), older.prompts[0].item_id.as_str(), bad_pg, run(c2.rewind_session("conv_a", "msg_3"))) => (REWIND_PROMPT_PAGES, Some("msg_4"), "msg_5", Err(E::InvalidPagination), Err(E::ReadOnly));
    }
}

#[test]
fn restore_rewound_prompt_and_copied_files_retry() {
    let t = RouteTransport::local();
    get_typed(&t, FILE_NEW, "image/png", b"\x89PNG");
    let c = connected(t);
    c.update_composer("conv_rewound", "my own words").unwrap();
    let inline = file("", "data:text/plain;base64,aGVsbG8=", "notes.txt");
    let skipped =
        run(c.restore_rewound_prompt(&rewound(&c, "conv_rewound", vec![inline.clone()]))).unwrap();
    c.update_composer("conv_rewound", "").unwrap();
    let img = RewindAttachment {
        is_image: true,
        ..file("file_new", "", "diagram.png")
    };
    let res = run(c.restore_rewound_prompt(&rewound(
        &c,
        "conv_rewound",
        vec![img, inline, file("file_gone", "", "gone.pdf")],
    )))
    .unwrap();
    let draft = c.attachment_draft("conv_rewound").unwrap();
    let t2 = RouteTransport::local();
    t2.writable_session("[]");
    get_typed(
        &t2,
        "/v1/sessions/conv_a/resources/files/file_copy/content",
        "application/octet-stream",
        &[0xff, 0x00],
    );
    t2.on(
        "POST",
        "/v1/sessions/conv_a/resources/files",
        201,
        r#"{"id":"file_inline","session_id":"conv_a"}"#,
    )
    .queue(
        "POST",
        "/v1/sessions/conv_a/events",
        [(400, "{}"), (200, r#"{"queued":true}"#)],
    );
    let c2 = live(t2);
    let fork = rewound(
        &c2,
        "conv_a",
        vec![
            file("file_copy", "", "archive.zip"),
            file("unused", "data:text/plain;base64,YQ==", "inline.txt"),
        ],
    );
    let res2 = run(c2.restore_rewound_prompt(&fork)).unwrap();
    let d2 = c2.attachment_draft("conv_a").unwrap();
    run(c2.upload_attachment("conv_a", d2.items()[1].id(), "boundary")).unwrap();
    let s400 = run(c2.send_message("conv_a", &fork.prompt));
    run(c2.send_message("conv_a", &fork.prompt)).unwrap();
    let want = json!([{"type":"input_file","file_id":"file_copy","filename":"archive.zip"},{"type":"input_file","file_id":"file_inline","filename":"inline.txt"},{"type":"input_text","text":fork.prompt}]);
    let w = c2.transport().writes();
    asserts! { res.text_restored; res2.unrestored.is_empty(); }
    chk! { d2.items()[0].state() => UploadState::Uploaded(r) if r.id == "file_copy"; s400 => Err(E::Rejected { status: 400, .. }); }
    eqs! {
        (skipped, res.unrestored.len(), res.unrestored[0].filename.as_str(), c.composer_text("conv_rewound").unwrap().as_str()) => (RestoredPrompt::default(), 1, "gone.pdf", "Add a test for the parser");
        (draft.items()[0].file().filename(), draft.items()[1].file().data()) => ("diagram.png", &b"hello"[..]);
        (body_json(&w[1])["data"]["content"].clone(), body_json(&w[2])["data"]["content"].clone()) => (want.clone(), want);
    }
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
    let t = RouteTransport::local();
    t.load(SCRIPT).ok(FILE_NEW, "data");
    let gate = t.gate("GET", FILE_NEW);
    let c = connected(t);
    let fork = run(c.rewind_session("conv_a", "msg_3")).unwrap();
    let wrong_res = run(c.restore_rewound_prompt(&Rewound {
        session_id: "conv_other".into(),
        ..fork.clone()
    }));
    let mut pending = Box::pin(c.restore_rewound_prompt(&fork));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    run(c.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    let owner = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let hosted_fork = rewound(&owner, "conv_rewound", vec![file("file_copy", "", "a.zip")]);
    let other_t = RouteTransport::with_prefix(MOUNT, false);
    other_t.queue_ok(
        "GET",
        &format!("{MOUNT}/v1/me"),
        [r#"{"user_id":"other","is_admin":false}"#],
    );
    let other = connected_hosted(other_t);
    let other_res = run(other.restore_rewound_prompt(&hosted_fork));
    asserts! {
        copied_file(resp(200, 1, "1"), "model.sample", &pol).is_ok(); copied_file(resp(200, 1, "1"), "excluded.zip", &pol).is_err();
        copied_file(resp(200, 1, &(MAX_UNCOMPRESSED_IMAGE_BYTES + 1).to_string()), "image.tiff", &pol).unwrap_err().contains("5 MB");
        lines_after_connect(&other).is_empty();
    }
    eqs! { (wrong_res, run(pending), other_res) => (Err(E::NotConnected), Err(E::NotConnected), Err(E::NotConnected)); }
}
