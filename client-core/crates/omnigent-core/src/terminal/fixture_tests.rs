//! Terminal REST request builders, resource/list decoders, and error fixtures.

use super::*;
use crate::{
    client::test_support::fixture_json,
    http::HttpResponse,
    testing::{asserts, dbg_has, eqs, for_cases},
};
use serde_json::Value;
use url::Url;
fn cap(name: &str) -> Value {
    fixture_json(&format!("terminal/{name}"))
}
fn resp(v: &Value) -> HttpResponse {
    HttpResponse {
        status: u16::try_from(v["status"].as_u64().unwrap()).unwrap(),
        headers: Vec::new(),
        body: v["body"].to_string().into_bytes(),
    }
}
fn res(name: &str) -> Result<TerminalResource, TerminalError> {
    resource_response(Ok(resp(&cap(name))))
}

#[test]
fn recorded_requests_decoders_errors_and_delete_outcomes() {
    let (create, list_cap) = (cap("recorded-create.json"), cap("recorded-list.json"));
    let path = create["request"]["path"].as_str().unwrap();
    let sess = path
        .trim_start_matches("/v1/sessions/")
        .split('/')
        .next()
        .unwrap();
    let ep = TerminalEndpoint::new(Url::parse("http://127.0.0.1:6798").unwrap(), sess).unwrap();
    let req = ep
        .create_request(&CreateTerminal {
            terminal: "shell".into(),
            session_key: "u-cap001".into(),
        })
        .unwrap();
    let sent: Value = serde_json::from_slice(req.body.as_deref().unwrap()).unwrap();
    let list_req = ep.list_request(&ListTerminals::default()).unwrap();
    let created = resource_response(Ok(resp(&create))).unwrap();
    let page = list_response(Ok(resp(&list_cap))).unwrap();
    let ids: Vec<String> = page.terminals.iter().map(|t| t.id.clone()).collect();
    let is_agent = page.terminals[1].is_agent_terminal();
    let mut inv = TerminalInventory::new(created.session_id.unwrap());
    inv.apply_snapshot(page.terminals);
    for name in ["recorded-create-idempotent.json", "recorded-get.json"] {
        assert_eq!(res(name).unwrap().id, created.id, "{name}");
    }
    for_cases! { (name, want) in { ("recorded-create-undeclared.json", "Rejected { status: 400"); ("recorded-get-missing.json", "NotFound"); } { dbg_has(&res(name).unwrap_err(), want); } }
    for_cases! { (name, want) in { ("recorded-delete.json", DeleteOutcome::Deleted); ("recorded-delete-missing.json", DeleteOutcome::AlreadyGone); } { assert_eq!(delete_response("terminal_shell_u-cap001", Ok(resp(&cap(name)))), Ok(want), "{name}"); } }
    eqs! {
        sent => create["request"]["body"];
        (created.id.as_str(), created.terminal_name.as_str(), created.running) => ("terminal_shell_u-cap001", "shell", Some(true));
        ids => ["terminal_shell_u-cap001", "terminal_tui_main"];
        inv.user_shells(0).len() => 1;
    }
    asserts! { req.url.ends_with(path); list_req.url.ends_with(list_cap["request"]["path"].as_str().unwrap()); is_agent; }
}
