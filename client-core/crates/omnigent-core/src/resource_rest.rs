//! Shared REST endpoint, status classification, and delete decoding for session resources (terminals and remote browsers).

#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use serde_json::Value;
use url::Url;

use crate::attachments::policy::is_identifier;
use crate::http::{ErrorBody, HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::macros::{build, choose, lut, methods, pub_enums};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum DeleteOutcome { Deleted, AlreadyGone }
    #[derive(Debug, Clone, PartialEq, Eq)] pub(crate) enum ResourceHttpError {
        Transport(TransportError),
        Redirected { status: u16 },
        Unauthorized { reason: String },
        Forbidden { reason: String },
        NotFound { reason: String },
        RunnerUnavailable { status: u16, code: Option<String>, reason: String },
        Rejected { status: u16, message: String },
        HttpStatus { status: u16, reason: String },
    }
}

methods! {
    pub(crate) fn validate_endpoint(server_url: &Url, session_id: &str) -> Result<(), EndpointError> {
        if !is_identifier(session_id) {
            return Err(EndpointError::InvalidIdentifier(session_id.to_owned()));
        }
        if !matches!(server_url.scheme(), "http" | "https") || !server_url.has_host() {
            return Err(EndpointError::InvalidRequest(format!("server URL must be http(s) with a host, not {server_url}")));
        }
        Ok(())
    }
    pub(crate) fn resource_url(server_url: &Url, session_id: &str, segments: &[&str]) -> Url {
        let mut url = server_url.clone();
        let mut path = format!("{}/v1/sessions/{session_id}/resources", server_url.path().trim_end_matches('/'));
        for segment in segments { path.push('/'); path.push_str(segment); }
        url.set_path(&path);
        url.set_query(None);
        url.set_fragment(None);
        url
    }
    pub(crate) fn json_request(method: &str, url: Url, body: Option<Vec<u8>>) -> HttpRequest {
        let mut headers = vec![HttpHeader::new("Accept", "application/json")];
        if body.is_some() { headers.push(HttpHeader::new("Content-Type", "application/json")); }
        build! { HttpRequest { method: method.to_owned(), url: url.into(), headers, body } }
    }
    pub(crate) fn ws_request(url: Url) -> HttpRequest {
        build! { HttpRequest { method: "GET".to_owned(), url: url.into(), headers: Vec::new(), body: None } }
    }
    pub(crate) fn websocket_url(mut url: Url) -> Result<Url, String> {
        let scheme = choose! { url.scheme() == "https" => "wss"; "ws" };
        url.set_scheme(scheme).map_err(|()| format!("cannot use the {scheme} scheme for {url}"))?;
        Ok(url)
    }
    pub(crate) fn error_reason(body: &[u8], status: u16) -> String {
        let parsed = ErrorBody::from_bytes(body);
        parsed.message.or(parsed.detail_json).unwrap_or_else(|| format!("HTTP {status}"))
    }
    pub(crate) fn check_response(result: Result<HttpResponse, TransportError>, ok: &[u16]) -> Result<HttpResponse, ResourceHttpError> {
        let response = result.map_err(ResourceHttpError::Transport)?;
        if ok.contains(&response.status) { return Ok(response); }
        let parsed = ErrorBody::from_bytes(&response.body);
        let status = response.status;
        let reason = parsed.message.or(parsed.detail_json).unwrap_or_else(|| format!("HTTP {status}"));
        Err(lut! { status;
            300..=399 => ResourceHttpError::Redirected { status };
            401 => ResourceHttpError::Unauthorized { reason };
            403 => ResourceHttpError::Forbidden { reason };
            404 => ResourceHttpError::NotFound { reason };
            409 | 502 | 503 => ResourceHttpError::RunnerUnavailable { status, code: parsed.code, reason };
            400..=499 => ResourceHttpError::Rejected { status, message: reason };
            _ => ResourceHttpError::HttpStatus { status, reason };
        })
    }
    pub(crate) fn decode_json(response: &HttpResponse) -> Result<Value, String> {
        serde_json::from_slice(&response.body).map_err(|e| e.to_string())
    }
    pub(crate) fn decode_delete(body: &Value, expected_id: &str, require_explicit: bool) -> Result<DeleteOutcome, String> {
        if require_explicit {
            let confirmed = body.get("deleted").and_then(Value::as_bool) == Some(true)
                && body.get("id").and_then(Value::as_str) == Some(expected_id);
            return choose! { confirmed => Ok(DeleteOutcome::Deleted); Err(format!("the delete of {expected_id} was not confirmed: {body}")) };
        }
        if let Some(id) = body.get("id").and_then(Value::as_str) && id != expected_id {
            return Err(format!("delete acknowledged {id:?}, not {expected_id:?}"));
        }
        lut! { body.get("deleted");
            Some(Value::Bool(true)) | None => Ok(DeleteOutcome::Deleted);
            Some(other) => Err(format!("deleted is {other}, not true"));
        }
    }
}

pub(crate) enum EndpointError {
    InvalidIdentifier(String),
    InvalidRequest(String),
}
