//! Terminal lifecycle REST: request builders and response decoders.

use serde_json::{Map, Value};
use url::Url;

use super::resource::{TerminalPage, TerminalResource};
use crate::attachments::policy::is_identifier;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const MAX_TERMINAL_PAGE: u32 = 1000 => "The largest page the list route accepts.";
    pub const MAX_TERMINAL_NAME_LEN: usize = 128 => "Longest terminal name accepted in a create request.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum TerminalError {
        #[error("invalid identifier {value:?}")] InvalidIdentifier { value: String },
        #[error("invalid terminal request: {detail}")] InvalidRequest { detail: String },
        #[error("Connect to the server before using terminals.")] NotConnected,
        #[error("not signed in: {reason}")] Unauthorized { reason: String },
        #[error("not allowed: {reason}")] Forbidden { reason: String },
        #[error("not found: {reason}")] NotFound { reason: String },
        #[error("the session's runner is unavailable (HTTP {status}): {reason}")] RunnerUnavailable { status: u16, reason: String },
        #[error("{message}")] Rejected { status: u16, message: String },
        #[error("the server redirected the terminal request (HTTP {status})")] Redirected { status: u16 },
        #[error("terminal request failed with HTTP {status}: {reason}")] HttpStatus { status: u16, reason: String },
        #[error("could not reach the server: {0}")] Transport(TransportError),
        #[error("terminal response is malformed: {detail}")] MalformedResponse { detail: String },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum ListOrder { Ascending, Descending }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum DeleteOutcome { Deleted, AlreadyGone }
    #[derive(Debug, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ShellActivity {
        Idle, Busy { foreground: Option<String>, background_jobs: Option<u32> }, Unknown,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ListTerminals { pub limit: u32, pub after: Option<String>, pub order: ListOrder }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct CreateTerminal { pub terminal: String, pub session_key: String }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct AttachOptions { pub read_only: bool, pub slice_key: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct TerminalEndpoint { pub server_url: Url, pub session_id: String }
}

impl TerminalError {
    methods! { #[must_use] pub const fn requires_sign_in(&self) -> bool => "Whether the user must sign in again." { matches!(self, Self::Unauthorized { .. } | Self::NotConnected) } }
}

impl Default for ListTerminals {
    fn default() -> Self {
        Self {
            limit: MAX_TERMINAL_PAGE,
            after: None,
            order: ListOrder::Ascending,
        }
    }
}

impl CreateTerminal {
    methods! {
        #[must_use] pub fn new_shell(terminal: impl Into<String>, entropy: u64) -> Self => "A create for `terminal` with a fresh user key derived from `entropy`." {
            Self { terminal: terminal.into(), session_key: user_session_key(entropy) }
        }
    }
}

