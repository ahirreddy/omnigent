//! Terminal REST request builders, resource/list decoders, and error fixtures.

use serde_json::Value;
use url::Url;

use super::*;
use crate::client::test_support::fixture_json;
use crate::http::HttpResponse;

fn cap(name: &str) -> Value {
    fixture_json(&format!("terminal/{name}"))
}

fn resp(v: &Value) -> HttpResponse {
    let status = u16::try_from(v["status"].as_u64().unwrap()).unwrap();
    let body = v["body"].to_string().into_bytes();
    HttpResponse {
        status,
        headers: Vec::new(),
        body,
    }
}

fn res(name: &str) -> Result<TerminalResource, TerminalError> {
    resource_response(Ok(resp(&cap(name))))
}

#[test]
fn recorded_requests_decoders_errors_and_delete_outcomes() {
    let create = cap("recorded-create.json");
    let path = create["request"]["path"].as_str().unwrap();
    let sess = path
        .trim_start_matches("/v1/sessions/")
        .split('/')
        .next()
        .unwrap();
    let url = Url::parse("http://127.0.0.1:6798").unwrap();
    let ep = TerminalEndpoint::new(url, sess).unwrap();
    let body = CreateTerminal {
        terminal: "shell".into(),
        session_key: "u-cap001".into(),
    };
    let req = ep.create_request(&body).unwrap();
    let sent: Value = serde_json::from_slice(req.body.as_deref().unwrap()).unwrap();
    assert!(req.url.ends_with(path));
    assert_eq!(sent, create["request"]["body"]);
    let list_cap = cap("recorded-list.json");
    let list_req = ep.list_request(&ListTerminals::default()).unwrap();
    let list_path = list_cap["request"]["path"].as_str().unwrap();
    assert!(list_req.url.ends_with(list_path));
    let created = resource_response(Ok(resp(&create))).unwrap();
    assert_eq!(created.id, "terminal_shell_u-cap001");
    assert_eq!(created.terminal_name, "shell");
    assert_eq!(created.running, Some(true));
    for name in ["recorded-create-idempotent.json", "recorded-get.json"] {
        assert_eq!(res(name).unwrap().id, created.id, "{name}");
    }
    let page = list_response(Ok(resp(&list_cap))).unwrap();
    let ids: Vec<&str> = page.terminals.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, ["terminal_shell_u-cap001", "terminal_tui_main"]);
    assert!(page.terminals[1].is_agent_terminal());
    let mut inv = TerminalInventory::new(created.session_id.unwrap());
    inv.apply_snapshot(page.terminals);
    assert_eq!(inv.user_shells(0).len(), 1);
    for (name, want) in [
        ("recorded-create-undeclared.json", "Rejected { status: 400"),
        ("recorded-get-missing.json", "NotFound"),
    ] {
        let err = format!("{:?}", res(name).unwrap_err());
        assert!(err.contains(want), "{name}: {err}");
    }
    for (name, want) in [
        ("recorded-delete.json", DeleteOutcome::Deleted),
        ("recorded-delete-missing.json", DeleteOutcome::AlreadyGone),
    ] {
        let got = delete_response("terminal_shell_u-cap001", Ok(resp(&cap(name))));
        assert_eq!(got, Ok(want), "{name}");
    }
}
