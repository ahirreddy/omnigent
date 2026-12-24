//! The extension bridge: catalog, documents, messages, permissions, and method parameters.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};

use super::*;

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn identity() -> ExtensionIdentity {
    ExtensionIdentity {
        extension_id: "example.hello-page".into(),
        page_id: "example.hello-page.home".into(),
        view: "hello".into(),
        nonce: "0a1b2c".into(),
        api_version: EXTENSION_RPC_VERSION,
    }
}

fn message(kind: &str, extra: &Value) -> String {
    let mut obj = json!({"source": EXTENSION_RPC_SOURCE, "type": kind, "extensionId": "example.hello-page", "pageId": "example.hello-page.home", "view": "hello", "nonce": "0a1b2c", "apiVersion": 1});
    if let (Some(target), Some(more)) = (obj.as_object_mut(), extra.as_object()) {
        target.extend(more.clone());
    }
    obj.to_string()
}

fn catalog_item(id: &str, nav: &str) -> Value {
    json!({"id": id, "display_name": id, "version": "1", "status": "enabled", "permissions": [], "pages": [{"id": format!("{id}.home"), "title": "Home", "route": "home", "view": "home"}], "primary_navigation": val(nav), "browser": {"declared": false, "has_styles": false}})
}

fn row(id: &str) -> ExtensionSessionRow {
    let wire = json!({"data": [{"id": id, "status": "idle", "created_at": 1, "updated_at": 2, "title": "t".repeat(256), "workspace": "w".repeat(512)}], "has_more": false});
    decode_session_rows(&wire, 1).unwrap().rows.remove(0)
}

#[test]
fn catalog_navigation_csp_documents_and_host_framing() {
    let nav_b = r#"[{"id":"b.second","label":"B","page":"example.b.home","icon":null,"order":5},{"id":"b.gone","label":"Gone","page":"example.b.missing","order":0}]"#;
    let nav_a =
        r#"[{"id":"a.first","label":"A","page":"example.a.home","icon":"search","order":5}]"#;
    let catalog = json!({"object": "list", "data": [catalog_item("example.b", nav_b), catalog_item("example.a", nav_a)]});
    let exts = decode_catalog(&catalog).unwrap();
    let entries = navigation_entries(&exts);
    let nav: Vec<_> = entries.iter().map(|it| it.navigation.id.as_str()).collect();
    assert_eq!(nav, ["a.first", "b.second"]);
    assert_eq!(
        resolve_page(&exts, "example.b", "home").unwrap().1.id,
        "example.b.home"
    );
    assert!(resolve_page(&exts, "example.b", "nowhere").is_none());
    let bad = val(
        r#"{"object":"list","data":[{"id":"example.a","display_name":"A","status":"enabled","pages":[{"id":"p","title":"P","route":"a/b","view":"v"}]}]}"#,
    );
    assert!(
        decode_catalog(&bad)
            .unwrap_err()
            .contains("one path segment")
    );
    let foreign = val(
        r#"{"object":"list","data":[{"id":"example.a","display_name":"A","status":"enabled","browser":{"digest":"d1","script_url":"/v1/extensions/example.b/assets/d1/e.js"}}]}"#,
    );
    assert!(decode_catalog(&foreign).unwrap_err().contains("assets"));
    let doc = build_extension_document("alert('</script>')", "body{}", &identity());
    assert!(doc.contains("script-src 'nonce-0a1b2c'") && doc.contains("connect-src 'none'"));
    let encoded = STANDARD.encode("alert('</script>')");
    assert!(doc.contains(&encoded) && doc.matches("</script>").count() == 1);
    let host = build_host_page("<p>\"hi\"</script>", "A \"page\" <b>", "0a1b2c");
    assert!(host.contains("sandbox=\"allow-scripts\"") && host.matches("</script>").count() == 1);
    assert!(host.contains("title=\"A &quot;page&quot; &lt;b&gt;\""));
}

