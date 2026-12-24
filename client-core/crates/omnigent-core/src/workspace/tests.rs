//! Workspace path security, listing, previews, downloads, search, diffs, saves, and transport.

#![allow(
    clippy::string_slice,
    reason = "asserted UTF-8 byte ranges come from decoded search matches"
)]

use futures::executor::block_on;

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::AZURE_WORKSPACE_DOMAIN;
use crate::client::SessionError;
use crate::client::test_support::{
    Envelope, LOCAL, MOUNT, Reply, RouteTransport, TOKEN, body_json, connected, connected_hosted,
    envelopes, header, path_of, query_value, still_pending,
};
use crate::http::{HttpHeader, HttpResponse, TransportError};

const SESSION: &str = "207c660071e248e198c634aec763bb75";

fn fixture(name: &str) -> Envelope {
    envelopes(&format!("workspace/{name}.json"))
        .into_iter()
        .next()
        .unwrap()
}

fn response(envelope: &Envelope) -> HttpResponse {
    let Reply::Response { status, body } = &envelope.reply else {
        panic!("fixture is a transport failure");
    };
    HttpResponse {
        status: *status,
        headers: vec![HttpHeader::new("Content-Type", "application/json")],
        body: body.clone().into_bytes(),
    }
}

fn request(operation: WorkspaceOperation) -> WorkspaceRequest {
    WorkspaceRequest::new(SESSION, DEFAULT_ENVIRONMENT_ID, operation).unwrap()
}

fn exchange(
    name: &str,
    operation: WorkspaceOperation,
) -> Result<WorkspaceResponse, WorkspaceError> {
    let envelope = fixture(name);
    let req = request(operation);
    let http = req
        .build_for_endpoint(&ServerEndpoint::new(LOCAL).unwrap(), None)
        .unwrap();
    assert_eq!(path_of(&http), envelope.path, "{name}");
    req.decode(&response(&envelope))
}

fn path(raw: &str) -> WorkspacePath {
    WorkspacePath::parse(raw).unwrap()
}

#[test]
fn path_sanitization_host_base_routes_and_input_validation() {
    let host = WorkspacePath::host("/outer").unwrap();
    let file = host.join("notes.txt").unwrap();
    let root = host.parent().unwrap();
    assert!(root.is_root() && root.is_host() && !file.is_within(&WorkspacePath::root()));
    assert_eq!(file.strip_ancestor(&root), Some("outer/notes.txt"));
    assert!(WorkspacePath::host("/outer/../private").is_err());
    assert_eq!(
        WorkspacePath::parse("src/../../etc/passwd"),
        Err(PathError::Traversal)
    );

    let endpoint = ServerEndpoint::new(LOCAL).unwrap();
    for op in [
        WorkspaceOperation::ListDirectory(DirectoryQuery::first_page(root)),
        WorkspaceOperation::ReadFile(file.clone()),
        WorkspaceOperation::WriteFile(FileWrite {
            path: file.clone(),
            content: "hi".into(),
        }),
        WorkspaceOperation::DownloadFile(FileDownloadQuery {
            path: file.clone(),
            range: None,
        }),
    ] {
        let http = request(op).build_for_endpoint(&endpoint, None).unwrap();
        assert_eq!(query_value(&http, "base").as_deref(), Some("host"));
        assert!(!http.url.contains("/%2F") && !http.url.contains("/filesystem//"));
    }
    assert!(
        WorkspaceRequest::new(
            SESSION,
            DEFAULT_ENVIRONMENT_ID,
            WorkspaceOperation::FileDiff(file)
        )
        .is_err()
    );

    let encoded = request(WorkspaceOperation::ReadFile(path("a dir/100% #1?.txt")))
        .build_for_endpoint(&endpoint, None)
        .unwrap();
    assert!(
        encoded
            .url
            .ends_with("/filesystem/a%20dir/100%25%20%231%3F.txt")
    );

    for id in ["", "../x", "a/b", "a b"] {
        assert!(matches!(
            WorkspaceRequest::new(id, "default", WorkspaceOperation::ListChanges),
            Err(WorkspaceError::InvalidIdentifier { .. })
        ));
    }
    assert_eq!(
        WorkspaceRequest::new(
            SESSION,
            "default",
            WorkspaceOperation::ReadFile(WorkspacePath::root())
        ),
        Err(WorkspaceError::InvalidPath(PathError::Root))
    );
    assert!(matches!(
        WorkspaceRequest::new(
            SESSION,
            "default",
            WorkspaceOperation::SearchContent(ContentSearchQuery::new(" "))
        ),
        Err(WorkspaceError::InvalidQuery { .. })
    ));
    assert!(matches!(
        exchange(
            "recorded-file-missing",
            WorkspaceOperation::ReadFile(path("missing.txt"))
        ),
        Err(WorkspaceError::NotFound { .. })
    ));
    let dotdot = request(WorkspaceOperation::ReadFile(path("src/x")))
        .decode(&response(&fixture("recorded-file-traversal-dotdot")));
    assert!(matches!(
        dotdot,
        Err(WorkspaceError::Rejected { status: 400, .. })
    ));
}

