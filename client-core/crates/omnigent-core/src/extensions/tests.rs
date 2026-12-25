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
    let mut obj = json!({"source": EXTENSION_RPC_SOURCE, "type": kind,
        "extensionId": "example.hello-page", "pageId": "example.hello-page.home",
        "view": "hello", "nonce": "0a1b2c", "apiVersion": 1});
    if let (Some(t), Some(m)) = (obj.as_object_mut(), extra.as_object()) {
        t.extend(m.clone());
    }
    obj.to_string()
}
fn catalog_item(id: &str, nav: &str) -> Value {
    json!({"id": id, "display_name": id, "version": "1", "status": "enabled",
        "permissions": [], "primary_navigation": val(nav),
        "pages": [{"id": format!("{id}.home"), "title": "Home", "route": "home", "view": "home"}],
        "browser": {"declared": false, "has_styles": false}})
}
fn row(id: &str) -> ExtensionSessionRow {
    let wire = json!({"data": [{"id": id, "status": "idle", "created_at": 1, "updated_at": 2,
        "title": "t".repeat(256), "workspace": "w".repeat(512)}], "has_more": false});
    decode_session_rows(&wire, 1).unwrap().rows.remove(0)
}

#[test]
fn catalog_documents_and_inbound_validation() {
    let nav_b = r#"[{"id":"b.second","label":"B","page":"example.b.home","order":5},{"id":"b.gone","label":"Gone","page":"example.b.missing","order":0}]"#;
    let nav_a = r#"[{"id":"a.first","label":"A","page":"example.a.home","order":5}]"#;
    let cat = json!({"object": "list", "data": [catalog_item("example.b", nav_b), catalog_item("example.a", nav_a)]});
    let exts = decode_catalog(&cat).unwrap();
    let nav: Vec<_> = navigation_entries(&exts)
        .into_iter()
        .map(|i| i.navigation.id)
        .collect();
    assert_eq!(nav, ["a.first", "b.second"]);
    assert_eq!(
        resolve_page(&exts, "example.b", "home").unwrap().1.id,
        "example.b.home"
    );
    let foreign = val(
        r#"{"object":"list","data":[{"id":"example.a","display_name":"A","status":"enabled","browser":{"digest":"d1","script_url":"/v1/extensions/example.b/assets/d1/e.js"}}]}"#,
    );
    assert!(decode_catalog(&foreign).unwrap_err().contains("assets"));
    let id = identity();
    let doc = build_extension_document("alert('</script>')", "body{}", &id);
    assert!(doc.contains("script-src 'nonce-0a1b2c'") && doc.contains("connect-src 'none'"));
    assert!(
        doc.contains(&STANDARD.encode("alert('</script>')"))
            && doc.matches("</script>").count() == 1
    );
    let host = build_host_page("<p>\"hi\"</script>", "A \"page\" <b>", "0a1b2c");
    assert!(host.contains("sandbox=\"allow-scripts\"") && host.contains("&quot;page&quot;"));
    assert_eq!(
        parse_inbound(&message("ready", &val("{}")), &id),
        Some(ExtensionInbound::Ready)
    );
    let req = message(
        "request",
        &val(r#"{"requestId":"r1","method":"theme.getCurrent","params":{}}"#),
    );
    assert!(matches!(
        parse_inbound(&req, &id),
        Some(ExtensionInbound::Request { .. })
    ));
    let mut bad_id = id.clone();
    bad_id.nonce = "ffff".into();
    assert!(parse_inbound(&req, &bad_id).is_none());
    let deep = (0..25).fold(json!(1), |inner, _| json!([inner]));
    assert!(
        parse_inbound(
            &message(
                "request",
                &json!({"requestId": "r3", "method": "m", "params": deep})
            ),
            &id
        )
        .is_none()
    );
    let granted = granted_host_methods(&["navigation".into()]);
    assert!(
        granted.contains(&"navigation.openPage".into())
            && !granted.contains(&"storage.user.get".into())
    );
    assert_eq!(
        host_method_permission("projects.create"),
        Some(Some("projects.write"))
    );
    let large = json!("x".repeat(40_000));
    let r2 = val(&response_message(&id, "r2", "storage.user.get", &large));
    assert_eq!(r2["error"]["code"], "ResponseTooLarge");
    assert_eq!(
        val(&response_message(&id, "r3", "sessions.listPage", &large))["result"],
        large
    );
    let err = val(&error_response_message(
        &id,
        "r4",
        "HostError",
        &"e".repeat(600),
    ));
    assert_eq!(
        err["error"]["message"].as_str().unwrap().len(),
        MAX_ERROR_CHARS
    );
}

#[test]
fn params_storage_quotas_and_bounded_projections() {
    let pages = [ExtensionPage {
        id: "p.home".into(),
        title: "P".into(),
        route: "home".into(),
        view: "v".into(),
    }];
    assert_eq!(
        page_route_param(
            Some(&val(r#"{"pageId":"p.home","params":{"tab":2}}"#)),
            &pages
        )
        .unwrap(),
        "home"
    );
    assert_eq!(
        page_route_param(Some(&val(r#"{"pageId":"other"}"#)), &pages)
            .unwrap_err()
            .code,
        "PermissionDenied"
    );
    assert_eq!(
        storage_key_param(Some(&val(r#"{"key":"prefs.v1"}"#))).unwrap(),
        "prefs.v1"
    );
    for bad in ["", ".hidden", "a/b"] {
        assert_eq!(
            storage_key_param(Some(&json!({"key": bad})))
                .unwrap_err()
                .code,
            "InvalidKey"
        );
    }
    let write = storage_write_param(Some(&val(r#"{"key":"k","value":{"a":[1,true]}}"#))).unwrap();
    assert_eq!(write.size, 14);
    let over = json!({"key": "k", "value": "x".repeat(32 * 1024)});
    assert_eq!(
        storage_write_param(Some(&over)).unwrap_err().code,
        "QuotaExceeded"
    );
    let proj = project_result(Some("p1"), &"n".repeat(150), None).unwrap();
    assert_eq!(proj["name"].as_str().unwrap().chars().count(), 100);
    assert_eq!(
        pull_request_result(4, "T", "open", "http://example.com/pr/4"),
        Value::Null
    );
    assert_eq!(
        session_page_request(Some(&val(r#"{"limit":0}"#)))
            .unwrap_err()
            .code,
        "InvalidParams"
    );
    let rows: Vec<_> = (0..400).map(|i| row(&format!("conv_{i}"))).collect();
    let res = session_page_result(&SessionRows {
        rows,
        has_more: false,
        last_id: None,
    })
    .unwrap();
    let kept = res["sessions"].as_array().unwrap().len();
    assert!(kept > 0 && kept < 400 && res["hasMore"] == json!(true));
    assert_eq!(res["nextCursor"], json!(format!("conv_{}", kept - 1)));
    let empty_more = SessionRows {
        rows: Vec::new(),
        has_more: true,
        last_id: None,
    };
    assert_eq!(
        session_page_result(&empty_more).unwrap_err().code,
        "HostError"
    );
    let wire = json!({"data": [{"id": "a", "status": "waiting", "created_at": 1, "updated_at": 2, "title": "t".repeat(300)}], "has_more": false});
    assert_eq!(
        decode_session_rows(&wire, 25).unwrap().rows[0]
            .title
            .as_deref()
            .unwrap()
            .chars()
            .count(),
        256
    );
}
