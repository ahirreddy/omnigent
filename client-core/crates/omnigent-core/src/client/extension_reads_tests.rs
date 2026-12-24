//! Extension reads: catalog, bundle assets and session pages.

use futures::executor::block_on;

use super::ExtensionAsset;
use crate::client::SessionError;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value};
use crate::extensions::SessionPageRequest;

const CATALOG: &str = r#"{"object":"list","data":[
  {"object":"extension","id":"example.hello-page","display_name":"Hello","distribution":"ex",
   "version":"1.0.0","extension_api":1,"status":"enabled","permissions":["navigation","storage.user"],
   "pages":[{"id":"example.hello-page.home","title":"Hello","route":"hello","view":"hello"}],
   "primary_navigation":[{"id":"example.hello-page.nav","label":"Hello","page":"example.hello-page.home","icon":"puzzle","order":10,"when":null}],
   "browser":{"declared":true,"has_styles":false,"digest":"abc123","script_url":"/v1/extensions/example.hello-page/assets/abc123/extension.js","style_url":null}},
  {"object":"extension","id":"example.broken","display_name":"Broken","distribution":"x",
   "version":"0.1.0","extension_api":1,"status":"unavailable","permissions":[],"pages":[],"primary_navigation":[],"browser":{"declared":true,"has_styles":false}}]}"#;

#[test]
fn extensions_catalog_and_assets() {
    let transport = RouteTransport::local();
    let url = "/v1/extensions/example.hello-page/assets/abc123/extension.js";
    transport.respond(
        None,
        url,
        None,
        Reply::Typed {
            status: 200,
            content_type: "text/javascript".into(),
            body: b"console.log('hi')".to_vec(),
        },
    );
    let core = connected(transport);
    assert_eq!(block_on(core.extensions()), Ok(Vec::new()));
    core.transport().ok("/v1/extensions", CATALOG);
    let extensions = block_on(core.extensions()).unwrap();
    assert_eq!(extensions.len(), 1);
    assert_eq!(
        (
            extensions[0].id.as_str(),
            extensions[0].pages[0].route.as_str()
        ),
        ("example.hello-page", "hello")
    );
    assert_eq!(extensions[0].bundle.as_ref().unwrap().digest, "abc123");

    assert_eq!(
        block_on(core.extension_asset("example.hello-page", url)),
        Ok(ExtensionAsset::Loaded {
            text: "console.log('hi')".into()
        })
    );
    assert_eq!(
        block_on(core.extension_asset(
            "example.hello-page",
            "/v1/extensions/example.hello-page/assets/old/extension.js"
        )),
        Ok(ExtensionAsset::Stale)
    );
    for bad in [
        "/v1/extensions/example.other/assets/abc/extension.js",
        "https://example.com/v1/extensions/example.hello-page/assets/abc/extension.js",
        "/v1/sessions",
    ] {
        assert!(matches!(
            block_on(core.extension_asset("example.hello-page", bad)),
            Err(SessionError::InvalidInput { .. })
        ));
    }
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r).contains("/assets/"))
            .count(),
        2
    );
}

#[test]
fn extension_session_rows_queries_and_sdk_error_codes() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions",
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"conv_a","title":"Fix","status":"running","created_at":1,
                    "updated_at":2.5,"workspace":"/w","git_branch":"main","project_id":null}],
                    "has_more":true,"last_id":"conv_a"}"#,
            ),
            Reply::json(403, "{}"),
            Reply::json(503, "{}"),
            Reply::json(400, r#"{"error":{"code":"stale_cursor","message":"gone"}}"#),
            Reply::json(200, r#"{"data":[{"id":"a","status":"paused","created_at":1,"updated_at":1}],"has_more":false}"#),
        ],
    );
    let core = connected(transport);
    let req = SessionPageRequest {
        after: Some("conv_0".into()),
        limit: 5,
    };
    let rows = block_on(core.extension_session_rows(&req)).unwrap();
    assert!(
        rows.has_more
            && rows.last_id.as_deref() == Some("conv_a")
            && rows.rows[0].git_branch.as_deref() == Some("main")
    );
    let taken = core.transport().taken();
    let sent = taken
        .iter()
        .rev()
        .find(|r| path_of(r) == "/v1/sessions")
        .unwrap();
    for (k, v) in [
        ("limit", "5"),
        ("sort_by", "updated_at"),
        ("order", "desc"),
        ("kind", "default"),
        ("visibility", "all"),
        ("include_archived", "false"),
        ("after", "conv_0"),
    ] {
        assert_eq!(query_value(sent, k).as_deref(), Some(v), "{k}");
    }
    let page_req = SessionPageRequest {
        after: None,
        limit: 25,
    };
    for expected in [
        "PermissionDenied",
        "Unavailable",
        "StaleCursor",
        "HostError",
    ] {
        assert_eq!(
            block_on(core.extension_session_rows(&page_req))
                .unwrap_err()
                .code,
            expected
        );
    }
}
