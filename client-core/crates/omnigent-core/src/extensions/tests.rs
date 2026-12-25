//! The extension bridge: catalog, documents, messages, permissions, and method parameters.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::testing::{asserts, chk, eqs};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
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
    if let (Some(t), Some(m)) = (obj.as_object_mut(), extra.as_object()) {
        t.extend(m.clone());
    }
    obj.to_string()
}
fn catalog_item(id: &str, nav: &str) -> Value {
    json!({"id": id, "display_name": id, "version": "1", "status": "enabled", "permissions": [], "primary_navigation": val(nav),
        "pages": [{"id": format!("{id}.home"), "title": "Home", "route": "home", "view": "home"}], "browser": {"declared": false, "has_styles": false}})
}
fn row(id: &str) -> ExtensionSessionRow {
    decode_session_rows(&json!({"data": [{"id": id, "status": "idle", "created_at": 1, "updated_at": 2, "title": "t".repeat(256), "workspace": "w".repeat(512)}], "has_more": false}), 1).unwrap().rows.remove(0)
}

#[test]
fn catalog_documents_and_inbound_validation() {
    let cat = json!({"object": "list", "data": [
        catalog_item("example.b", r#"[{"id":"b.second","label":"B","page":"example.b.home","order":5},{"id":"b.gone","label":"Gone","page":"example.b.missing","order":0}]"#),
        catalog_item("example.a", r#"[{"id":"a.first","label":"A","page":"example.a.home","order":5}]"#),
    ]});
    let exts = decode_catalog(&cat).unwrap();
    let foreign = val(
        r#"{"object":"list","data":[{"id":"example.a","display_name":"A","status":"enabled","browser":{"digest":"d1","script_url":"/v1/extensions/example.b/assets/d1/e.js"}}]}"#,
    );
    let id = identity();
    let doc = build_extension_document("alert('</script>')", "body{}", &id);
    let host = build_host_page("<p>\"hi\"</script>", "A \"page\" <b>", "0a1b2c");
    let req = message(
        "request",
        &val(r#"{"requestId":"r1","method":"theme.getCurrent","params":{}}"#),
    );
    let mut bad_id = id.clone();
    bad_id.nonce = "ffff".into();
    let deep = (0..25).fold(json!(1), |inner, _| json!([inner]));
    let granted = granted_host_methods(&["navigation".into()]);
    let large = json!("x".repeat(40_000));
    let r2 = val(&response_message(&id, "r2", "storage.user.get", &large));
    let err = val(&error_response_message(
        &id,
        "r4",
        "HostError",
        &"e".repeat(600),
    ));
    asserts! {
        decode_catalog(&foreign).unwrap_err().contains("assets");
        doc.contains("script-src 'nonce-0a1b2c'"); doc.contains("connect-src 'none'");
        doc.contains(&STANDARD.encode("alert('</script>')")); doc.matches("</script>").count() == 1;
        host.contains("sandbox=\"allow-scripts\""); host.contains("&quot;page&quot;");
        parse_inbound(&req, &bad_id).is_none(); parse_inbound(&message("request", &json!({"requestId": "r3", "method": "m", "params": deep})), &id).is_none();
        granted.contains(&"navigation.openPage".into()); !granted.contains(&"storage.user.get".into());
    }
    chk! { parse_inbound(&req, &id) => Some(ExtensionInbound::Request { .. }); }
    eqs! {
        navigation_entries(&exts).into_iter().map(|i| i.navigation.id).collect::<Vec<_>>() => ["a.first", "b.second"];
        (resolve_page(&exts, "example.b", "home").unwrap().1.id.as_str(), parse_inbound(&message("ready", &val("{}")), &id), host_method_permission("projects.create")) => ("example.b.home", Some(ExtensionInbound::Ready), Some(Some("projects.write")));
        (r2["error"]["code"].as_str(), val(&response_message(&id, "r3", "sessions.listPage", &large))["result"].clone(), err["error"]["message"].as_str().unwrap().len()) => (Some("ResponseTooLarge"), large, MAX_ERROR_CHARS);
    }
}

#[test]
fn params_storage_quotas_and_bounded_projections() {
    let pages = [ExtensionPage {
        id: "p.home".into(),
        title: "P".into(),
        route: "home".into(),
        view: "v".into(),
    }];
    for bad in ["", ".hidden", "a/b"] {
        assert_eq!(
            storage_key_param(Some(&json!({"key": bad})))
                .unwrap_err()
                .code,
            "InvalidKey"
        );
    }
    let write = storage_write_param(Some(&val(r#"{"key":"k","value":{"a":[1,true]}}"#))).unwrap();
    let proj = project_result(Some("p1"), &"n".repeat(150), None).unwrap();
    let rows: Vec<_> = (0..400).map(|i| row(&format!("conv_{i}"))).collect();
    let res = session_page_result(&SessionRows {
        rows,
        has_more: false,
        last_id: None,
    })
    .unwrap();
    let kept = res["sessions"].as_array().unwrap().len();
    let wire = json!({"data": [{"id": "a", "status": "waiting", "created_at": 1, "updated_at": 2, "title": "t".repeat(300)}], "has_more": false});
    asserts! { kept > 0; kept < 400; }
    eqs! {
        (page_route_param(Some(&val(r#"{"pageId":"p.home","params":{"tab":2}}"#)), &pages).unwrap().as_str(), page_route_param(Some(&val(r#"{"pageId":"other"}"#)), &pages).unwrap_err().code.as_str()) => ("home", "PermissionDenied");
        (storage_key_param(Some(&val(r#"{"key":"prefs.v1"}"#))).unwrap().as_str(), write.size, storage_write_param(Some(&json!({"key": "k", "value": "x".repeat(32 * 1024)}))).unwrap_err().code.as_str()) => ("prefs.v1", 14, "QuotaExceeded");
        (proj["name"].as_str().unwrap().chars().count(), pull_request_result(4, "T", "open", "http://example.com/pr/4"), session_page_request(Some(&val(r#"{"limit":0}"#))).unwrap_err().code.as_str()) => (100, Value::Null, "InvalidParams");
        (res["hasMore"].clone(), res["nextCursor"].clone(), session_page_result(&SessionRows { rows: Vec::new(), has_more: true, last_id: None }).unwrap_err().code.as_str()) => (json!(true), json!(format!("conv_{}", kept - 1)), "HostError");
        decode_session_rows(&wire, 25).unwrap().rows[0].title.as_deref().unwrap().chars().count() => 256;
    }
}
