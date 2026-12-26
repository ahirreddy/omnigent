//! Remote browser tab REST: request builders and response decoders (design doc section 5.10).

use omnigent_protocol::remote_browser::{AttachMode, CreatedBy, Owner, PROTOCOL_VERSION};
use serde_json::{Map, Value};
use url::Url;

use super::attach::AttachOptions;
use crate::attachments::policy::is_identifier;
use crate::http::{HttpRequest, HttpResponse, TransportError};
use crate::json::Obj;
use crate::macros::{build, choose, methods, pub_consts, pub_enums, pub_structs};
pub use crate::resource_rest::DeleteOutcome;
use crate::resource_rest::{
    EndpointError, ResourceHttpError, check_response, decode_delete, decode_json, json_request,
    resource_url, validate_endpoint, websocket_url as ws_url, ws_request,
};

pub_consts! {
    pub const DEFAULT_PROFILE: &str = "default" => "The default profile.";
    pub const MAX_PROFILE_LEN: usize = 32 => "Longest profile name.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum RemoteBrowserError {
        #[error("invalid identifier {value:?}")] InvalidIdentifier { value: String },
        #[error("invalid browser profile name {name:?}")] InvalidProfile { name: String },
        #[error("invalid URL {url:?}: use http, https or about:")] InvalidUrl { url: String },
        #[error("invalid browser request: {detail}")] InvalidRequest { detail: String },
        #[error("Connect to the server before using remote browsers.")] NotConnected,
        #[error("not signed in: {reason}")] Unauthorized { reason: String },
        #[error("not allowed: {reason}")] Forbidden { reason: String },
        #[error("not found: {reason}")] NotFound { reason: String },
        #[error("the remote browser is unavailable: {reason}")] BrowserUnavailable { reason: String },
        #[error("the session's runner is unavailable (HTTP {status}): {reason}")] RunnerUnavailable { status: u16, reason: String },
        #[error("{message}")] Rejected { status: u16, message: String },
        #[error("the server redirected the browser request (HTTP {status})")] Redirected { status: u16 },
        #[error("browser request failed with HTTP {status}: {reason}")] HttpStatus { status: u16, reason: String },
        #[error("could not reach the server: {0}")] Transport(TransportError),
        #[error("browser response is malformed: {detail}")] MalformedResponse { detail: String },
    }
}

pub_structs! {
    #[allow(clippy::struct_excessive_bools, reason = "independent facts of the wire resource, mirrored one to one as an FFI record")] #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserTab"))] pub struct BrowserTab {
        pub id: String, pub session_id: Option<String>, pub name: String, pub url: String, pub title: String, pub loading: bool,
        pub owner: Owner, pub needs_attention: bool, pub profile: String, pub created_by: CreatedBy, pub can_go_back: bool,
        pub can_go_forward: bool, pub thumbnail_url: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserProfile"))] pub struct BrowserProfile { pub name: String, pub running: Option<bool> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct BrowserEndpoint { pub server_url: Url, pub session_id: String }
}

