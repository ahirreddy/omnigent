//! Extension reads: catalog, bundle assets and session pages.

use super::ExtensionAsset;
use crate::client::SessionError as E;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value, run};
use crate::extensions::SessionPageRequest;

const CATALOG: &str = r#"{"object":"list","data":[{"object":"extension","id":"example.hello-page","display_name":"Hello","distribution":"ex","version":"1.0.0","extension_api":1,"status":"enabled","permissions":["navigation","storage.user"],"pages":[{"id":"example.hello-page.home","title":"Hello","route":"hello","view":"hello"}],"primary_navigation":[{"id":"example.hello-page.nav","label":"Hello","page":"example.hello-page.home","icon":"puzzle","order":10,"when":null}],"browser":{"declared":true,"has_styles":false,"digest":"abc123","script_url":"/v1/extensions/example.hello-page/assets/abc123/extension.js","style_url":null}},{"object":"extension","id":"example.broken","display_name":"Broken","distribution":"x","version":"0.1.0","extension_api":1,"status":"unavailable","permissions":[],"pages":[],"primary_navigation":[],"browser":{"declared":true,"has_styles":false}}]}"#;

#[test]
fn extensions_catalog_and_assets() {
    let t = RouteTransport::local();
    let url = "/v1/extensions/example.hello-page/assets/abc123/extension.js";
    let ct = "text/javascript".into();
    let js = Reply::Typed {
        status: 200,
        content_type: ct,
        body: b"console.log('hi')".to_vec(),
    };
    t.respond(None, url, None, js);
    let c = connected(t);
    assert_eq!(run(c.extensions()), Ok(Vec::new()));
    c.transport().ok("/v1/extensions", CATALOG);
    let exts = run(c.extensions()).unwrap();
    assert!(exts.len() == 1 && exts[0].id == "example.hello-page");
    assert_eq!(exts[0].pages[0].route, "hello");
    assert_eq!(exts[0].bundle.as_ref().unwrap().digest, "abc123");

    let asset = |u: &str| run(c.extension_asset("example.hello-page", u));
    let loaded = asset(url);
    assert!(matches!(loaded, Ok(ExtensionAsset::Loaded { text }) if text == "console.log('hi')"));
    let stale = "/v1/extensions/example.hello-page/assets/old/extension.js";
    assert_eq!(asset(stale), Ok(ExtensionAsset::Stale));
    let bad1 = "/v1/extensions/example.other/assets/abc/extension.js";
    let bad2 = "https://example.com/v1/extensions/example.hello-page/assets/abc/extension.js";
    for bad in [bad1, bad2, "/v1/sessions"] {
        assert!(matches!(asset(bad), Err(E::InvalidInput { .. })));
    }
    let hits = c
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r).contains("/assets/"))
        .count();
    assert_eq!(hits, 2);
}

#[test]
fn extension_session_rows_queries_and_sdk_error_codes() {
    let t = RouteTransport::local();
    let ok = r#"{"data":[{"id":"conv_a","title":"Fix","status":"running","created_at":1,"updated_at":2.5,"workspace":"/w","git_branch":"main","project_id":null}],"has_more":true,"last_id":"conv_a"}"#;
    let stale = r#"{"error":{"code":"stale_cursor","message":"gone"}}"#;
    let bad =
        r#"{"data":[{"id":"a","status":"paused","created_at":1,"updated_at":1}],"has_more":false}"#;
    t.queue(
        "GET",
        "/v1/sessions",
        [
            (200, ok),
            (403, "{}"),
            (503, "{}"),
            (400, stale),
            (200, bad),
        ],
    );
    let c = connected(t);
    let req = SessionPageRequest {
        after: Some("conv_0".into()),
        limit: 5,
    };
    let rows = run(c.extension_session_rows(&req)).unwrap();
    assert!(rows.has_more && rows.last_id.as_deref() == Some("conv_a"));
    assert_eq!(rows.rows[0].git_branch.as_deref(), Some("main"));
    let taken = c.transport().taken();
    let sent = taken
        .iter()
        .rev()
        .find(|r| path_of(r) == "/v1/sessions")
        .unwrap();
    let spec = "limit=5 sort_by=updated_at order=desc kind=default visibility=all include_archived=false after=conv_0";
    for pair in spec.split(' ') {
        let (k, v) = pair.split_once('=').unwrap();
        assert_eq!(query_value(sent, k).as_deref(), Some(v), "{k}");
    }
    let page = SessionPageRequest {
        after: None,
        limit: 25,
    };
    for want in "PermissionDenied Unavailable StaleCursor HostError".split(' ') {
        assert_eq!(run(c.extension_session_rows(&page)).unwrap_err().code, want);
    }
}