#[test]
fn directory_listing_pagination_sorting_and_subdirectories() {
    let WorkspaceResponse::Directory(root) = exchange(
        "recorded-filesystem-root",
        WorkspaceOperation::ListDirectory(DirectoryQuery::first_page(WorkspacePath::root())),
    )
    .unwrap() else {
        panic!()
    };
    let names: Vec<_> = root.entries.iter().map(|e| e.name.as_str()).collect();
    assert_eq!(
        names,
        [
            ".git",
            ".gitignore",
            "README.md",
            "assets",
            "build.log",
            "docs",
            "src"
        ]
    );
    let mut sorted = root.entries.clone();
    sort_for_tree(&mut sorted);
    assert!(sorted[..4].iter().all(|e| e.kind == EntryKind::Directory));

    let mut after = None;
    let mut seen = Vec::new();
    for page in 1..=4 {
        let WorkspaceResponse::Directory(listing) = exchange(
            &format!("recorded-filesystem-page-{page}"),
            WorkspaceOperation::ListDirectory(DirectoryQuery {
                path: WorkspacePath::root(),
                limit: 2,
                after: after.clone(),
            }),
        )
        .unwrap() else {
            panic!()
        };
        seen.extend(listing.entries.iter().map(|e| e.name.clone()));
        after = listing.next_cursor.clone();
        assert_eq!(listing.has_more(), page < 4);
    }
    assert_eq!(seen, names);

    let WorkspaceResponse::Directory(src) = exchange(
        "recorded-filesystem-src",
        WorkspaceOperation::ListDirectory(DirectoryQuery::first_page(path("src"))),
    )
    .unwrap() else {
        panic!()
    };
    let paths: Vec<_> = src.entries.iter().map(|e| e.path.as_str()).collect();
    assert_eq!(paths, ["src/lib.rs", "src/main.rs", "src/util"]);
}