impl TerminalEndpoint {
    methods! {
        pub fn new(server_url: Url, session_id: impl Into<String>) -> Result<Self, TerminalError> => "An endpoint for `session_id` on `server_url`.\n# Errors\n[`TerminalError::InvalidIdentifier`] for a malformed session id, and [`TerminalError::InvalidRequest`] for a base URL that is not `http(s)`." {
            let session_id = session_id.into();
            identifier(&session_id)?;
            if !matches!(server_url.scheme(), "http" | "https") || !server_url.has_host() {
                return Err(TerminalError::InvalidRequest { detail: format!("server URL must be http(s) with a host, not {server_url}") });
            }
            Ok(Self { server_url, session_id })
        }
        fn url(&self, terminal_id: Option<&str>, suffix: Option<&str>) -> Url {
            let mut url = self.server_url.clone();
            let mut path = format!("{}/v1/sessions/{}/resources/terminals", self.server_url.path().trim_end_matches('/'), self.session_id);
            for part in [terminal_id, suffix].into_iter().flatten() { path.push('/'); path.push_str(part); }
            url.set_path(&path); url.set_query(None); url.set_fragment(None);
            url
        }
        pub fn list_request(&self, query: &ListTerminals) -> Result<HttpRequest, TerminalError> => "`GET …/resources/terminals` for one page.\n# Errors\n[`TerminalError::InvalidRequest`] or [`TerminalError::InvalidIdentifier`]." {
            if !(1..=MAX_TERMINAL_PAGE).contains(&query.limit) { return Err(TerminalError::InvalidRequest { detail: format!("limit {} is outside 1..={MAX_TERMINAL_PAGE}", query.limit) }); }
            let mut url = self.url(None, None);
            {
                let mut pairs = url.query_pairs_mut();
                pairs.append_pair("limit", &query.limit.to_string())
                    .append_pair("order", lut! { query.order; ListOrder::Ascending => "asc"; ListOrder::Descending => "desc"; });
                if let Some(after) = &query.after { identifier(after)?; pairs.append_pair("after", after); }
            }
            Ok(json_request("GET", url, None))
        }
        pub fn create_request(&self, create: &CreateTerminal) -> Result<HttpRequest, TerminalError> => "`POST …/resources/terminals`.\n# Errors\n[`TerminalError::InvalidRequest`] or [`TerminalError::InvalidIdentifier`]." {
            let name = create.terminal.trim();
            if name.is_empty() || name.len() > MAX_TERMINAL_NAME_LEN || name.chars().any(char::is_control) {
                return Err(TerminalError::InvalidRequest { detail: format!("terminal name {:?} is empty, too long or has controls", create.terminal) });
            }
            identifier(&create.session_key)?;
            let mut body = Map::new();
            body.insert("terminal".to_owned(), Value::String(name.to_owned()));
            body.insert("session_key".to_owned(), Value::String(create.session_key.clone()));
            Ok(json_request("POST", self.url(None, None), Some(Value::Object(body).to_string().into_bytes())))
        }
        fn id_req(&self, method: &str, id: &str, suffix: Option<&str>) -> Result<HttpRequest, TerminalError> {
            identifier(id)?;
            Ok(json_request(method, self.url(Some(id), suffix), None))
        }
        pub fn get_request(&self, terminal_id: &str) -> Result<HttpRequest, TerminalError> => "`GET …/resources/terminals/{terminal_id}`.\n# Errors\n[`TerminalError::InvalidIdentifier`]." { self.id_req("GET", terminal_id, None) }
        pub fn shell_activity_request(&self, terminal_id: &str) -> Result<HttpRequest, TerminalError> => "Read-only foreground and background job check before closing a shell.\n# Errors\nAn invalid terminal identifier is rejected locally." { self.id_req("GET", terminal_id, Some("shell")) }
        pub fn delete_request(&self, terminal_id: &str) -> Result<HttpRequest, TerminalError> => "`DELETE …/resources/terminals/{terminal_id}`.\n# Errors\n[`TerminalError::InvalidIdentifier`]." { self.id_req("DELETE", terminal_id, None) }
        pub fn attach_request(&self, terminal_id: &str, options: &AttachOptions) -> Result<HttpRequest, TerminalError> => "The attach WebSocket upgrade request: `ws(s)://…/resources/terminals/{id}/attach`.\n# Errors\n[`TerminalError::InvalidIdentifier`] for a malformed terminal id or slice key." {
            identifier(terminal_id)?;
            let mut url = websocket_url(self.url(Some(terminal_id), Some("attach"))).map_err(|detail| TerminalError::InvalidRequest { detail })?;
            if options.read_only || options.slice_key.is_some() {
                let mut pairs = url.query_pairs_mut();
                if options.read_only { pairs.append_pair("read_only", "true"); }
                if let Some(key) = &options.slice_key { identifier(key)?; pairs.append_pair("omnigent_slice_key", key); }
            }
            Ok(build! { HttpRequest { method: "GET".to_owned(), url: url.into(), headers: Vec::new(), body: None } })
        }
    }
}

