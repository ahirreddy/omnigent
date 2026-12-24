//! Workspace path security, listing, previews, downloads, search, diffs, saves, and transport.

#![allow(
    clippy::string_slice,
    reason = "asserted UTF-8 byte ranges come from decoded search matches"
)]

use std::fmt::Debug;

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::AZURE_WORKSPACE_DOMAIN;
use crate::client::test_support::{
    Envelope, LOCAL, MOUNT, Reply, RouteTransport, TOKEN, connected, connected_hosted, envelopes,
    header, json_str, path_of, query_value, run, still_pending,
};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use WorkspaceOperation as Op;

const SESSION: &str = "207c660071e248e198c634aec763bb75";

fn chk(val: &impl Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}

fn fixture(name: &str) -> Envelope {
    envelopes(&format!("workspace/{name}.json")).remove(0)
}

fn response(env: &Envelope) -> HttpResponse {
    let Reply::Response { status, body } = &env.reply else {
        panic!("transport failure")
    };
    let headers = vec![HttpHeader::new("Content-Type", "application/json")];
    let bytes = body.clone().into_bytes();
    HttpResponse {
        status: *status,
        headers,
        body: bytes,
    }
}

fn req(op: Op) -> WorkspaceRequest {
    WorkspaceRequest::new(SESSION, DEFAULT_ENVIRONMENT_ID, op).unwrap()
}

fn http_of(op: Op) -> HttpRequest {
    let ep = ServerEndpoint::new(LOCAL).unwrap();
    req(op).build_for_endpoint(&ep, None).unwrap()
}

fn ex(name: &str, op: Op) -> Result<WorkspaceResponse, WorkspaceError> {
    let env = fixture(name);
    let r = req(op);
    assert_eq!(path_of(&http_of(r.operation().clone())), env.path, "{name}");
    r.decode(&response(&env))
}

fn path(raw: &str) -> WorkspacePath {
    WorkspacePath::parse(raw).unwrap()
}

fn dl(p: WorkspacePath, range: Option<(u64, u64)>) -> Op {
    let range = range.map(|(offset, length)| ByteRange { offset, length });
    Op::DownloadFile(FileDownloadQuery { path: p, range })
}

fn dir(name: &str, q: DirectoryQuery) -> DirectoryPage {
    let WorkspaceResponse::Directory(p) = ex(name, Op::ListDirectory(q)).unwrap() else {
        panic!()
    };
    p
}

fn file_ex(name: &str, raw: &str) -> FileContent {
    let WorkspaceResponse::File(f) = ex(name, Op::ReadFile(path(raw))).unwrap() else {
        panic!()
    };
    f
}

fn search_ex(name: &str, q: ContentSearchQuery) -> ContentSearchResult {
    let WorkspaceResponse::ContentSearch(r) = ex(name, Op::SearchContent(q)).unwrap() else {
        panic!()
    };
    r
}

#[test]
fn path_sanitization_host_base_routes_and_input_validation() {
    let host = WorkspacePath::host("/outer").unwrap();
    let file = host.join("notes.txt").unwrap();
    let root = host.parent().unwrap();
    assert!(root.is_root() && root.is_host() && !file.is_within(&WorkspacePath::root()));
    assert_eq!(file.strip_ancestor(&root), Some("outer/notes.txt"));
    assert!(WorkspacePath::host("/outer/../private").is_err());
    let trav = WorkspacePath::parse("src/../../etc/passwd");
    assert_eq!(trav, Err(PathError::Traversal));
    let w = FileWrite {
        path: file.clone(),
        content: "hi".into(),
    };
    let list = Op::ListDirectory(DirectoryQuery::first_page(root));
    for op in [
        list,
        Op::ReadFile(file.clone()),
        Op::WriteFile(w),
        dl(file.clone(), None),
    ] {
        let http = http_of(op);
        assert_eq!(query_value(&http, "base").as_deref(), Some("host"));
        assert!(!http.url.contains("/%2F") && !http.url.contains("/filesystem//"));
    }
    assert!(WorkspaceRequest::new(SESSION, "default", Op::FileDiff(file)).is_err());
    let enc = http_of(Op::ReadFile(path("a dir/100% #1?.txt"))).url;
    assert!(enc.ends_with("/filesystem/a%20dir/100%25%20%231%3F.txt"));
    for id in ["", "../x", "a/b", "a b"] {
        let r = WorkspaceRequest::new(id, "default", Op::ListChanges);
        chk(&r, "InvalidIdentifier");
    }
    let root_r = WorkspaceRequest::new(SESSION, "default", Op::ReadFile(WorkspacePath::root()));
    assert_eq!(root_r, Err(WorkspaceError::InvalidPath(PathError::Root)));
    let bq = Op::SearchContent(ContentSearchQuery::new(" "));
    let bad_q = WorkspaceRequest::new(SESSION, "default", bq);
    chk(&bad_q, "InvalidQuery");
    let miss = ex("recorded-file-missing", Op::ReadFile(path("missing.txt")));
    chk(&miss, "NotFound");
    let env = fixture("recorded-file-traversal-dotdot");
    let dotdot = req(Op::ReadFile(path("src/x"))).decode(&response(&env));
    chk(&dotdot, "Rejected { status: 400");
}

