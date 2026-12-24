//! Request, URL, credential-header and error-mapping helpers.

use serde_json::Value;

use super::SessionError;
use super::events::{add_connection_headers, malformed_answer};
use super::requests::{connected_base_url, encoded_body};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::HostedConnection;
use crate::decisions::ResolveError;
use crate::http::HttpRequest;

#[test]
fn encoding_url_and_error_helpers_map_failures() {
    let err = serde_json::from_str::<Value>("{").unwrap_err();
    let detail = err.to_string();
    assert_eq!(
        encoded_body(Err(err)),
        Err(SessionError::MalformedResponse {
            detail: format!("could not encode the request body: {detail}")
        })
    );
    assert_eq!(encoded_body(Ok(vec![1])), Ok(vec![1]));
    assert!(matches!(
        connected_base_url("not a url"),
        Err(SessionError::MalformedResponse { detail }) if detail.starts_with("connected base URL")
    ));
    assert_eq!(
        connected_base_url("https://h/").unwrap().as_str(),
        "https://h/"
    );

    let resolve_err = ResolveError::Encode {
        message: "no".into(),
    };
    assert_eq!(
        malformed_answer(&resolve_err),
        SessionError::MalformedResponse {
            detail: resolve_err.to_string()
        }
    );
    assert_eq!(
        super::terminals::invalid_request("no".into()),
        crate::terminal::TerminalError::InvalidRequest {
            detail: "no".into()
        }
    );
    assert_eq!(
        super::remote_browsers::invalid_request("no".into()),
        crate::remote_browser::RemoteBrowserError::InvalidRequest {
            detail: "no".into()
        }
    );
}

#[test]
fn add_connection_headers_attaches_bearer_and_admin_view_cookie() {
    let make = || HttpRequest {
        method: "POST".into(),
        url: "https://h/upload".into(),
        headers: Vec::new(),
        body: None,
    };
    let mut bare = make();
    add_connection_headers(None, &mut bare);
    assert_eq!(bare.headers, []);

    let endpoint = ServerEndpoint::new("https://h/")
        .unwrap()
        .with_admin_view(false);
    let connection =
        HostedConnection::new(endpoint, Some(SecretString::new("token")), None).unwrap();
    let mut authed = make();
    add_connection_headers(Some(&connection), &mut authed);
    assert!(authed.headers.iter().any(|h| h.name == "Authorization"));
    assert!(
        authed
            .headers
            .iter()
            .any(|h| h.name == "Cookie" && h.value == "omnigent_admin_view=off")
    );
}