#[test]
fn inbound_validation_permissions_and_response_budgets() {
    let id = identity();
    assert_eq!(
        parse_inbound(&message("ready", &val("{}")), &id),
        Some(ExtensionInbound::Ready)
    );
    let req_params = val(r#"{"requestId":"r1","method":"theme.getCurrent","params":{}}"#);
    let req = message("request", &req_params);
    let expected = ExtensionInbound::Request {
        request_id: "r1".into(),
        method: "theme.getCurrent".into(),
        params: Some(json!({})),
    };
    assert_eq!(parse_inbound(&req, &id), Some(expected));
    let mut bad_id = id.clone();
    bad_id.nonce = "ffff".into();
    assert!(parse_inbound(&req, &bad_id).is_none());
    let huge = json!({"requestId": "r2", "method": "m", "params": {"v": "x".repeat(40_000)}});
    assert!(parse_inbound(&message("request", &huge), &id).is_none());
    let deep = (0..25).fold(json!(1), |inner, _| json!([inner]));
    let deep_p = json!({"requestId": "r3", "method": "m", "params": deep});
    assert!(parse_inbound(&message("request", &deep_p), &id).is_none());
    let inc_msg = message("incompatible", &val(r#"{"sdkApiVersion":2}"#));
    let inc = ExtensionInbound::Incompatible {
        sdk_api_version: 2.0,
    };
    assert_eq!(parse_inbound(&inc_msg, &id), Some(inc));
    let granted = granted_host_methods(&["navigation".into()]);
    assert!(granted.contains(&"navigation.openPage".into()));
    assert!(granted.contains(&"theme.getCurrent".into()));
    assert!(!granted.contains(&"storage.user.get".into()));
    assert_eq!(
        host_method_permission("projects.create"),
        Some(Some("projects.write"))
    );
    assert!(host_method_permission("files.read").is_none());
    let large = json!("x".repeat(40_000));
    let resp = |req_id, method| val(&response_message(&id, req_id, method, &large));
    assert_eq!(
        resp("r2", "storage.user.get")["error"]["code"],
        "ResponseTooLarge"
    );
    assert_eq!(resp("r3", "sessions.listPage")["result"], large);
    let long = "e".repeat(600);
    let err = val(&error_response_message(&id, "r4", "HostError", &long));
    assert_eq!(
        err["error"]["message"].as_str().unwrap().len(),
        MAX_ERROR_CHARS
    );
    let init = val(&init_message(&id, &["b".into(), "a".into(), "a".into()]));
    assert_eq!(init["capabilities"], json!(["a", "b"]));
    assert!(event_message(&id, "theme.changed", &theme_result(false)).is_some());
    assert!(event_message(&id, "big", &large).is_none());
    assert!(dispose_message(&id).contains(r#""type":"dispose""#));
}

#[test]
fn parameters_and_storage_quotas() {
    let page = ExtensionPage {
        id: "p.home".into(),
        title: "P".into(),
        route: "home".into(),
        view: "v".into(),
    };
    let pages = [page];
    let route = |raw| page_route_param(Some(&val(raw)), &pages);
    assert_eq!(
        route(r#"{"pageId":"p.home","params":{"tab":2}}"#).unwrap(),
        "home"
    );
    assert_eq!(
        route(r#"{"pageId":"other"}"#).unwrap_err().code,
        "PermissionDenied"
    );
    assert!(route(r#"{"pageId":"p.home","params":{"x":[1]}}"#).is_err());
    assert!(session_id_param(Some(&val(r#"{"sessionId":""}"#))).is_err());
    let proj_p = val(r#"{"projectId":"p1"}"#);
    assert_eq!(
        new_session_project_param(Some(&proj_p)),
        Ok(Some("p1".into()))
    );
    let bad_url = external_url_param(Some(&val(r#"{"url":3}"#))).unwrap_err();
    assert_eq!(bad_url.code, "PermissionDenied");
    assert_eq!(
        project_name_param(Some(&val(r#"{"name":"  Docs  "}"#))).unwrap(),
        "Docs"
    );
    assert_eq!(
        storage_key_param(Some(&val(r#"{"key":"prefs.v1"}"#))).unwrap(),
        "prefs.v1"
    );
    let long_key = "k".repeat(129);
    for bad in ["", ".hidden", "a/b", long_key.as_str()] {
        let err = storage_key_param(Some(&json!({"key": bad}))).unwrap_err();
        assert_eq!(err.code, "InvalidKey");
    }
    let write = storage_write_param(Some(&val(r#"{"key":"k","value":{"a":[1,true]}}"#))).unwrap();
    assert!(write.json == r#"{"a":[1,true]}"# && write.size == 14);
    let over = json!({"key": "k", "value": "x".repeat(32 * 1024)});
    assert_eq!(
        storage_write_param(Some(&over)).unwrap_err().code,
        "QuotaExceeded"
    );
}

#[test]
fn bounded_projections() {
    let proj = project_result(Some("p1"), &"n".repeat(150), None).unwrap();
    assert_eq!(proj["name"].as_str().unwrap().chars().count(), 100);
    let one = (Some("p1".into()), "One".into(), None);
    let cached = cached_projects_result(&[one, (None, "L".into(), None)]);
    assert_eq!(cached, val(r#"[{"id":"p1","name":"One","icon":null}]"#));
    assert_eq!(
        pull_request_result(4, "T", "open", "http://example.com/pr/4"),
        Value::Null
    );
    assert_eq!(
        pull_request_result(4, "T", "open", "https://example.com/pr/4")["number"],
        json!(4)
    );
    let def_page = session_page_request(Some(&val("{}"))).unwrap();
    assert!(def_page.after.is_none() && def_page.limit == 25);
    for raw in [r#"{"limit":0}"#, r#"{"limit":1001}"#, r#"{"after":""}"#] {
        assert_eq!(
            session_page_request(Some(&val(raw))).unwrap_err().code,
            "InvalidParams"
        );
    }
    let page_res = |rows, has_more| {
        let last_id = None;
        session_page_result(&SessionRows {
            rows,
            has_more,
            last_id,
        })
    };
    let rows: Vec<_> = (0..400).map(|idx| row(&format!("conv_{idx}"))).collect();
    let res = page_res(rows, false).unwrap();
    let kept = res["sessions"].as_array().unwrap().len();
    assert!(kept > 0 && kept < 400 && res["hasMore"] == json!(true));
    assert_eq!(res["nextCursor"], json!(format!("conv_{}", kept - 1)));
    assert_eq!(page_res(Vec::new(), true).unwrap_err().code, "HostError");
    let cached = cached_sessions_result(&[row("a"), row("b")], 1);
    assert_eq!(cached.as_array().unwrap().len(), 1);
    let wire = json!({"data": [{"id": "a", "status": "waiting", "created_at": 1, "updated_at": 2, "title": "t".repeat(300)}], "has_more": false});
    let dec = decode_session_rows(&wire, 25).unwrap();
    assert_eq!(dec.rows[0].title.as_deref().unwrap().chars().count(), 256);
    assert!(decode_session_rows(&val(r#"{"data":[]}"#), 1).is_err());
}