#[test]
fn directory_listing_and_chat_images() {
    let first = DirectoryQuery::first_page(WorkspacePath::root());
    let root = dir("recorded-filesystem-root", first);
    let names: Vec<_> = root.entries.iter().map(|e| e.name.as_str()).collect();
    let want = ".git,.gitignore,README.md,assets,build.log,docs,src";
    assert_eq!(names.join(","), want);
    let mut sorted = root.entries.clone();
    sort_for_tree(&mut sorted);
    assert!(sorted[..4].iter().all(|e| e.kind == EntryKind::Directory));
    let (mut after, mut seen) = (None, Vec::new());
    for page in 1..=4 {
        let q = DirectoryQuery {
            path: WorkspacePath::root(),
            limit: 2,
            after,
        };
        let listing = dir(&format!("recorded-filesystem-page-{page}"), q);
        assert_eq!(listing.has_more(), page < 4);
        seen.extend(listing.entries.into_iter().map(|e| e.name));
        after = listing.next_cursor;
    }
    assert_eq!(seen, names);
    let sq = DirectoryQuery::first_page(path("src"));
    let src = dir("recorded-filesystem-src", sq);
    let paths: Vec<_> = src.entries.iter().map(|e| e.path.as_str()).collect();
    assert_eq!(paths, ["src/lib.rs", "src/main.rs", "src/util"]);
    for (scope, boundary, base) in [
        (ChatImageScope::Workspace, "workspace", None),
        (ChatImageScope::Family, "family", Some("host")),
    ] {
        let op = Op::ReadChatImage {
            path: path("worker/chart.png"),
            scope,
        };
        let (r, http) = (req(op.clone()), http_of(op));
        assert_eq!(query_value(&http, "scope").as_deref(), Some(boundary));
        assert_eq!(query_value(&http, "base").as_deref(), base);
        let mut ans = response(&fixture("recorded-file-binary"));
        assert!(r.decode(&ans).is_err());
        ans.headers
            .push(HttpHeader::new("X-Omnigent-File-Scope", "other"));
        assert!(r.decode(&ans).is_err());
        ans.headers.pop();
        ans.headers
            .push(HttpHeader::new("X-Omnigent-File-Scope", boundary));
        chk(&r.decode(&ans), "Ok(File(");
        let mut body: serde_json::Value = serde_json::from_slice(&ans.body).unwrap();
        body["truncated"] = true.into();
        ans.body = serde_json::to_vec(&body).unwrap();
        assert!(r.decode(&ans).is_err());
    }
    let op = Op::ReadChatImage {
        path: path("worker/chart.png"),
        scope: ChatImageScope::Family,
    };
    assert!(WorkspaceRequest::new(SESSION, "another", op).is_err());
}

