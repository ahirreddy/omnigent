//! Extension reads: catalog, bundle assets and session pages.

use super::ExtensionAsset;
use crate::client::test_support::prelude::*;
use crate::extensions::SessionPageRequest;
const CATALOG: &str = r#"{"object":"list","data":[{"object":"extension","id":"example.hello-page","display_name":"Hello","distribution":"ex","version":"1.0.0","extension_api":1,"status":"enabled","permissions":["navigation"],"pages":[{"id":"example.hello-page.home","title":"Hello","route":"hello","view":"hello"}],"primary_navigation":[],"browser":{"declared":true,"has_styles":false,"digest":"abc123","script_url":"/v1/extensions/example.hello-page/assets/abc123/extension.js","style_url":null}},{"object":"extension","id":"example.broken","display_name":"Broken","distribution":"x","version":"0.1.0","extension_api":1,"status":"unavailable","permissions":[],"pages":[],"primary_navigation":[],"browser":{"declared":true,"has_styles":false}}]}"#;

#[test]
fn extensions_catalog_assets_and_session_rows() {
    let t = RouteTransport::local();
    let url = "/v1/extensions/example.hello-page/assets/abc123/extension.js";
    t.respond(
        None,
        url,
        None,
        Reply::Typed {
            status: 200,
            content_type: "text/javascript".into(),
            body: b"console.log('hi')".to_vec(),
        },
    );
    let c = connected(t);
    let empty = run(c.extensions());
    c.transport().ok("/v1/extensions", CATALOG).queue("GET", "/v1/sessions", [
        (200, r#"{"data":[{"id":"conv_a","title":"Fix","status":"running","created_at":1,"updated_at":2.5,"workspace":"/w","git_branch":"main","project_id":null}],"has_more":true,"last_id":"conv_a"}"#),
        (403, "{}"), (503, "{}"), (400, r#"{"error":{"code":"stale_cursor","message":"gone"}}"#),
        (200, r#"{"data":[{"id":"a","status":"paused","created_at":1,"updated_at":1}],"has_more":false}"#),
    ]);
    let exts = run(c.extensions()).unwrap();
    let asset = |u: &str| run(c.extension_asset("example.hello-page", u));
    let rows = run(c.extension_session_rows(&SessionPageRequest {
        after: Some("conv_0".into()),
        limit: 5,
    }))
    .unwrap();
    let sent = c
        .transport()
        .taken()
        .into_iter()
        .rfind(|r| path_of(r) == "/v1/sessions")
        .unwrap();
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
    asserts! { exts.len() == 1 && exts[0].bundle.as_ref().unwrap().digest == "abc123"; rows.has_more && rows.rows[0].git_branch.as_deref() == Some("main"); }
    chk! {
        asset(url) => Ok(ExtensionAsset::Loaded { text }) if text == "console.log('hi')";
        asset("/v1/extensions/example.other/assets/abc/extension.js") => Err(SessionError::InvalidInput { .. });
    }
    eqs! {
        (empty, asset("/v1/extensions/example.hello-page/assets/old/extension.js"), query_value(&sent, "after").as_deref()) => (Ok(Vec::new()), Ok(ExtensionAsset::Stale), Some("conv_0"));
    }
}
