//! The extension bridge: catalog, documents, messages, permissions, and method parameters.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};

use super::*;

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
    let mut message = json!({
        "source": EXTENSION_RPC_SOURCE, "type": kind, "extensionId": "example.hello-page",
        "pageId": "example.hello-page.home", "view": "hello", "nonce": "0a1b2c", "apiVersion": 1,
    });
    if let (Some(target), Some(extra)) = (message.as_object_mut(), extra.as_object()) {
        target.extend(extra.clone());
    }
    message.to_string()
}

fn catalog_item(id: &str, navigation: &Value) -> Value {
    json!({"id": id, "display_name": id, "version": "1", "status": "enabled",
           "permissions": [], "pages": [{"id": format!("{id}.home"), "title": "Home",
           "route": "home", "view": "home"}], "primary_navigation": navigation,
           "browser": {"declared": false, "has_styles": false}})
}

fn row(id: &str) -> ExtensionSessionRow {
    ExtensionSessionRow {
        id: id.into(),
        title: Some("t".repeat(256)),
        title_provisional: false,
        status: "idle".into(),
        unread: false,
        workspace: Some("w".repeat(512)),
        git_branch: None,
        project_id: None,
        created_at: 1.0,
        updated_at: 2.0,
    }
}

#[test]
fn catalog_navigation_csp_documents_and_host_framing() {
    let catalog = json!({"object": "list", "data": [
        catalog_item("example.b", &json!([
            {"id": "b.second", "label": "B", "page": "example.b.home", "icon": null, "order": 5},
            {"id": "b.gone", "label": "Gone", "page": "example.b.missing", "order": 0}])),
        catalog_item("example.a", &json!([
            {"id": "a.first", "label": "A", "page": "example.a.home", "icon": "search", "order": 5}])),
    ]});
    let extensions = decode_catalog(&catalog).unwrap();
    assert_eq!(
        navigation_entries(&extensions)
            .iter()
            .map(|e| e.navigation.id.as_str())
            .collect::<Vec<_>>(),
        ["a.first", "b.second"]
    );
    assert_eq!(
        resolve_page(&extensions, "example.b", "home").unwrap().1.id,
        "example.b.home"
    );
    assert!(resolve_page(&extensions, "example.b", "nowhere").is_none());

    let bad_route = json!({"object": "list", "data": [{"id": "example.a", "display_name": "A",
        "status": "enabled", "pages": [{"id": "p", "title": "P", "route": "a/b", "view": "v"}]}]});
    assert!(
        decode_catalog(&bad_route)
            .unwrap_err()
            .contains("one path segment")
    );
    let foreign = json!({"object": "list", "data": [{"id": "example.a", "display_name": "A",
        "status": "enabled", "browser": {"digest": "d1", "script_url": "/v1/extensions/example.b/assets/d1/e.js"}}]});
    assert!(decode_catalog(&foreign).unwrap_err().contains("assets"));

    let doc = build_extension_document("alert('</script>')", "body{}", &identity());
    assert!(doc.contains("script-src 'nonce-0a1b2c'") && doc.contains("connect-src 'none'"));
    assert!(
        doc.contains(&STANDARD.encode("alert('</script>')"))
            && doc.matches("</script>").count() == 1
    );
    let host = build_host_page("<p>\"hi\"</script>", "A \"page\" <b>", "0a1b2c");
    assert!(
        host.contains("sandbox=\"allow-scripts\"")
            && host.contains("title=\"A &quot;page&quot; &lt;b&gt;\"")
    );
    assert_eq!(host.matches("</script>").count(), 1);
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn inbound_validation_permissions_and_response_budgets() {
    let id = identity();
    assert_eq!(
        parse_inbound(&message("ready", &json!({})), &id),
        Some(ExtensionInbound::Ready)
    );
    let req = message(
        "request",
        &json!({"requestId": "r1", "method": "theme.getCurrent", "params": {}}),
    );
    assert_eq!(
        parse_inbound(&req, &id),
        Some(ExtensionInbound::Request {
            request_id: "r1".into(),
            method: "theme.getCurrent".into(),
            params: Some(json!({}))
        })
    );
    assert_eq!(
        parse_inbound(
            &req,
            &ExtensionIdentity {
                nonce: "ffff".into(),
                ..id.clone()
            }
        ),
        None
    );
    let huge = message(
        "request",
        &json!({"requestId": "r2", "method": "m", "params": {"v": "x".repeat(40_000)}}),
    );
    assert_eq!(parse_inbound(&huge, &id), None);
    let deep = (0..25).fold(json!(1), |inner, _| json!([inner]));
    assert_eq!(
        parse_inbound(
            &message(
                "request",
                &json!({"requestId": "r3", "method": "m", "params": deep})
            ),
            &id
        ),
        None
    );
    assert_eq!(
        parse_inbound(&message("incompatible", &json!({"sdkApiVersion": 2})), &id),
        Some(ExtensionInbound::Incompatible {
            sdk_api_version: 2.0
        })
    );

    let granted = granted_host_methods(&["navigation".to_owned()]);
    assert!(
        granted.contains(&"navigation.openPage".to_owned())
            && granted.contains(&"theme.getCurrent".to_owned())
            && !granted.contains(&"storage.user.get".to_owned())
    );
    assert_eq!(
        host_method_permission("projects.create"),
        Some(Some("projects.write"))
    );
    assert_eq!(host_method_permission("files.read"), None);

    let large = json!("x".repeat(40_000));
    let refused: Value =
        serde_json::from_str(&response_message(&id, "r2", "storage.user.get", &large)).unwrap();
    assert_eq!(refused["error"]["code"], "ResponseTooLarge");
    let paged: Value =
        serde_json::from_str(&response_message(&id, "r3", "sessions.listPage", &large)).unwrap();
    assert_eq!(paged["result"], large);
    let err: Value = serde_json::from_str(&error_response_message(
        &id,
        "r4",
        "HostError",
        &"e".repeat(600),
    ))
    .unwrap();
    assert_eq!(
        err["error"]["message"].as_str().unwrap().len(),
        MAX_ERROR_CHARS
    );
    let init: Value = serde_json::from_str(&init_message(
        &id,
        &["b".to_owned(), "a".to_owned(), "a".to_owned()],
    ))
    .unwrap();
    assert_eq!(init["capabilities"], json!(["a", "b"]));
    assert!(
        event_message(&id, "theme.changed", &theme_result(false)).is_some()
            && event_message(&id, "big", &large).is_none()
    );
    assert!(dispose_message(&id).contains(r#""type":"dispose""#));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn parameters_storage_quotas_and_bounded_projections() {
    let pages = [ExtensionPage {
        id: "p.home".into(),
        title: "P".into(),
        route: "home".into(),
        view: "v".into(),
    }];
    assert_eq!(
        page_route_param(
            Some(&json!({"pageId": "p.home", "params": {"tab": 2}})),
            &pages
        )
        .unwrap(),
        "home"
    );
    assert_eq!(
        page_route_param(Some(&json!({"pageId": "other"})), &pages)
            .unwrap_err()
            .code,
        "PermissionDenied"
    );
    assert!(
        page_route_param(
            Some(&json!({"pageId": "p.home", "params": {"x": [1]}})),
            &pages
        )
        .is_err()
    );
    assert!(session_id_param(Some(&json!({"sessionId": ""}))).is_err());
    assert_eq!(
        new_session_project_param(Some(&json!({"projectId": "p1"}))),
        Ok(Some("p1".to_owned()))
    );
    assert_eq!(
        external_url_param(Some(&json!({"url": 3})))
            .unwrap_err()
            .code,
        "PermissionDenied"
    );
    assert_eq!(
        project_name_param(Some(&json!({"name": "  Docs  "}))).unwrap(),
        "Docs"
    );

    assert_eq!(
        storage_key_param(Some(&json!({"key": "prefs.v1"}))).unwrap(),
        "prefs.v1"
    );
    for bad in [
        json!(""),
        json!(".hidden"),
        json!("a/b"),
        json!("k".repeat(129)),
    ] {
        assert_eq!(
            storage_key_param(Some(&json!({"key": bad})))
                .unwrap_err()
                .code,
            "InvalidKey"
        );
    }
    let write = storage_write_param(Some(&json!({"key": "k", "value": {"a": [1, true]}}))).unwrap();
    assert_eq!((write.json.as_str(), write.size), (r#"{"a":[1,true]}"#, 14));
    assert_eq!(
        storage_write_param(Some(&json!({"key": "k", "value": "x".repeat(32 * 1024)})))
            .unwrap_err()
            .code,
        "QuotaExceeded"
    );

    assert_eq!(
        project_result(Some("p1"), &"n".repeat(150), None).unwrap()["name"]
            .as_str()
            .unwrap()
            .chars()
            .count(),
        100
    );
    assert_eq!(
        cached_projects_result(&[
            (Some("p1".into()), "One".into(), None),
            (None, "L".into(), None)
        ]),
        json!([{"id": "p1", "name": "One", "icon": null}])
    );
    assert_eq!(
        pull_request_result(4, "T", "open", "http://example.com/pr/4"),
        Value::Null
    );
    assert_eq!(
        pull_request_result(4, "T", "open", "https://example.com/pr/4")["number"],
        json!(4)
    );

    assert_eq!(
        session_page_request(Some(&json!({}))).unwrap(),
        SessionPageRequest {
            after: None,
            limit: 25
        }
    );
    for bad in [
        json!({"limit": 0}),
        json!({"limit": 1001}),
        json!({"after": ""}),
    ] {
        assert_eq!(
            session_page_request(Some(&bad)).unwrap_err().code,
            "InvalidParams"
        );
    }
    let rows: Vec<_> = (0..400).map(|i| row(&format!("conv_{i}"))).collect();
    let result = session_page_result(&SessionRows {
        rows,
        has_more: false,
        last_id: None,
    })
    .unwrap();
    let kept = result["sessions"].as_array().unwrap().len();
    assert!(
        kept > 0
            && kept < 400
            && result["hasMore"] == json!(true)
            && result["nextCursor"] == json!(format!("conv_{}", kept - 1))
    );
    assert_eq!(
        session_page_result(&SessionRows {
            rows: Vec::new(),
            has_more: true,
            last_id: None
        })
        .unwrap_err()
        .code,
        "HostError"
    );
    assert_eq!(
        cached_sessions_result(&[row("a"), row("b")], 1)
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let decoded = decode_session_rows(&json!({"data": [{"id": "a", "status": "waiting", "created_at": 1, "updated_at": 2, "title": "t".repeat(300)}], "has_more": false}), 25).unwrap();
    assert_eq!(decoded.rows[0].title.as_ref().unwrap().chars().count(), 256);
    assert!(decode_session_rows(&json!({"data": []}), 1).is_err());
}
