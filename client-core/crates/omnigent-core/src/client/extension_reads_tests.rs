//! Extension reads: catalog, bundle assets and session pages.

use super::ExtensionAsset;
use crate::client::SessionError as E;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value, run};
use crate::extensions::SessionPageRequest;

const CATALOG: &str = r#"{"object":"list","data":[{"object":"extension","id":"example.hello-page","display_name":"Hello","distribution":"ex","version":"1.0.0","extension_api":1,"status":"enabled","permissions":["navigation"],"pages":[{"id":"example.hello-page.home","title":"Hello","route":"hello","view":"hello"}],"primary_navigation":[],"browser":{"declared":true,"has_styles":false,"digest":"abc123","script_url":"/v1/extensions/example.hello-page/assets/abc123/extension.js","style_url":null}},{"object":"extension","id":"example.broken","display_name":"Broken","distribution":"x","version":"0.1.0","extension_api":1,"status":"unavailable","permissions":[],"pages":[],"primary_navigation":[],"browser":{"declared":true,"has_styles":false}}]}"#;

#[test]
fn extensions_catalog_assets_and_session_rows() {
    let t = RouteTransport::local();
    let url = "/v1/extensions/example.hello-page/assets/abc123/extension.js";
    let js = Reply::Typed {
        status: 200,
        content_type: "text/javascript".into(),
        body: b"console.log('hi')".to_vec(),
    };
    t.respond(None, url, None, js);
    let c = connected(t);
    assert_eq!(run(c.extensions()), Ok(Vec::new()));
    c.transport().ok("/v1/extensions", CATALOG);
    let exts = run(c.extensions()).unwrap();
    assert!(exts.len() == 1 && exts[0].bundle.as_ref().unwrap().digest == "abc123");
    let asset = |u: &str| run(c.extension_asset("example.hello-page", u));
    assert!(
        matches!(asset(url), Ok(ExtensionAsset::Loaded { text }) if text == "console.log('hi')")
    );
    assert_eq!(
        asset("/v1/extensions/example.hello-page/assets/old/extension.js"),
        Ok(ExtensionAsset::Stale)
    );
    assert!(matches!(
        asset("/v1/extensions/example.other/assets/abc/extension.js"),
        Err(E::InvalidInput { .. })
    ));

    let ok = r#"{"data":[{"id":"conv_a","title":"Fix","status":"running","created_at":1,"updated_at":2.5,"workspace":"/w","git_branch":"main","project_id":null}],"has_more":true,"last_id":"conv_a"}"#;
    let stale = r#"{"error":{"code":"stale_cursor","message":"gone"}}"#;
    let bad =
        r#"{"data":[{"id":"a","status":"paused","created_at":1,"updated_at":1}],"has_more":false}"#;
    c.transport().queue(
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
    let req = SessionPageRequest {
        after: Some("conv_0".into()),
        limit: 5,
    };
    let rows = run(c.extension_session_rows(&req)).unwrap();
    assert!(rows.has_more && rows.rows[0].git_branch.as_deref() == Some("main"));
    let sent = c
        .transport()
        .taken()
        .into_iter()
        .rfind(|r| path_of(r) == "/v1/sessions")
        .unwrap();
    assert_eq!(query_value(&sent, "after").as_deref(), Some("conv_0"));
    let page = SessionPageRequest {
        after: None,
        limit: 25,
    };
    for want in [
        "PermissionDenied",
        "Unavailable",
        "StaleCursor",
        "HostError",
    ] {
        assert_eq!(run(c.extension_session_rows(&page)).unwrap_err().code, want);
    }
}
