//! Workspace path security, listing, downloads, path search, changes, and transport.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::AZURE_WORKSPACE_DOMAIN;
use crate::client::test_support::{
    Envelope, LOCAL, MOUNT, Reply, RouteTransport, TOKEN, connected, connected_hosted, envelopes,
    header, path_of, query_value, run, still_pending,
};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::testing::{asserts, dbg_has_all, eqs, for_cases};
use WorkspaceOperation as Op;

const SESSION: &str = "207c660071e248e198c634aec763bb75";

fn fixture(name: &str) -> Envelope {
    envelopes(&format!("workspace/{name}.json")).remove(0)
}

fn response(env: &Envelope) -> HttpResponse {
    let Reply::Response { status, body } = &env.reply else {
        panic!()
    };
    HttpResponse {
        status: *status,
        headers: vec![HttpHeader::new("Content-Type", "application/json")],
        body: body.clone().into_bytes(),
    }
}

fn req(op: Op) -> WorkspaceRequest {
    WorkspaceRequest::new(SESSION, DEFAULT_ENVIRONMENT_ID, op).unwrap()
}

fn http_of(op: Op) -> HttpRequest {
    req(op)
        .build_for_endpoint(&ServerEndpoint::new(LOCAL).unwrap(), None)
        .unwrap()
}

fn ex(name: &str, op: Op) -> Result<WorkspaceResponse, WorkspaceError> {
    let (env, r) = (fixture(name), req(op));
    assert_eq!(path_of(&http_of(r.operation().clone())), env.path, "{name}");
    r.decode(&response(&env))
}

fn path(raw: &str) -> WorkspacePath {
    WorkspacePath::parse(raw).unwrap()
}

fn dl(p: WorkspacePath, range: Option<(u64, u64)>) -> Op {
    Op::DownloadFile(FileDownloadQuery {
        path: p,
        range: range.map(|(offset, length)| ByteRange { offset, length }),
    })
}

fn dir(name: &str, q: DirectoryQuery) -> DirectoryPage {
    let WorkspaceResponse::Directory(p) = ex(name, Op::ListDirectory(q)).unwrap() else {
        panic!()
    };
    p
}

#[test]
fn path_sanitization_listing_and_chat_images() {
    let host = WorkspacePath::host("/outer").unwrap();
    let (file, root) = (host.join("notes.txt").unwrap(), host.parent().unwrap());
    let http = http_of(dl(file.clone(), None));
    let root_d = dir(
        "recorded-filesystem-root",
        DirectoryQuery::first_page(WorkspacePath::root()),
    );
    let names: Vec<_> = root_d.entries.iter().map(|e| e.name.as_str()).collect();
    let (mut after, mut seen) = (None, Vec::new());
    for page in 1..=4 {
        let listing = dir(
            &format!("recorded-filesystem-page-{page}"),
            DirectoryQuery {
                path: WorkspacePath::root(),
                limit: 2,
                after,
            },
        );
        assert_eq!(listing.has_more(), page < 4);
        seen.extend(listing.entries.into_iter().map(|e| e.name));
        after = listing.next_cursor;
    }
    let src = dir(
        "recorded-filesystem-src",
        DirectoryQuery::first_page(path("src")),
    );
    for_cases! { (scope, boundary, base) in {
        (ChatImageScope::Workspace, "workspace", None);
        (ChatImageScope::Family, "family", Some("host"));
    } {
        let op = Op::ReadChatImage { path: path("worker/chart.png"), scope };
        let (r, h) = (req(op.clone()), http_of(op));
        eqs! { (query_value(&h, "scope").as_deref(), query_value(&h, "base").as_deref()) => (Some(boundary), base); }
        let mut ans = response(&fixture("recorded-file-binary"));
        assert!(r.decode(&ans).is_err());
        ans.headers.push(HttpHeader::new("X-Omnigent-File-Scope", boundary));
        crate::testing::dbg_has(&r.decode(&ans), "Ok(File(");
    }}
    dbg_has_all! {
        ex("recorded-file-missing", Op::ListDirectory(DirectoryQuery::first_page(path("missing.txt")))) => "NotFound";
        req(Op::ListDirectory(DirectoryQuery::first_page(path("src/x")))).decode(&response(&fixture("recorded-file-traversal-dotdot"))) => "Rejected { status: 400";
    }
    asserts! {
        root.is_root(); root.is_host(); !file.is_within(&WorkspacePath::root());
        WorkspaceRequest::new(SESSION, "default", Op::ReadChatImage { path: file, scope: ChatImageScope::Workspace }).is_err();
        http_of(dl(path("a dir/100% #1?.txt"), None)).url.contains("/filesystem/a%20dir/100%25%20%231%3F.txt?");
    }
    eqs! {
        (WorkspacePath::parse("src/../../etc/passwd"), query_value(&http, "base").as_deref()) => (Err(PathError::Traversal), Some("host"));
        names.join(",") => ".git,.gitignore,README.md,assets,build.log,docs,src";
        seen => names;
        src.entries.iter().map(|e| e.path.as_str()).collect::<Vec<_>>() => ["src/lib.rs", "src/main.rs", "src/util"];
    }
}

