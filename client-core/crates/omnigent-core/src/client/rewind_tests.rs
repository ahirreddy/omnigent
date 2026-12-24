//! `/rewind`: picker prompts, rewind request/decoding, composer restoration, and safety guards.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{
    LOCAL, MOUNT, Reply, RouteTransport, body_json, cache_row, connected, connected_hosted,
    lines_after_connect, live, query_value, still_pending,
};
use super::*;
use crate::attachments::UploadState;
use crate::attachments::policy::MAX_UNCOMPRESSED_IMAGE_BYTES;
use crate::auth::endpoint::ServerEndpoint;
use crate::http::HttpHeader;

const SCRIPT: &str = "sessions/ComposerParity--RewindPromptsAndRewind.jsonl";

fn rewound(core: &ClientCore<RouteTransport>, attachments: Vec<RewindAttachment>) -> Rewound {
    Rewound {
        connection_scope: rewind_scope(&lock(&core.state), "conv_rewound").unwrap(),
        session_id: "conv_rewound".into(),
        prompt: "Add a test for the parser".into(),
        attachments,
        attachments_incomplete: false,
    }
}

fn file(file_id: Option<&str>, data: Option<&str>, filename: &str) -> RewindAttachment {
    RewindAttachment {
        is_image: false,
        file_id: file_id.map(str::to_owned),
        image_url: None,
        file_data: data.map(str::to_owned),
        filename: filename.into(),
    }
}