#[test]
fn file_previews_and_ranged_downloads() {
    let lim = PreviewLimits::default();
    let txt_p = file_ex("recorded-file-text", "src/main.rs").preview(&lim);
    chk(&txt_p, "Text {|language: Some(Rust)|line_count: 4");
    let bin_p = file_ex("recorded-file-binary", "assets/logo.png").preview(&lim);
    chk(&bin_p, "Image {|format: Png");
    let uni = file_ex("recorded-file-nonascii", "docs/café notes.md").body;
    chk(&uni, "Text(");
    let cases: [(&str, &str, &[u8], &str); 6] = [
        ("a.pdf", "", b"%PDF-1.4", "Pdf {|truncated: true"),
        ("parts/b.stl", "", &[0, 1], "Model {|format: Stl"),
        ("out/b.xlsx", "application/zip", b"PK", "format: Xlsx"),
        ("rec", "video/webm", &[0x1a], "Video"),
        ("notes.pdf", "text/plain", b"hi", "Text {"),
        ("logo.pdf", "", b"\x89PNG\r\n\x1a\n", "Image {"),
    ];
    for (name, ct, raw, want) in cases {
        let body = if matches!(name, "a.pdf" | "notes.pdf") {
            FileBody::Text(std::str::from_utf8(raw).unwrap().into())
        } else {
            FileBody::Binary(raw.to_vec())
        };
        let content_type = (!ct.is_empty()).then(|| ct.to_owned());
        let truncated = matches!(name, "a.pdf" | "rec");
        let fc = FileContent {
            path: path(name),
            content_type,
            byte_count: 4,
            truncated,
            body,
        };
        chk(&fc.preview(&lim), want);
    }
    let mov = FilePreview::before_reading(&path("rec/demo.MOV"));
    assert_eq!(mov, Some(FilePreview::Video));
    let op = dl(path("rec/demo video.mp4"), Some((1_048_576, 1_048_576)));
    let ranged = req(op.clone());
    assert_eq!(header(&http_of(op), "Range"), Some("bytes=1048576-2097151"));
    let cr = HttpHeader::new("Content-Range", "bytes 1048576-1048578/5000000");
    let ans = HttpResponse {
        status: 206,
        headers: vec![cr],
        body: b"abc".to_vec(),
    };
    let part = ranged.decode(&ans);
    chk(&part, "Download(|offset: 1048576|Some(5000000)");
    let zero = dl(path("a.mp4"), Some((0, 0)));
    assert!(WorkspaceRequest::new(SESSION, "default", zero).is_err());
}

#[test]
fn search_changes_diffs_environments_and_session_files() {
    let mut under = PathSearchQuery::new("lib");
    under.under = path("src");
    let ps = ex("recorded-search-src", Op::SearchPaths(under));
    chk(&ps, "PathSearch(|src/lib.rs");
    let q = ContentSearchQuery::new("fixture needle");
    let res = search_ex("recorded-content-search", q.clone());
    assert_eq!(res.matches.len(), 7);
    for m in &res.matches {
        let s = usize::try_from(m.match_utf8.start).unwrap();
        let e = usize::try_from(m.match_utf8.end).unwrap();
        assert!(m.text[s..e].eq_ignore_ascii_case("fixture needle"));
    }
    let uq = ContentSearchQuery::new("needle again");
    let uni = search_ex("recorded-content-search-unicode", uq);
    assert_eq!(uni.matches[0].match_utf16, TextRange { start: 11, end: 23 });
    assert_eq!(uni.matches[0].match_utf8, TextRange { start: 13, end: 25 });
    let mut globs = q.clone();
    globs.include = split_globs("src/**");
    globs.exclude = split_globs("**/main.rs");
    let filt = search_ex("recorded-content-search-globs", globs);
    assert_eq!(filt.matches[0].path.as_str(), "src/lib.rs");
    let mut bad = ContentSearchQuery::new("(unclosed");
    bad.regex = true;
    let bad_r = ex(
        "recorded-content-search-invalid-regex",
        Op::SearchContent(bad),
    );
    chk(&bad_r, "SearchFailed");
    let off = ex("recorded-content-search-flag-off", Op::SearchContent(q));
    assert_eq!(off, Err(WorkspaceError::ContentSearchDisabled));
    let WorkspaceResponse::Changes(list) = ex("recorded-changes", Op::ListChanges).unwrap() else {
        panic!()
    };
    let w_tot = "created: 1|modified: 2|deleted: 1|lines_added: 8|lines_removed: 3";
    chk(&list.totals(), w_tot);
    for (name, p, want) in [
        ("recorded-diff-modified", "src/main.rs", "Modified"),
        ("recorded-diff-created", "src/new_file.rs", "Added"),
        ("recorded-diff-deleted", "src/util/mod.rs", "Deleted"),
    ] {
        let WorkspaceResponse::FileDiff(d) = ex(name, Op::FileDiff(path(p))).unwrap() else {
            panic!()
        };
        chk(&d.diff(&DiffOptions::default()).change, want);
    }
    let unch = ex("recorded-diff-unchanged", Op::FileDiff(path(".gitignore")));
    chk(&unch, "NotChanged|.gitignore");
    let env_r = ex("recorded-environment-default", Op::GetEnvironment).unwrap();
    let WorkspaceResponse::Environment(env) = env_r else {
        panic!()
    };
    let abs = absolute_location(env.root.as_deref().unwrap(), &path("src/main.rs"));
    assert_eq!(abs, "/workspace/fixture/src/main.rs");
    let sf_q = Op::ListSessionFiles(SessionFilesQuery {
        limit: 20,
        after: None,
    });
    chk(&ex("recorded-session-files", sf_q), "fixture-upload.txt");
}

