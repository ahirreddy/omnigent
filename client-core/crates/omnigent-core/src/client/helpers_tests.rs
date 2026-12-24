//! Request, URL, credential-header and error-mapping helpers.

use serde_json::Value;

use super::events::{add_connection_headers, malformed_answer};
use super::requests::{connected_base_url, encoded_body};
use super::{SessionError as E, remote_browsers, terminals};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::HostedConnection;
use crate::decisions::ResolveError;
use crate::http::HttpRequest;
use crate::remote_browser::RemoteBrowserError;
use crate::terminal::TerminalError;

#[test]
fn encoding_url_error_and_connection_header_helpers() {
    let err = serde_json::from_str::<Value>("{").unwrap_err();
    let detail = format!("could not encode the request body: {err}");
    assert_eq!(encoded_body(Err(err)), Err(E::MalformedResponse { detail }));
    assert_eq!(encoded_body(Ok(vec![1])), Ok(vec![1]));
    let bad = connected_base_url("not a url");
    assert!(
        matches!(bad, Err(E::MalformedResponse { detail }) if detail.starts_with("connected base URL"))
    );
    let ok = connected_base_url("https://h/").unwrap();
    assert_eq!(ok.as_str(), "https://h/");
    let resolve_err = ResolveError::Encode {
        message: "no".into(),
    };
    let want = E::MalformedResponse {
        detail: resolve_err.to_string(),
    };
    assert_eq!(malformed_answer(&resolve_err), want);
    let terminal_err = TerminalError::InvalidRequest {
        detail: "no".into(),
    };
    let browser_err = RemoteBrowserError::InvalidRequest {
        detail: "no".into(),
    };
    assert_eq!(terminals::invalid_request("no".into()), terminal_err);
    assert_eq!(remote_browsers::invalid_request("no".into()), browser_err);
    let req = || HttpRequest {
        method: "POST".into(),
        url: "https://h/upload".into(),
        headers: Vec::new(),
        body: None,
    };
    let mut bare = req();
    add_connection_headers(None, &mut bare);
    assert_eq!(bare.headers, []);
    let ep = ServerEndpoint::new("https://h/")
        .unwrap()
        .with_admin_view(false);
    let conn = HostedConnection::new(ep, Some(SecretString::new("token")), None).unwrap();
    let mut authed = req();
    add_connection_headers(Some(&conn), &mut authed);
    let has = |k, v: Option<&str>| {
        authed
            .headers
            .iter()
            .any(|h| h.name == k && v.is_none_or(|x| h.value == x))
    };
    assert!(has("Authorization", None) && has("Cookie", Some("omnigent_admin_view=off")));
}
