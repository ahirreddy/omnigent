//! Terminal REST request builders, resource/list decoders, and error fixtures.

use serde_json::Value;
use url::Url;

use super::*;
use crate::http::HttpResponse;

fn capture(name: &str) -> Value {
    let path = format!(
        "{}/../../fixtures/terminal/{name}",
        env!("CARGO_MANIFEST_DIR")
    );
    serde_json::from_str(&std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path}: {e}")))
        .unwrap()
}

#[allow(
    clippy::unnecessary_wraps,
    reason = "mirrors the host transport result the decoders take"
)]
fn response(capture: &Value) -> Result<HttpResponse, crate::http::TransportError> {
    Ok(HttpResponse {
        status: u16::try_from(capture["status"].as_u64().unwrap()).unwrap(),
        headers: Vec::new(),
        body: capture["body"].to_string().into_bytes(),
    })
}

#[test]
fn recorded_requests_and_resource_list_decoders() {
    let create = capture("recorded-create.json");
    let session = create["request"]["path"]
        .as_str()
        .unwrap()
        .trim_start_matches("/v1/sessions/")
        .split('/')
        .next()
        .unwrap();
    let endpoint =
        TerminalEndpoint::new(Url::parse("http://127.0.0.1:6798").unwrap(), session).unwrap();
    let req = endpoint
        .create_request(&CreateTerminal {
            terminal: "shell".into(),
            session_key: "u-cap001".into(),
        })
        .unwrap();
    assert!(
        req.url
            .ends_with(create["request"]["path"].as_str().unwrap())
    );
    assert_eq!(
        serde_json::from_slice::<Value>(req.body.as_deref().unwrap()).unwrap(),
        create["request"]["body"]
    );
    assert!(
        endpoint
            .list_request(&ListTerminals::default())
            .unwrap()
            .url
            .ends_with(
                capture("recorded-list.json")["request"]["path"]
                    .as_str()
                    .unwrap()
            )
    );

    let created = resource_response(response(&create)).unwrap();
    assert_eq!(
        (
            created.id.as_str(),
            created.terminal_name.as_str(),
            created.running
        ),
        ("terminal_shell_u-cap001", "shell", Some(true))
    );
    assert_eq!(
        resource_response(response(&capture("recorded-create-idempotent.json")))
            .unwrap()
            .id,
        created.id
    );
    assert_eq!(
        resource_response(response(&capture("recorded-get.json")))
            .unwrap()
            .id,
        created.id
    );

    let page = list_response(response(&capture("recorded-list.json"))).unwrap();
    let ids: Vec<&str> = page.terminals.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, ["terminal_shell_u-cap001", "terminal_tui_main"]);
    assert!(page.terminals[1].is_agent_terminal());
    let mut inventory = TerminalInventory::new(created.session_id.unwrap());
    inventory.apply_snapshot(page.terminals);
    assert_eq!(inventory.user_shells(0).len(), 1);
}

#[test]
fn recorded_errors_and_delete_outcomes() {
    assert!(matches!(
        resource_response(response(&capture("recorded-create-undeclared.json"))),
        Err(TerminalError::Rejected { status: 400, .. })
    ));
    assert!(matches!(
        resource_response(response(&capture("recorded-get-missing.json"))),
        Err(TerminalError::NotFound { .. })
    ));
    assert_eq!(
        delete_response(
            "terminal_shell_u-cap001",
            response(&capture("recorded-delete.json"))
        ),
        Ok(DeleteOutcome::Deleted)
    );
    assert_eq!(
        delete_response(
            "terminal_shell_u-cap001",
            response(&capture("recorded-delete-missing.json"))
        ),
        Ok(DeleteOutcome::AlreadyGone)
    );
}
