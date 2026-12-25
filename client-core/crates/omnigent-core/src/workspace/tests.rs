//! Workspace path security, listing, previews, downloads, search, diffs, saves, and transport.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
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
        panic!()
    };
    let headers = vec![HttpHeader::new("Content-Type", "application/json")];
    HttpResponse {
        status: *status,
        headers,
        body: body.clone().into_bytes(),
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
fn path_sanitization_listing_and_chat_images() {
    let host = WorkspacePath::host("/outer").unwrap();
    let file = host.join("notes.txt").unwrap();
    let root = host.parent().unwrap();
    assert!(root.is_root() && root.is_host() && !file.is_within(&WorkspacePath::root()));
    assert_eq!(
        WorkspacePath::parse("src/../../etc/passwd"),
        Err(PathError::Traversal)
    );
    let http = http_of(Op::ReadFile(file.clone()));
    assert_eq!(query_value(&http, "base").as_deref(), Some("host"));
    assert!(WorkspaceRequest::new(SESSION, "default", Op::FileDiff(file)).is_err());
    let enc = http_of(Op::ReadFile(path("a dir/100% #1?.txt"))).url;
    assert!(enc.ends_with("/filesystem/a%20dir/100%25%20%231%3F.txt"));
    chk(
        &ex("recorded-file-missing", Op::ReadFile(path("missing.txt"))),
        "NotFound",
    );
    let env = fixture("recorded-file-traversal-dotdot");
    chk(
        &req(Op::ReadFile(path("src/x"))).decode(&response(&env)),
        "Rejected { status: 400",
    );
    let root_d = dir(
        "recorded-filesystem-root",
        DirectoryQuery::first_page(WorkspacePath::root()),
    );
    let names: Vec<_> = root_d.entries.iter().map(|e| e.name.as_str()).collect();
    assert_eq!(
        names.join(","),
        ".git,.gitignore,README.md,assets,build.log,docs,src"
    );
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
    let src = dir(
        "recorded-filesystem-src",
        DirectoryQuery::first_page(path("src")),
    );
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
            .push(HttpHeader::new("X-Omnigent-File-Scope", boundary));
        chk(&r.decode(&ans), "Ok(File(");
    }
}

#[test]
fn previews_downloads_search_and_diffs() {
    let lim = PreviewLimits::default();
    chk(
        &file_ex("recorded-file-text", "src/main.rs").preview(&lim),
        "Text {|Some(Rust)|line_count: 4",
    );
    chk(
        &file_ex("recorded-file-binary", "assets/logo.png").preview(&lim),
        "Image {|format: Png",
    );
    chk(
        &file_ex("recorded-file-nonascii", "docs/café notes.md").body,
        "Text(",
    );
    let pdf = FileContent {
        path: path("a.pdf"),
        content_type: None,
        byte_count: 4,
        truncated: true,
        body: FileBody::Text("%PDF-1.4".into()),
    };
    chk(&pdf.preview(&lim), "Pdf {|truncated: true");
    assert_eq!(
        FilePreview::before_reading(&path("rec/demo.MOV")),
        Some(FilePreview::Video)
    );
    let op = dl(path("rec/demo video.mp4"), Some((1_048_576, 1_048_576)));
    let ranged = req(op.clone());
    assert_eq!(header(&http_of(op), "Range"), Some("bytes=1048576-2097151"));
    let cr = HttpHeader::new("Content-Range", "bytes 1048576-1048578/5000000");
    let ans = HttpResponse {
        status: 206,
        headers: vec![cr],
        body: b"abc".to_vec(),
    };
    chk(
        &ranged.decode(&ans),
        "Download(|offset: 1048576|Some(5000000)",
    );
    let mut under = PathSearchQuery::new("lib");
    under.under = path("src");
    chk(
        &ex("recorded-search-src", Op::SearchPaths(under)),
        "PathSearch(|src/lib.rs",
    );
    let q = ContentSearchQuery::new("fixture needle");
    let res = search_ex("recorded-content-search", q.clone());
    assert_eq!(res.matches.len(), 7);
    let uni = search_ex(
        "recorded-content-search-unicode",
        ContentSearchQuery::new("needle again"),
    );
    assert_eq!(uni.matches[0].match_utf16, TextRange { start: 11, end: 23 });
    assert_eq!(uni.matches[0].match_utf8, TextRange { start: 13, end: 25 });
    let mut globs = q.clone();
    (globs.include, globs.exclude) = (split_globs("src/**"), split_globs("**/main.rs"));
    let filt = search_ex("recorded-content-search-globs", globs);
    assert_eq!(filt.matches[0].path.as_str(), "src/lib.rs");
    let mut bad = ContentSearchQuery::new("(unclosed");
    bad.regex = true;
    chk(
        &ex(
            "recorded-content-search-invalid-regex",
            Op::SearchContent(bad),
        ),
        "SearchFailed",
    );
    let off = ex("recorded-content-search-flag-off", Op::SearchContent(q));
    assert_eq!(off, Err(WorkspaceError::ContentSearchDisabled));
    let WorkspaceResponse::Changes(list) = ex("recorded-changes", Op::ListChanges).unwrap() else {
        panic!()
    };
    chk(
        &list.totals(),
        "created: 1|modified: 2|deleted: 1|lines_added: 8|lines_removed: 3",
    );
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
    chk(
        &ex("recorded-diff-unchanged", Op::FileDiff(path(".gitignore"))),
        "NotChanged|.gitignore",
    );
    let WorkspaceResponse::Environment(env) =
        ex("recorded-environment-default", Op::GetEnvironment).unwrap()
    else {
        panic!()
    };
    let abs = absolute_location(env.root.as_deref().unwrap(), &path("src/main.rs"));
    assert_eq!(abs, "/workspace/fixture/src/main.rs");
    let sf = Op::ListSessionFiles(SessionFilesQuery {
        limit: 20,
        after: None,
    });
    chk(&ex("recorded-session-files", sf), "fixture-upload.txt");
}