#[test]
fn rewind_prompts_paginates_caps_at_five_pages_and_validates() {
    let transport = RouteTransport::local();
    transport.load(SCRIPT);
    let core = connected(transport);
    let page = block_on(core.rewind_prompts("conv_a", None)).unwrap();
    let listed: Vec<_> = page
        .prompts
        .iter()
        .map(|p| (p.item_id.as_str(), p.text.as_str()))
        .collect();
    assert_eq!(
        listed,
        [
            ("msg_3", "Add a test for the parser"),
            ("msg_2", ""),
            ("msg_1", "Fix the parser\nand its tests")
        ]
    );
    assert_eq!(
        (page.prompts[0].created_at, page.older_cursor),
        (Some(1_763_460_003.0), None)
    );
    let requests = core.transport().taken().split_off(2);
    assert_eq!(
        (
            requests.len(),
            query_value(&requests[0], "order").as_deref(),
            query_value(&requests[1], "after").as_deref()
        ),
        (2, Some("desc"), Some("msg_skill"))
    );

    let transport = RouteTransport::local();
    for i in 0..=REWIND_PROMPT_PAGES {
        let body = json!({"object":"list","data":[{"id":format!("msg_{i}"),"type":"message","role":"user","content":[{"type":"input_text","text":format!("prompt {i}")}]}],"last_id":format!("msg_{i}"),"has_more":i < REWIND_PROMPT_PAGES});
        transport.enqueue(
            "GET",
            "/v1/sessions/conv_a/items",
            vec![Reply::json(200, body.to_string())],
        );
    }
    let core = connected(transport);
    let first = block_on(core.rewind_prompts("conv_a", None)).unwrap();
    assert_eq!(
        (first.prompts.len(), first.older_cursor.as_deref()),
        (REWIND_PROMPT_PAGES, Some("msg_4"))
    );
    let older = block_on(core.rewind_prompts("conv_a", first.older_cursor.as_deref())).unwrap();
    assert_eq!(
        (older.prompts[0].item_id.as_str(), older.older_cursor),
        ("msg_5", None)
    );

    core.transport().ok(
        "/v1/sessions/conv_a/items",
        r#"{"data":[],"last_id":"msg_1","has_more":true}"#,
    );
    assert_eq!(
        block_on(core.rewind_prompts("conv_a", Some("msg_1"))),
        Err(SessionError::InvalidPagination)
    );
    core.transport()
        .ok("/v1/sessions/conv_a/items", r#"{"has_more":false}"#);
    assert!(matches!(
        block_on(core.rewind_prompts("conv_a", None)),
        Err(SessionError::MalformedResponse { .. })
    ));
    assert!(matches!(
        block_on(core.rewind_prompts("../x", None)),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn rewind_session_posts_decodes_and_maps_errors() {
    let transport = RouteTransport::local();
    transport.load(SCRIPT);
    let core = connected(transport);
    let r = block_on(core.rewind_session("conv_a", "msg_3")).unwrap();
    assert_eq!(
        (
            r.session_id.as_str(),
            r.prompt.as_str(),
            r.attachments.len()
        ),
        ("conv_rewound", "Add a test for the parser", 1)
    );
    assert!(r.attachments[0].is_image && r.attachments[0].file_id.as_deref() == Some("file_new"));
    assert_eq!(
        lines_after_connect(&core),
        ["POST /v1/sessions/conv_a/rewind"]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"item_id": "msg_3"})]
    );

    let older = Rewound::from_value(&json!({"session_id": "conv_b", "prompt": "Hi"})).unwrap();
    assert!(older.attachments.is_empty() && !older.attachments_incomplete);
    let inline = Rewound::from_value(&json!({"session_id":"conv_b","prompt":"","attachments_incomplete":true,"attachments":[{"type":"input_file","file_id":null,"file_data":"data:application/pdf;base64,AAAA","filename":"a.pdf"}]})).unwrap();
    assert!(inline.attachments_incomplete && !inline.attachments[0].is_image);
    assert!(
        Rewound::from_value(&json!({"session_id": "c", "attachments": [{"type": "x"}]})).is_err()
    );

    let core = connected(RouteTransport::local());
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(core.rewind_session("conv_a", "msg_3")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());

    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/rewind",
        vec![
            Reply::json(
                400,
                r#"{"error":{"code":"invalid_input","message":"Stop the current turn first."}}"#,
            ),
            Reply::json(200, r#"{"prompt":"no id"}"#),
        ],
    );
    let core = connected(transport);
    assert!(
        matches!(block_on(core.rewind_session("conv_a", "msg_3")), Err(SessionError::Rejected { status: 400, message }) if message.contains("Stop"))
    );
    assert!(matches!(
        block_on(core.rewind_session("conv_a", "msg_3")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert!(matches!(
        block_on(core.rewind_session("conv_a", "bad id")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn restore_rewound_prompt_stages_files_and_respects_existing_draft() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("GET"),
        "/v1/sessions/conv_rewound/resources/files/file_new/content",
        None,
        Reply::Typed {
            status: 200,
            content_type: "image/png".into(),
            body: b"\x89PNG".to_vec(),
        },
    );
    let core = connected(transport);
    core.update_composer("conv_rewound", "my own words")
        .unwrap();
    let skipped = block_on(core.restore_rewound_prompt(&rewound(
        &core,
        vec![file(
            None,
            Some("data:text/plain;base64,aGVsbG8="),
            "notes.txt",
        )],
    )))
    .unwrap();
    assert!(skipped == RestoredPrompt::default() && lines_after_connect(&core).is_empty());

    core.update_composer("conv_rewound", "").unwrap();
    let image = RewindAttachment {
        is_image: true,
        ..file(Some("file_new"), None, "diagram.png")
    };
    let restored = block_on(core.restore_rewound_prompt(&rewound(
        &core,
        vec![
            image,
            file(None, Some("data:text/plain;base64,aGVsbG8="), "notes.txt"),
            file(Some("file_gone"), None, "gone.pdf"),
            file(None, Some("data:text/plain,hello"), "plain.txt"),
        ],
    )))
    .unwrap();
    assert!(restored.text_restored);
    assert_eq!(
        restored
            .unrestored
            .iter()
            .map(|m| m.filename.as_str())
            .collect::<Vec<_>>(),
        ["gone.pdf", "plain.txt"]
    );
    assert_eq!(
        core.composer_text("conv_rewound").unwrap(),
        "Add a test for the parser"
    );
    let draft = core.attachment_draft("conv_rewound").unwrap();
    let staged: Vec<_> = draft
        .items()
        .iter()
        .map(|i| (i.file().filename(), i.file().data()))
        .collect();
    assert_eq!(
        staged,
        [
            ("diagram.png", b"\x89PNG".as_slice()),
            ("notes.txt", b"hello".as_slice())
        ]
    );
}

#[test]
fn copied_opaque_files_keep_their_session_ids_on_send_and_retry() {
    const DOWNLOAD: &str = "/v1/sessions/conv_a/resources/files/file_copy/content";
    const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
    const EVENTS: &str = "/v1/sessions/conv_a/events";
    let transport = RouteTransport::local();
    transport
        .writable_session("[]")
        .respond(
            Some("GET"),
            DOWNLOAD,
            None,
            Reply::Typed {
                status: 200,
                content_type: "application/octet-stream".into(),
                body: vec![0xff, 0x00],
            },
        )
        .respond(
            Some("POST"),
            UPLOAD,
            None,
            Reply::json(201, r#"{"id":"file_inline","session_id":"conv_a"}"#),
        )
        .enqueue(
            "POST",
            EVENTS,
            vec![
                Reply::json(400, "{}"),
                Reply::json(200, r#"{"queued":true}"#),
            ],
        );
    let core = live(transport);
    let mut fork = rewound(
        &core,
        vec![
            file(Some("file_copy"), None, "archive.zip"),
            file(
                Some("unused"),
                Some("data:text/plain;base64,YQ=="),
                "inline.txt",
            ),
        ],
    );
    fork.session_id = "conv_a".into();
    fork.connection_scope = rewind_scope(&lock(&core.state), &fork.session_id).unwrap();
    assert_eq!(
        block_on(core.restore_rewound_prompt(&fork))
            .unwrap()
            .unrestored,
        []
    );

    let draft = core.attachment_draft("conv_a").unwrap();
    assert!(matches!(draft.items()[0].state(), UploadState::Uploaded(r) if r.id == "file_copy"));
    assert_eq!(draft.items()[1].state(), &UploadState::Staged);
    block_on(core.upload_attachment("conv_a", draft.items()[1].id(), "boundary")).unwrap();
    assert!(matches!(
        block_on(core.send_message("conv_a", &fork.prompt)),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    block_on(core.send_message("conv_a", &fork.prompt)).unwrap();

    let expected = json!([{"type":"input_file","file_id":"file_copy","filename":"archive.zip"},{"type":"input_file","file_id":"file_inline","filename":"inline.txt"},{"type":"input_text","text":fork.prompt}]);
    let writes = core.transport().writes();
    assert_eq!(
        (
            &body_json(&writes[1])["data"]["content"],
            &body_json(&writes[2])["data"]["content"]
        ),
        (&expected, &expected)
    );
    assert_eq!(
        lines_after_connect(&core),
        [
            format!("GET {DOWNLOAD}"),
            format!("POST {UPLOAD}"),
            format!("POST {EVENTS}"),
            format!("POST {EVENTS}")
        ]
    );
}

#[test]
fn copied_content_enforces_policy_size_and_status_bounds() {
    let policy = FilesystemAttachments {
        extensions: vec![".sample".into()],
        all_types: false,
    };
    let resp = |size: usize, len: &str| HttpResponse {
        status: 200,
        headers: vec![
            HttpHeader::new("Content-Type", "application/octet-stream"),
            HttpHeader::new("Content-Length", len),
        ],
        body: vec![0; size],
    };
    assert!(copied_file(resp(1, "1"), "model.sample", &policy).is_ok());
    assert!(copied_file(resp(1, "1"), "excluded.zip", &policy).is_err());
    assert!(
        copied_file(resp(1, "bad"), "model.sample", &policy)
            .unwrap_err()
            .contains("Content-Length")
    );
    let oversized = MAX_UNCOMPRESSED_IMAGE_BYTES + 1;
    for r in [resp(1, &oversized.to_string()), resp(oversized, "1")] {
        assert!(
            copied_file(r, "image.tiff", &policy)
                .unwrap_err()
                .contains("5 MB")
        );
    }
    for status in [302, 401, 403, 404] {
        assert_eq!(
            copied_file(
                HttpResponse {
                    status,
                    ..resp(0, "0")
                },
                "model.sample",
                &policy
            )
            .unwrap_err(),
            check_content_status(status).unwrap_err().to_string()
        );
    }
}

#[test]
fn restore_rejects_wrong_session_connection_switch_and_other_account() {
    let transport = RouteTransport::local();
    transport.load(SCRIPT);
    let path = "/v1/sessions/conv_rewound/resources/files/file_new/content";
    transport.ok(path, "data");
    let gate = transport.gate("GET", path);
    let core = connected(transport);
    let fork = block_on(core.rewind_session("conv_a", "msg_3")).unwrap();

    let mut wrong = fork.clone();
    wrong.session_id = "conv_other".into();
    assert_eq!(
        block_on(core.restore_rewound_prompt(&wrong)),
        Err(SessionError::NotConnected)
    );

    let mut pending = Box::pin(core.restore_rewound_prompt(&fork));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    block_on(core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    assert_eq!(block_on(pending), Err(SessionError::NotConnected));
    assert_eq!(
        block_on(core.restore_rewound_prompt(&fork)),
        Err(SessionError::NotConnected)
    );
    assert!(
        !core
            .attachment_draft("conv_rewound")
            .unwrap()
            .has_attachments()
    );

    let owner = connected_hosted(RouteTransport::with_prefix(MOUNT, false));
    let hosted_fork = rewound(&owner, vec![file(Some("file_copy"), None, "archive.zip")]);
    let other_t = RouteTransport::with_prefix(MOUNT, false);
    other_t.enqueue(
        "GET",
        &format!("{MOUNT}/v1/me"),
        vec![Reply::json(200, r#"{"user_id":"other","is_admin":false}"#)],
    );
    let other = connected_hosted(other_t);
    assert_eq!(
        block_on(other.restore_rewound_prompt(&hosted_fork)),
        Err(SessionError::NotConnected)
    );
    assert_eq!(lines_after_connect(&other), Vec::<String>::new());
}