impl RemoteBrowserError {
    methods! { #[must_use] pub const fn requires_sign_in(&self) -> bool => "Whether the user must sign in again." { matches!(self, Self::Unauthorized { .. } | Self::NotConnected) } }
}

impl BrowserEndpoint {
    methods! {
        pub fn new(server_url: Url, session_id: impl Into<String>) -> Result<Self, RemoteBrowserError> => "An endpoint for `session_id` on `server_url`.\n# Errors\n[`RemoteBrowserError::InvalidIdentifier`] for a malformed session id, and [`RemoteBrowserError::InvalidRequest`] for a base URL that is not `http(s)`." {
            let session_id = session_id.into();
            validate_endpoint(&server_url, &session_id).map_err(|e| match e {
                EndpointError::InvalidIdentifier(value) => RemoteBrowserError::InvalidIdentifier { value },
                EndpointError::InvalidRequest(detail) => RemoteBrowserError::InvalidRequest { detail },
            })?;
            Ok(Self { server_url, session_id })
        }
        fn url(&self, segments: &[&str]) -> Url { resource_url(&self.server_url, &self.session_id, segments) }
        pub fn create_request(&self, url: Option<&str>, profile: Option<&str>) -> Result<HttpRequest, RemoteBrowserError> => "`POST …/resources/browsers`.\n# Errors\n[`RemoteBrowserError::InvalidUrl`] or [`RemoteBrowserError::InvalidProfile`]." {
            let mut body = Map::new();
            if let Some(u) = url {
                if !is_browsable_url(u) { return Err(RemoteBrowserError::InvalidUrl { url: u.to_owned() }); }
                body.insert("url".to_owned(), Value::String(u.to_owned()));
            }
            if let Some(p) = profile {
                if !is_profile_name(p) { return Err(RemoteBrowserError::InvalidProfile { name: p.to_owned() }); }
                body.insert("profile".to_owned(), Value::String(p.to_owned()));
            }
            Ok(json_request("POST", self.url(&["browsers"]), Some(Value::Object(body).to_string().into_bytes())))
        }
        pub fn delete_request(&self, tab_id: &str) -> Result<HttpRequest, RemoteBrowserError> => "`DELETE …/resources/browsers/{tab_id}`.\n# Errors\n[`RemoteBrowserError::InvalidIdentifier`]." {
            identifier(tab_id)?;
            Ok(json_request("DELETE", self.url(&["browsers", tab_id]), None))
        }
        #[must_use] pub fn profiles_request(&self) -> HttpRequest => "`GET …/resources/browser_profiles`." { json_request("GET", self.url(&["browser_profiles"]), None) }
        pub fn chrome_attach_request(&self, options: &AttachOptions) -> Result<HttpRequest, RemoteBrowserError> => "The session's Chrome stream.\n# Errors\n[`RemoteBrowserError::InvalidIdentifier`] for a malformed slice key." {
            let mut url = websocket_url(self.url(&["chrome_browser", "attach"]))?;
            if options.mode == AttachMode::View { url.query_pairs_mut().append_pair("read_only", "true"); }
            if let Some(key) = &options.slice_key { identifier(key)?; url.query_pairs_mut().append_pair("omnigent_slice_key", key); }
            Ok(ws_request(url))
        }
        pub fn attach_request(&self, tab_id: &str, options: &AttachOptions) -> Result<HttpRequest, RemoteBrowserError> => "The attach upgrade: `ws(s)://…/resources/browsers/{tab_id}/attach?mode=…&v=1`.\n# Errors\n[`RemoteBrowserError::InvalidIdentifier`] for a malformed tab id or slice key." {
            identifier(tab_id)?;
            let mut url = websocket_url(self.url(&["browsers", tab_id, "attach"]))?;
            {
                let mut pairs = url.query_pairs_mut();
                pairs.append_pair("mode", choose! { options.mode == AttachMode::Control => "control"; "view" })
                    .append_pair("v", &PROTOCOL_VERSION.to_string());
                if let Some(key) = &options.slice_key { identifier(key)?; pairs.append_pair("omnigent_slice_key", key); }
            }
            Ok(ws_request(url))
        }
        pub fn devtools_tunnel_request(&self, ticket: &str) -> Result<HttpRequest, RemoteBrowserError> => "The Mac app's agent browser tunnel upgrade.\n# Errors\n[`RemoteBrowserError::InvalidIdentifier`] for a malformed ticket." {
            identifier(ticket)?;
            let mut url = websocket_url(self.url(&["browser-devtools", "attach"]))?;
            url.query_pairs_mut().append_pair("ticket", ticket);
            Ok(ws_request(url))
        }
    }
}

methods! {
    #[must_use] pub fn is_profile_name(name: &str) -> bool => "Whether `name` is a valid profile name." {
        let mut bytes = name.bytes();
        bytes.next().is_some_and(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
            && name.len() <= MAX_PROFILE_LEN
            && bytes.all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
    }
    fn is_browsable_url(url: &str) -> bool {
        url.len() <= super::input::MAX_URL_LEN && Url::parse(url).is_ok_and(|p| matches!(p.scheme(), "http" | "https" | "about"))
    }
    fn identifier(value: &str) -> Result<(), RemoteBrowserError> {
        choose! { is_identifier(value) => Ok(()); Err(RemoteBrowserError::InvalidIdentifier { value: value.to_owned() }) }
    }
    fn websocket_url(url: Url) -> Result<Url, RemoteBrowserError> { ws_url(url).map_err(|detail| RemoteBrowserError::InvalidRequest { detail }) }
    fn check(result: Result<HttpResponse, TransportError>) -> Result<HttpResponse, RemoteBrowserError> {
        check_response(result, &[200]).map_err(|e| match e {
            ResourceHttpError::Transport(e) => RemoteBrowserError::Transport(e),
            ResourceHttpError::Redirected { status } => RemoteBrowserError::Redirected { status },
            ResourceHttpError::Unauthorized { reason } => RemoteBrowserError::Unauthorized { reason },
            ResourceHttpError::Forbidden { reason } => RemoteBrowserError::Forbidden { reason },
            ResourceHttpError::NotFound { reason } => RemoteBrowserError::NotFound { reason },
            ResourceHttpError::RunnerUnavailable { status: 503, code, reason } if code.as_deref() == Some("browser_unavailable") => RemoteBrowserError::BrowserUnavailable { reason },
            ResourceHttpError::RunnerUnavailable { status, reason, .. } => RemoteBrowserError::RunnerUnavailable { status, reason },
            ResourceHttpError::Rejected { status, message } => RemoteBrowserError::Rejected { status, message },
            ResourceHttpError::HttpStatus { status, reason } => RemoteBrowserError::HttpStatus { status, reason },
        })
    }
    fn body_json(response: &HttpResponse) -> Result<Value, RemoteBrowserError> { decode_json(response).map_err(malformed) }
    fn malformed(detail: impl Into<String>) -> RemoteBrowserError { RemoteBrowserError::MalformedResponse { detail: detail.into() } }
    pub fn decode_tab(value: &Value) -> Result<BrowserTab, RemoteBrowserError> => "Decodes one browser resource object.\n# Errors\n[`RemoteBrowserError::MalformedResponse`] for a missing id, a non-browser resource, or a missing metadata URL." {
        let obj = Obj::of(value, "a browser resource").map_err(malformed)?;
        let id = obj.req_str("id").map_err(malformed)?;
        if obj.get("type").and_then(Value::as_str) != Some("browser") { return Err(malformed(format!("resource {id} is not a browser"))); }
        let empty = Map::new();
        let meta = Obj(obj.get("metadata").and_then(Value::as_object).unwrap_or(&empty));
        let text = |f: &str| meta.get(f).and_then(Value::as_str).unwrap_or_default().to_owned();
        let flag = |f: &str| meta.get(f).and_then(Value::as_bool).unwrap_or(false);
        Ok(build! { BrowserTab {
            session_id: obj.get("session_id").and_then(Value::as_str).map(str::to_owned),
            name: obj.get("name").and_then(Value::as_str).unwrap_or_default().to_owned(),
            url: meta.req_str("url").map_err(malformed)?, title: text("title"), loading: flag("loading"),
            owner: Owner::parse(meta.get("owner").and_then(Value::as_str).unwrap_or("agent")),
            needs_attention: flag("needs_attention"),
            profile: meta.get("profile").and_then(Value::as_str).unwrap_or(DEFAULT_PROFILE).to_owned(),
            created_by: CreatedBy::parse(meta.get("created_by").and_then(Value::as_str).unwrap_or("agent")),
            can_go_back: flag("can_go_back"), can_go_forward: flag("can_go_forward"),
            thumbnail_url: meta.get("thumbnail_url").and_then(Value::as_str).map(str::to_owned), id,
        } })
    }
    pub fn create_response(result: Result<HttpResponse, TransportError>) -> Result<BrowserTab, RemoteBrowserError> => "Decodes the host's result for [`BrowserEndpoint::create_request`].\n# Errors\n[`RemoteBrowserError`]." {
        decode_tab(&body_json(&check(result)?)?)
    }
    pub fn delete_response(tab_id: &str, result: Result<HttpResponse, TransportError>) -> Result<DeleteOutcome, RemoteBrowserError> => "Decodes the host's result for [`BrowserEndpoint::delete_request`]: 404 is [`DeleteOutcome::AlreadyGone`].\n# Errors\n[`RemoteBrowserError`]; a 200 that does not confirm the deletion is malformed." {
        match check(result) {
            Ok(response) => decode_delete(&body_json(&response)?, tab_id, true).map_err(malformed),
            Err(RemoteBrowserError::NotFound { .. }) => Ok(DeleteOutcome::AlreadyGone),
            Err(error) => Err(error),
        }
    }
    pub fn profiles_response(result: Result<HttpResponse, TransportError>) -> Result<Vec<BrowserProfile>, RemoteBrowserError> => "Decodes the host's result for [`BrowserEndpoint::profiles_request`].\n# Errors\n[`RemoteBrowserError`]." {
        let body = match check(result) {
            Ok(response) => body_json(&response)?,
            Err(RemoteBrowserError::NotFound { .. }) => return Ok(vec![BrowserProfile { name: DEFAULT_PROFILE.to_owned(), running: None }]),
            Err(error) => return Err(error),
        };
        Obj::of(&body, "profile list").map_err(malformed)?
            .req_list("data", |entry| {
                let obj = Obj::of(entry, "profile")?;
                Ok(BrowserProfile { name: obj.req_str("name")?, running: obj.get("running").and_then(Value::as_bool) })
            }).map_err(malformed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote_browser::test_support::fixture_json;
    use crate::testing::{asserts, chk, eqs};
    methods! {
        fn ep() -> BrowserEndpoint { BrowserEndpoint::new(Url::parse("https://example.com/omni").unwrap(), "conv_a").unwrap() }
        #[allow(clippy::unnecessary_wraps, reason = "mirrors transport result")]
        fn reply(status: u16, body: &str) -> Result<HttpResponse, TransportError> { Ok(HttpResponse { status, headers: Vec::new(), body: body.as_bytes().to_vec() }) }
        fn rec(name: &str) -> Result<HttpResponse, TransportError> {
            let fix = fixture_json(&format!("rest/{name}.json"));
            reply(u16::try_from(fix["status"].as_u64().unwrap()).unwrap(), &fix["body"].to_string())
        }
        #[test] fn requests_responses_and_errors() {
            use RemoteBrowserError as E;
            let ep = ep();
            let opts = AttachOptions { mode: AttachMode::Control, slice_key: Some("h1".into()) };
            let created_err = |s: u16, b: &str| create_response(reply(s, b)).unwrap_err();
            asserts! {
                ep.attach_request("btab_7f3a9c2e", &opts).unwrap().url.ends_with("omnigent_slice_key=h1");
                ep.devtools_tunnel_request("a1b2_c3").unwrap().url.ends_with("ticket=a1b2_c3");
                ep.delete_request("../x").is_err();
                created_err(401, "").requires_sign_in();
                delete_response("btab_1", reply(200, r#"{"id":"other","deleted":true}"#)).is_err();
            }
            chk! {
                ep.create_request(None, Some("Bad Name")) => Err(E::InvalidProfile { .. });
                ep.create_request(Some("file:///etc/passwd"), None) => Err(E::InvalidUrl { .. });
                create_response(rec("create_unavailable")) => Err(E::BrowserUnavailable { .. });
                created_err(503, "{}") => E::RunnerUnavailable { .. };
                created_err(200, r#"{"id":"t","type":"terminal"}"#) => E::MalformedResponse { .. };
            }
            eqs! {
                create_response(rec("create")).unwrap().created_by => CreatedBy::User;
                delete_response("btab_7f3a9c2e", rec("delete")) => Ok(DeleteOutcome::Deleted);
                delete_response("btab_missing", rec("delete_missing")) => Ok(DeleteOutcome::AlreadyGone);
                profiles_response(reply(404, "")).unwrap()[0].name => "default";
            }
        }
    }
}