#[test]
fn hosted_transport_disconnect_and_optimistic_saves() {
    let root = format!("https://adb-1.2.{AZURE_WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let ep = ServerEndpoint::new(&format!("{root}?o=42")).unwrap();
    let tok = SecretString::new(TOKEN);
    let http = req(Op::ListChanges)
        .build_for_endpoint(&ep, Some(&tok))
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
    let f = run(core.read_workspace_file(SESSION, "default", path("src/main.rs")));
    assert_eq!(f.unwrap().byte_count, 90);
    let route = format!("/v1/sessions/{SESSION}/resources/environments/default/changes");
    let t = RouteTransport::local();
    t.on(
        "GET",
        &route,
        500,
        r#"{"error":{"code":"git_status_failed","message":"timed out"}}"#,
    );
    let local = connected(t);
    let changes = || run(local.workspace_changes(SESSION, "default"));
    chk(&changes(), "ChangesUnavailable|timed out");
    local.transport().respond(
        Some("GET"),
        &route,
        None,
        Reply::Fail(TransportError::Cancelled),
    );
    chk(&changes(), "Session(Cancelled)");
    local
        .transport()
        .on("GET", &route, 401, r#"{"error":"expired"}"#);
    assert!(changes().unwrap_err().ends_connection() && !local.is_connected());
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", &route);
    let gcore = connected(gated);
    let listing = req(Op::ListChanges);
    let mut fut = std::pin::pin!(gcore.workspace(&listing));
    assert!(still_pending(fut.as_mut()));
    gcore.disconnect();
    gate.open();
    chk(&run(fut), "NotConnected");
    let r = format!("/v1/sessions/{SESSION}/resources/environments/default/filesystem/notes.md");
    let body = |c: &str| {
        let n = c.len();
        format!(
            r#"{{"object":"session.environment.filesystem.file_content","path":"notes.md","bytes":{n},"truncated":false,"encoding":"utf-8","content":"{c}"}}"#
        )
    };
    let st = RouteTransport::local();
    st.on_ok("GET", &r, body("old")).on_ok(
        "PUT",
        &r,
        r#"{"path":"notes.md","created":false,"bytes_written":3}"#,
    );
    let sc = connected(st);
    let save = |c: &str, base: Option<&str>| {
        run(sc.save_workspace_file(SESSION, "default", path("notes.md"), c.into(), base))
    };
    chk(&save("new", Some("old")), "Ok(Saved(|notes.md|Some(3)");
    assert_eq!(
        sc.transport().last_body(),
        json_str(r#"{"content":"new","encoding":"utf-8"}"#)
    );
    sc.transport().on_ok("GET", &r, body("theirs"));
    chk(
        &save("mine", Some("old")),
        "Conflict { latest: Some(\"theirs\") }",
    );
    chk(&save("mine", None), "Ok(Saved(");
}