methods! {
    #[must_use] pub fn user_session_key(entropy: u64) -> String => "`u-` plus the low six base-36 digits of `entropy`." {
        const DIGITS: &[u8; 36] = b"0123456789abcdefghijklmnopqrstuvwxyz";
        let (mut value, mut key) = (entropy, [b'0'; 6]);
        for slot in key.iter_mut().rev() {
            *slot = DIGITS.get(usize::try_from(value % 36).unwrap_or_default()).copied().unwrap_or(b'0');
            value /= 36;
        }
        format!("u-{}", String::from_utf8_lossy(&key))
    }
    fn identifier(value: &str) -> Result<(), TerminalError> {
        choose! { is_identifier(value) => Ok(()); Err(TerminalError::InvalidIdentifier { value: value.to_owned() }) }
    }
    pub(crate) fn json_request(method: &str, url: Url, body: Option<Vec<u8>>) -> HttpRequest {
        let mut headers = vec![HttpHeader::new("Accept", "application/json")];
        if body.is_some() { headers.push(HttpHeader::new("Content-Type", "application/json")); }
        build! { HttpRequest { method: method.to_owned(), url: url.into(), headers, body } }
    }
    pub(crate) fn websocket_url(mut url: Url) -> Result<Url, String> {
        let scheme = choose! { url.scheme() == "https" => "wss"; "ws" };
        url.set_scheme(scheme).map_err(|()| format!("cannot use the {scheme} scheme for {url}"))?;
        Ok(url)
    }
    #[must_use] pub fn error_reason(body: &[u8], status: u16) -> String => "The server's explanation in an error body, or a generic text." {
        let parsed: Option<Value> = serde_json::from_slice(body).ok();
        let msg = parsed.as_ref().and_then(|v| {
            v.get("error").and_then(|e| e.get("message")).and_then(Value::as_str).map(str::to_owned)
                .or_else(|| v.get("error").and_then(Value::as_str).map(str::to_owned))
                .or_else(|| match v.get("detail") { Some(Value::String(d)) => Some(d.clone()), Some(d @ Value::Array(_)) => Some(d.to_string()), _ => None })
        });
        msg.filter(|m| !m.trim().is_empty()).map_or_else(|| format!("HTTP {status}"), |m| m.chars().take(1000).collect())
    }
    fn check(result: Result<HttpResponse, TransportError>, ok: &[u16]) -> Result<HttpResponse, TerminalError> {
        let response = result.map_err(TerminalError::Transport)?;
        if ok.contains(&response.status) { return Ok(response); }
        let (status, reason) = (response.status, error_reason(&response.body, response.status));
        Err(lut! { status;
            300..=399 => TerminalError::Redirected { status }; 401 => TerminalError::Unauthorized { reason };
            403 => TerminalError::Forbidden { reason }; 404 => TerminalError::NotFound { reason };
            409 | 502 | 503 => TerminalError::RunnerUnavailable { status, reason };
            400..=499 => TerminalError::Rejected { status, message: reason };
            _ => TerminalError::HttpStatus { status, reason };
        })
    }
    fn body_json(response: &HttpResponse) -> Result<Value, TerminalError> {
        serde_json::from_slice(&response.body).map_err(|e| TerminalError::MalformedResponse { detail: e.to_string() })
    }
    const fn malformed(detail: String) -> TerminalError { TerminalError::MalformedResponse { detail } }
    pub fn list_response(result: Result<HttpResponse, TransportError>) -> Result<TerminalPage, TerminalError> => "Decodes the host's result for [`TerminalEndpoint::list_request`].\n# Errors\nSee the [module docs](self)." {
        TerminalPage::decode(body_json(&check(result, &[200])?)?).map_err(malformed)
    }
    pub fn resource_response(result: Result<HttpResponse, TransportError>) -> Result<TerminalResource, TerminalError> => "Decodes the host's result for [`TerminalEndpoint::create_request`] or [`TerminalEndpoint::get_request`].\n# Errors\nSee the [module docs](self)." {
        TerminalResource::decode(body_json(&check(result, &[200, 201])?)?).map_err(malformed)
    }
    pub fn shell_activity_response(result: Result<HttpResponse, TransportError>) -> Result<ShellActivity, TerminalError> => "Decodes an activity read.\n# Errors\nA failed or malformed read returns a terminal error." {
        let body = body_json(&check(result, &[200])?)?;
        Ok(match body.get("state").and_then(Value::as_str) {
            Some("idle") => ShellActivity::Idle,
            Some("busy") => {
                let foreground = body.get("foreground").and_then(Value::as_str).map(|t| t.chars().filter(|c| {
                    !c.is_control() && !matches!(*c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}')
                }).collect::<String>()).filter(|t| !t.is_empty() && t.encode_utf16().count() <= 32);
                let background_jobs = body.get("background_jobs").and_then(Value::as_u64).and_then(|c| u32::try_from(c).ok());
                ShellActivity::Busy { foreground, background_jobs }
            }
            _ => ShellActivity::Unknown,
        })
    }
    pub fn delete_response(terminal_id: &str, result: Result<HttpResponse, TransportError>) -> Result<DeleteOutcome, TerminalError> => "Decodes the host's result for [`TerminalEndpoint::delete_request`] of `terminal_id`.\n# Errors\nSee the [module docs](self)." {
        let response = match check(result, &[200]) {
            Ok(r) => r,
            Err(TerminalError::NotFound { .. }) => return Ok(DeleteOutcome::AlreadyGone),
            Err(error) => return Err(error),
        };
        let value = body_json(&response)?;
        if let Some(id) = value.get("id").and_then(Value::as_str) && id != terminal_id {
            return Err(malformed(format!("delete acknowledged {id:?}, not {terminal_id:?}")));
        }
        lut! { value.get("deleted"); Some(Value::Bool(true)) | None => Ok(DeleteOutcome::Deleted); Some(other) => Err(malformed(format!("deleted is {other}, not true"))); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs};
    use serde_json::json;
    methods! {
        fn ep(base: &str) -> TerminalEndpoint { TerminalEndpoint::new(Url::parse(base).unwrap(), "conv_1").unwrap() }
        #[allow(clippy::unnecessary_wraps, reason = "mirrors transport result")]
        fn resp(status: u16, body: &str) -> Result<HttpResponse, TransportError> { Ok(HttpResponse { status, headers: Vec::new(), body: body.as_bytes().to_vec() }) }
        #[test] fn requests_responses_activity_and_errors() {
            use TerminalError as E;
            let (m, def) = (ep("https://ws.example/api/2.0/omnigent/"), ListTerminals::default());
            let req = m.create_request(&CreateTerminal { terminal: " zsh ".into(), session_key: "u-abc".into() }).unwrap();
            let opts = AttachOptions { read_only: true, slice_key: Some("h1".into()) };
            let act = |b: &str| shell_activity_response(resp(200, b)).unwrap();
            let err = |s: u16, b: &str| list_response(resp(s, b)).unwrap_err();
            asserts! {
                m.list_request(&def).unwrap().url.ends_with("/resources/terminals?limit=1000&order=asc");
                ep("https://example.test/m").attach_request("t1", &opts).unwrap().url.ends_with("read_only=true&omnigent_slice_key=h1");
                TerminalEndpoint::new(Url::parse("ftp://x").unwrap(), "s").is_err();
                m.list_request(&ListTerminals { limit: 0, ..def }).is_err();
                delete_response("t1", resp(200, r#"{"id":"t2","deleted":true}"#)).is_err();
            }
            chk! {
                err(302, "{}") => E::Redirected { status: 302 }; err(401, "{}") => E::Unauthorized { .. };
                err(409, "{}") => E::RunnerUnavailable { .. }; err(422, r#"{"detail":[{"msg":"bad"}]}"#) => E::Rejected { status: 422, .. };
                err(500, "{}") => E::HttpStatus { status: 500, .. }; err(200, "<html>") => E::MalformedResponse { .. };
            }
            eqs! {
                serde_json::from_slice::<Value>(req.body.as_deref().unwrap()).unwrap() => json!({"terminal": "zsh", "session_key": "u-abc"});
                (user_session_key(35).as_str(), CreateTerminal::new_shell("zsh", 36).session_key.as_str()) => ("u-00000z", "u-000010");
                act(r#"{"state":"idle"}"#) => ShellActivity::Idle;
                act(r#"{"state":"busy","foreground":"vi\u202em","background_jobs":1}"#) => ShellActivity::Busy { foreground: Some("vim".into()), background_jobs: Some(1) };
                act("{}") => ShellActivity::Unknown;
                delete_response("t1", resp(404, "{}")) => Ok(DeleteOutcome::AlreadyGone);
                delete_response("t1", resp(200, r#"{"id":"t1","deleted":true}"#)) => Ok(DeleteOutcome::Deleted);
            }
        }
    }
}