#[test]
fn chat_images_require_acknowledged_scope_and_reject_truncation() {
    let endpoint = ServerEndpoint::new(LOCAL).unwrap();
    for (scope, boundary, base) in [
        (ChatImageScope::Workspace, "workspace", None),
        (ChatImageScope::Family, "family", Some("host")),
    ] {
        let req = request(WorkspaceOperation::ReadChatImage {
            path: path("worker/chart.png"),
            scope,
        });
        let http = req.build_for_endpoint(&endpoint, None).unwrap();
        assert_eq!(query_value(&http, "scope").as_deref(), Some(boundary));
        assert_eq!(query_value(&http, "base").as_deref(), base);

        let mut answer = response(&fixture("recorded-file-binary"));
        assert!(req.decode(&answer).is_err());
        answer
            .headers
            .push(HttpHeader::new("X-Omnigent-File-Scope", "other"));
        assert!(req.decode(&answer).is_err());
        answer.headers.pop();
        answer
            .headers
            .push(HttpHeader::new("X-Omnigent-File-Scope", boundary));
        assert!(matches!(
            req.decode(&answer),
            Ok(WorkspaceResponse::File(_))
        ));
        let mut body: serde_json::Value = serde_json::from_slice(&answer.body).unwrap();
        body["truncated"] = true.into();
        answer.body = serde_json::to_vec(&body).unwrap();
        assert!(req.decode(&answer).is_err());
    }
    let op = WorkspaceOperation::ReadChatImage {
        path: path("worker/chart.png"),
        scope: ChatImageScope::Family,
    };
    assert!(WorkspaceRequest::new(SESSION, "another", op).is_err());
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn file_previews_and_media_type_precedence() {
    let limits = PreviewLimits::default();
    let WorkspaceResponse::File(text) = exchange(
        "recorded-file-text",
        WorkspaceOperation::ReadFile(path("src/main.rs")),
    )
    .unwrap() else {
        panic!()
    };
    let FilePreview::Text { preview } = text.preview(&limits) else {
        panic!()
    };
    assert_eq!(
        (preview.language, preview.line_count),
        (Some(SyntaxLanguage::Rust), 4)
    );

    let WorkspaceResponse::File(binary) = exchange(
        "recorded-file-binary",
        WorkspaceOperation::ReadFile(path("assets/logo.png")),
    )
    .unwrap() else {
        panic!()
    };
    assert!(matches!(
        binary.preview(&limits),
        FilePreview::Image {
            format: ImageFormat::Png,
            ..
        }
    ));

    let WorkspaceResponse::File(unicode) = exchange(
        "recorded-file-nonascii",
        WorkspaceOperation::ReadFile(path("docs/café notes.md")),
    )
    .unwrap() else {
        panic!()
    };
    assert!(matches!(unicode.body, FileBody::Text(_)));

    let file = |name: &str, ct: Option<&str>, body: FileBody, truncated: bool| FileContent {
        path: path(name),
        content_type: ct.map(str::to_owned),
        byte_count: 4,
        truncated,
        body,
    };
    assert!(matches!(
        file("a.pdf", None, FileBody::Text("%PDF-1.4".into()), true).preview(&limits),
        FilePreview::Pdf {
            truncated: true,
            ..
        }
    ));
    assert!(matches!(
        file("parts/b.stl", None, FileBody::Binary(vec![0, 1]), false).preview(&limits),
        FilePreview::Model {
            format: ModelFormat::Stl,
            ..
        }
    ));
    assert!(matches!(
        file(
            "out/b.xlsx",
            Some("application/zip"),
            FileBody::Binary(vec![0x50, 0x4b]),
            false
        )
        .preview(&limits),
        FilePreview::Spreadsheet {
            format: SpreadsheetFormat::Xlsx,
            ..
        }
    ));
    assert_eq!(
        file(
            "rec",
            Some("video/webm"),
            FileBody::Binary(vec![0x1a]),
            true
        )
        .preview(&limits),
        FilePreview::Video
    );
    assert!(matches!(
        file(
            "notes.pdf",
            Some("text/plain"),
            FileBody::Text("hi".into()),
            false
        )
        .preview(&limits),
        FilePreview::Text { .. }
    ));
    assert!(matches!(
        file(
            "logo.pdf",
            None,
            FileBody::Binary(b"\x89PNG\r\n\x1a\n".to_vec()),
            false
        )
        .preview(&limits),
        FilePreview::Image { .. }
    ));
    assert_eq!(
        FilePreview::before_reading(&path("rec/demo.MOV")),
        Some(FilePreview::Video)
    );
}

#[test]
fn ranged_downloads_validate_ranges_and_decode_partial_content() {
    let ranged = request(WorkspaceOperation::DownloadFile(FileDownloadQuery {
        path: path("rec/demo video.mp4"),
        range: Some(ByteRange {
            offset: 1_048_576,
            length: 1_048_576,
        }),
    }));
    let http = ranged
        .build_for_endpoint(&ServerEndpoint::new(LOCAL).unwrap(), None)
        .unwrap();
    assert_eq!(header(&http, "Range"), Some("bytes=1048576-2097151"));
    let answer = HttpResponse {
        status: 206,
        headers: vec![HttpHeader::new(
            "Content-Range",
            "bytes 1048576-1048578/5000000",
        )],
        body: b"abc".to_vec(),
    };
    let Ok(WorkspaceResponse::Download(part)) = ranged.decode(&answer) else {
        panic!()
    };
    assert_eq!(
        (part.offset, part.total_length),
        (1_048_576, Some(5_000_000))
    );
    assert!(
        WorkspaceRequest::new(
            SESSION,
            DEFAULT_ENVIRONMENT_ID,
            WorkspaceOperation::DownloadFile(FileDownloadQuery {
                path: path("a.mp4"),
                range: Some(ByteRange {
                    offset: 0,
                    length: 0
                }),
            })
        )
        .is_err()
    );
}

#[test]
fn path_and_content_search_with_utf16_regex_globs_and_errors() {
    let mut under = PathSearchQuery::new("lib");
    under.under = path("src");
    let WorkspaceResponse::PathSearch(src) = exchange(
        "recorded-search-src",
        WorkspaceOperation::SearchPaths(under),
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(src.entries[0].path.as_str(), "src/lib.rs");

    let WorkspaceResponse::ContentSearch(result) = exchange(
        "recorded-content-search",
        WorkspaceOperation::SearchContent(ContentSearchQuery::new("fixture needle")),
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(result.matches.len(), 7);
    for found in &result.matches {
        let s = usize::try_from(found.match_utf8.start).unwrap();
        let e = usize::try_from(found.match_utf8.end).unwrap();
        assert!(found.text[s..e].eq_ignore_ascii_case("fixture needle"));
    }

    let WorkspaceResponse::ContentSearch(unicode) = exchange(
        "recorded-content-search-unicode",
        WorkspaceOperation::SearchContent(ContentSearchQuery::new("needle again")),
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(
        unicode.matches[0].match_utf16,
        TextRange { start: 11, end: 23 }
    );
    assert_eq!(
        unicode.matches[0].match_utf8,
        TextRange { start: 13, end: 25 }
    );

    let mut globs = ContentSearchQuery::new("fixture needle");
    globs.include = split_globs("src/**");
    globs.exclude = split_globs("**/main.rs");
    let WorkspaceResponse::ContentSearch(filtered) = exchange(
        "recorded-content-search-globs",
        WorkspaceOperation::SearchContent(globs),
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(filtered.matches[0].path.as_str(), "src/lib.rs");

    let mut bad_regex = ContentSearchQuery::new("(unclosed");
    bad_regex.regex = true;
    assert!(matches!(
        exchange(
            "recorded-content-search-invalid-regex",
            WorkspaceOperation::SearchContent(bad_regex)
        ),
        Err(WorkspaceError::SearchFailed { .. })
    ));
    assert_eq!(
        exchange(
            "recorded-content-search-flag-off",
            WorkspaceOperation::SearchContent(ContentSearchQuery::new("fixture needle"))
        ),
        Err(WorkspaceError::ContentSearchDisabled)
    );
}

#[test]
fn changes_diffs_environments_and_session_files() {
    let WorkspaceResponse::Changes(list) =
        exchange("recorded-changes", WorkspaceOperation::ListChanges).unwrap()
    else {
        panic!()
    };
    assert_eq!(
        list.totals(),
        ChangeTotals {
            created: 1,
            modified: 2,
            deleted: 1,
            lines_added: 8,
            lines_removed: 3
        }
    );

    for (name, p, kind) in [
        (
            "recorded-diff-modified",
            "src/main.rs",
            FileChangeKind::Modified,
        ),
        (
            "recorded-diff-created",
            "src/new_file.rs",
            FileChangeKind::Added,
        ),
        (
            "recorded-diff-deleted",
            "src/util/mod.rs",
            FileChangeKind::Deleted,
        ),
    ] {
        let WorkspaceResponse::FileDiff(d) =
            exchange(name, WorkspaceOperation::FileDiff(path(p))).unwrap()
        else {
            panic!()
        };
        assert_eq!(d.diff(&DiffOptions::default()).change, kind, "{name}");
    }
    assert_eq!(
        exchange(
            "recorded-diff-unchanged",
            WorkspaceOperation::FileDiff(path(".gitignore"))
        ),
        Err(WorkspaceError::NotChanged {
            path: ".gitignore".into()
        })
    );

    let WorkspaceResponse::Environment(default) = exchange(
        "recorded-environment-default",
        WorkspaceOperation::GetEnvironment,
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(
        absolute_location(default.root.as_deref().unwrap(), &path("src/main.rs")),
        "/workspace/fixture/src/main.rs"
    );

    let WorkspaceResponse::SessionFiles(files) = exchange(
        "recorded-session-files",
        WorkspaceOperation::ListSessionFiles(SessionFilesQuery {
            limit: 20,
            after: None,
        }),
    )
    .unwrap() else {
        panic!()
    };
    assert_eq!(files.files[0].filename, "fixture-upload.txt");
}

#[test]
fn hosted_headers_errors_401_disconnect_and_transport_mapping() {
    let root = format!("https://adb-1.2.{AZURE_WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let http = request(WorkspaceOperation::ListChanges)
        .build_for_endpoint(
            &ServerEndpoint::new(&format!("{root}?o=42")).unwrap(),
            Some(&SecretString::new(TOKEN)),
        )
        .unwrap();
    assert_eq!(header(&http, "X-Databricks-Org-Id"), Some("42"));
    assert_eq!(
        header(&http, "Authorization"),
        Some(format!("Bearer {TOKEN}").as_str())
    );

    let hosted = RouteTransport::with_prefix(MOUNT, false);
    let env = fixture("recorded-file-text");
    hosted.respond(None, &format!("{MOUNT}{}", env.path), None, env.reply);
    let core = connected_hosted(hosted);
    assert_eq!(
        block_on(core.read_workspace_file(SESSION, DEFAULT_ENVIRONMENT_ID, path("src/main.rs")))
            .unwrap()
            .byte_count,
        90
    );

    let transport = RouteTransport::local();
    let route = format!("/v1/sessions/{SESSION}/resources/environments/default/changes");
    transport.respond(
        None,
        &route,
        None,
        Reply::json(
            500,
            r#"{"error":{"code":"git_status_failed","message":"timed out"}}"#,
        ),
    );
    let local = connected(transport);
    assert_eq!(
        block_on(local.workspace_changes(SESSION, DEFAULT_ENVIRONMENT_ID)),
        Err(WorkspaceError::ChangesUnavailable {
            message: "timed out".into()
        })
    );
    local
        .transport()
        .respond(None, &route, None, Reply::Fail(TransportError::Cancelled));
    assert_eq!(
        block_on(local.workspace_changes(SESSION, DEFAULT_ENVIRONMENT_ID)),
        Err(WorkspaceError::Session(SessionError::Cancelled))
    );
    local.transport().respond(
        None,
        &route,
        None,
        Reply::json(401, r#"{"error":"expired"}"#),
    );
    assert!(
        block_on(local.workspace_changes(SESSION, DEFAULT_ENVIRONMENT_ID))
            .unwrap_err()
            .ends_connection()
    );
    assert!(!local.is_connected());

    // Disconnect mid-flight discards answer.
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", &route);
    let core = connected(gated);
    let listing = request(WorkspaceOperation::ListChanges);
    let mut read = std::pin::pin!(core.workspace(&listing));
    assert!(still_pending(read.as_mut()));
    core.disconnect();
    gate.open();
    assert!(matches!(
        block_on(read),
        Err(WorkspaceError::Session(SessionError::NotConnected))
    ));
}

#[test]
fn optimistic_file_save_detects_conflicts_and_supports_forced_writes() {
    let route =
        format!("/v1/sessions/{SESSION}/resources/environments/default/filesystem/notes.md");
    let file_reply = |content: &str| {
        Reply::json(
            200,
            serde_json::json!({
                "object": "session.environment.filesystem.file_content",
                "path": "notes.md", "bytes": content.len(), "truncated": false,
                "encoding": "utf-8", "content": content,
            })
            .to_string(),
        )
    };
    let transport = RouteTransport::local();
    transport.respond(Some("GET"), &route, None, file_reply("old"));
    transport.respond(
        Some("PUT"),
        &route,
        None,
        Reply::json(
            200,
            r#"{"path":"notes.md","created":false,"bytes_written":3}"#,
        ),
    );
    let core = connected(transport);
    let save = |content: &str, base: Option<&str>| {
        block_on(core.save_workspace_file(
            SESSION,
            DEFAULT_ENVIRONMENT_ID,
            path("notes.md"),
            content.into(),
            base,
        ))
    };
    assert_eq!(
        save("new", Some("old")),
        Ok(FileSave::Saved(FileWritten {
            path: path("notes.md"),
            created: false,
            bytes_written: Some(3)
        }))
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        serde_json::json!({"content": "new", "encoding": "utf-8"})
    );

    core.transport()
        .respond(Some("GET"), &route, None, file_reply("theirs"));
    assert_eq!(
        save("mine", Some("old")),
        Ok(FileSave::Conflict {
            latest: Some("theirs".into())
        })
    );
    assert!(matches!(save("mine", None), Ok(FileSave::Saved(_))));

    core.transport().respond(
        Some("GET"),
        &route,
        None,
        Reply::json(404, r#"{"error":{"code":"not_found","message":"gone"}}"#),
    );
    assert_eq!(
        save("mine", Some("old")),
        Ok(FileSave::Conflict { latest: None })
    );

    core.transport().respond(
        Some("PUT"),
        &route,
        None,
        Reply::json(403, r#"{"error":{"message":"Read-only"}}"#),
    );
    assert_eq!(
        save("mine", None),
        Err(WorkspaceError::Forbidden {
            message: "Read-only".into()
        })
    );
}