#[test]
fn hosted_headers_errors_401_and_disconnect() {
    let root = format!("https://adb-1.2.{AZURE_WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let ep = ServerEndpoint::new(&format!("{root}?o=42")).unwrap();
    let tok = SecretString::new(TOKEN);
    let http = req(Op::ListChanges)
        .build_for_endpoint(&ep, Some(&tok))
        .unwrap();
    assert_eq!(header(&http, "X-Databricks-Org-Id"), Some("42"));
    let auth = format!("Bearer {TOKEN}");
    assert_eq!(header(&http, "Authorization"), Some(auth.as_str()));
    let hosted = RouteTransport::with_prefix(MOUNT, false);
    let env = fixture("recorded-file-text");
    hosted.respond(None, &format!("{MOUNT}{}", env.path), None, env.reply);
    let core = connected_hosted(hosted);
    let f = run(core.read_workspace_file(SESSION, "default", path("src/main.rs")));
    assert_eq!(f.unwrap().byte_count, 90);
    let route = format!("/v1/sessions/{SESSION}/resources/environments/default/changes");
    let t = RouteTransport::local();
    let e500 = r#"{"error":{"code":"git_status_failed","message":"timed out"}}"#;
    t.on("GET", &route, 500, e500);
    let local = connected(t);
    let changes = || run(local.workspace_changes(SESSION, "default"));
    chk(&changes(), "ChangesUnavailable|timed out");
    let cancel = Reply::Fail(TransportError::Cancelled);
    local.transport().respond(Some("GET"), &route, None, cancel);
    chk(&changes(), "Session(Cancelled)");
    local
        .transport()
        .on("GET", &route, 401, r#"{"error":"expired"}"#);
    assert!(changes().unwrap_err().ends_connection() && !local.is_connected());
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", &route);
    let core = connected(gated);
    let listing = req(Op::ListChanges);
    let mut fut = std::pin::pin!(core.workspace(&listing));
    assert!(still_pending(fut.as_mut()));
    core.disconnect();
    gate.open();
    chk(&run(fut), "NotConnected");
}

#[test]
fn optimistic_file_save_detects_conflicts_and_supports_forced_writes() {
    let r = format!("/v1/sessions/{SESSION}/resources/environments/default/filesystem/notes.md");
    let body = |c: &str| {
        let n = c.len();
        format!(
            r#"{{"object":"session.environment.filesystem.file_content","path":"notes.md","bytes":{n},"truncated":false,"encoding":"utf-8","content":"{c}"}}"#
        )
    };
    let t = RouteTransport::local();
    let put_ok = r#"{"path":"notes.md","created":false,"bytes_written":3}"#;
    t.on_ok("GET", &r, body("old")).on_ok("PUT", &r, put_ok);
    let core = connected(t);
    let save = |c: &str, base: Option<&str>| {
        run(core.save_workspace_file(SESSION, "default", path("notes.md"), c.into(), base))
    };
    let ok = save("new", Some("old"));
    chk(&ok, "Ok(Saved(|notes.md|created: false|Some(3)");
    let sent = core.transport().last_body();
    assert_eq!(sent, json_str(r#"{"content":"new","encoding":"utf-8"}"#));
    core.transport().on_ok("GET", &r, body("theirs"));
    let conf = save("mine", Some("old"));
    chk(&conf, "Conflict { latest: Some(\"theirs\") }");
    chk(&save("mine", None), "Ok(Saved(");
    let e404 = r#"{"error":{"code":"not_found","message":"gone"}}"#;
    core.transport().on("GET", &r, 404, e404);
    chk(&save("mine", Some("old")), "Conflict { latest: None }");
    let e403 = r#"{"error":{"message":"Read-only"}}"#;
    core.transport().on("PUT", &r, 403, e403);
    chk(&save("mine", None), "Forbidden|Read-only");
}
