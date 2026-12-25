//! Request, URL, credential-header and error-mapping helpers.

use super::events::{add_connection_headers, malformed_answer};
use super::requests::{connected_base_url, encoded_body};
use super::{remote_browsers, terminals};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::HostedConnection;
use crate::client::test_support::prelude::*;
use crate::decisions::ResolveError;
use crate::http::HttpRequest;
use crate::remote_browser::RemoteBrowserError;
use crate::terminal::TerminalError;
use SessionError as E;

#[test]
fn encoding_url_error_and_connection_header_helpers() {
    let err = serde_json::from_str::<Value>("{").unwrap_err();
    let detail = format!("could not encode the request body: {err}");
    let resolve_err = ResolveError::Encode {
        message: "no".into(),
    };
    let req = || HttpRequest {
        method: "POST".into(),
        url: "https://h/upload".into(),
        headers: Vec::new(),
        body: None,
    };
    let (mut bare, mut authed) = (req(), req());
    add_connection_headers(None, &mut bare);
    let ep = ServerEndpoint::new("https://h/")
        .unwrap()
        .with_admin_view(false);
    let conn = HostedConnection::new(ep, Some(SecretString::new("token")), None).unwrap();
    add_connection_headers(Some(&conn), &mut authed);
    let has = |k, v: Option<&str>| {
        authed
            .headers
            .iter()
            .any(|h| h.name == k && v.is_none_or(|x| h.value == x))
    };
    asserts! { has("Authorization", None); has("Cookie", Some("omnigent_admin_view=off")); }
    chk! { connected_base_url("not a url") => Err(E::MalformedResponse { detail }) if detail.starts_with("connected base URL"); }
    eqs! {
        (encoded_body(Err(err)), encoded_body(Ok(vec![1]))) => (Err(E::MalformedResponse { detail }), Ok(vec![1]));
        (connected_base_url("https://h/").unwrap().as_str(), malformed_answer(&resolve_err)) => ("https://h/", E::MalformedResponse { detail: resolve_err.to_string() });
        (terminals::invalid_request("no".into()), remote_browsers::invalid_request("no".into()), bare.headers) => (TerminalError::InvalidRequest { detail: "no".into() }, RemoteBrowserError::InvalidRequest { detail: "no".into() }, Vec::new());
    }
}