#[test]
fn downloads_search_changes_and_environment() {
    let op = dl(path("rec/demo video.mp4"), Some((1_048_576, 1_048_576)));
    let ranged = req(op.clone());
    let ans = HttpResponse {
        status: 206,
        headers: vec![
            HttpHeader::new(
                "Content-Disposition",
                "attachment; filename=\"demo video.mp4\"",
            ),
            HttpHeader::new("Content-Range", "bytes 1048576-1048578/5000000"),
        ],
        body: b"abc".to_vec(),
    };
    let mut under = PathSearchQuery::new("lib");
    under.under = path("src");
    let WorkspaceResponse::Changes(list) = ex("recorded-changes", Op::ListChanges).unwrap() else {
        panic!()
    };
    let WorkspaceResponse::Environment(env) =
        ex("recorded-environment-default", Op::GetEnvironment).unwrap()
    else {
        panic!()
    };
    dbg_has_all! {
        ranged.decode(&ans) => "Download(|offset: 1048576|Some(5000000)";
        ex("recorded-search-src", Op::SearchPaths(under)) => "PathSearch(|src/lib.rs";
        list.totals() => "created: 1|modified: 2|deleted: 1|lines_added: 8|lines_removed: 3";
    }
    eqs! {
        (header(&http_of(op), "Range"), env.root.as_deref()) => (Some("bytes=1048576-2097151"), Some("/workspace/fixture"));
    }
}

#[test]
fn hosted_transport_and_disconnect_handling() {
    let ep = ServerEndpoint::new(&format!(
        "https://adb-1.2.{AZURE_WORKSPACE_DOMAIN}/api/2.0/omnigent?o=42"
    ))
    .unwrap();
    let http = req(Op::ListChanges)
        .build_for_endpoint(&ep, Some(&SecretString::new(TOKEN)))
        .unwrap();
    let hosted = RouteTransport::with_prefix(MOUNT, false);
    let env = fixture("recorded-environment-default");
    hosted.respond(None, &format!("{MOUNT}{}", env.path), None, env.reply);
    let got_env = run(connected_hosted(hosted).workspace_environment(SESSION, "default"));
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
    let ch_500 = changes();
    local.transport().respond(
        Some("GET"),
        &route,
        None,
        Reply::Fail(TransportError::Cancelled),
    );
    let ch_cancel = changes();
    local
        .transport()
        .on("GET", &route, 401, r#"{"error":"expired"}"#);
    asserts! { changes().unwrap_err().ends_connection(); !local.is_connected(); }
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", &route);
    let gcore = connected(gated);
    let listing = req(Op::ListChanges);
    let mut fut = std::pin::pin!(gcore.workspace(&listing));
    assert!(still_pending(fut.as_mut()));
    gcore.disconnect();
    gate.open();
    let disc = run(fut);
    dbg_has_all! {
        ch_500 => "ChangesUnavailable|timed out";
        ch_cancel => "Session(Cancelled)";
        disc => "NotConnected";
    }
    eqs! {
        (header(&http, "X-Databricks-Org-Id"), header(&http, "Authorization")) => (Some("42"), Some(format!("Bearer {TOKEN}").as_str()));
        got_env.unwrap().root.as_deref() => Some("/workspace/fixture");
    }
}
