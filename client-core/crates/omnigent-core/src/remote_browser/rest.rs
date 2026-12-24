//! Remote browser tab REST: request builders and response decoders (design doc section 5.10).
//!
//! | Method | Path | Body | Success |
//! |---|---|---|---|
//! | GET | `/v1/sessions/{id}/resources/browsers` | `limit`, `after`, `order` | 200 `PaginatedList` of resources |
//! | POST | `/v1/sessions/{id}/resources/browsers` | `{"url"?, "profile"?}` | 200 resource |
//! | DELETE | `/v1/sessions/{id}/resources/browsers/{tab}` | none | 200 `{id, object, deleted}` |
//! | GET | `/v1/sessions/{id}/resources/browser_profiles` | none | 200 list; 404 means only `default` |
//!
//! Plus the attach upgrade `ws(s)://…/resources/browsers/{tab}/attach?mode=…&v=1`.

use omnigent_protocol::remote_browser::{AttachMode, CreatedBy, Owner, PROTOCOL_VERSION};
use serde_json::{Map, Value};
use url::Url;

use super::attach::AttachOptions;
use crate::attachments::policy::is_identifier;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::terminal::rest::error_reason;

/// The largest page the list route accepts.
pub const MAX_PAGE: u32 = 1000;
/// The default profile.
pub const DEFAULT_PROFILE: &str = "default";
/// Longest profile name.
pub const MAX_PROFILE_LEN: usize = 32;

/// Why a remote browser REST call failed.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum RemoteBrowserError {
    /// A session or tab id that cannot be a path segment. Nothing was sent.
    #[error("invalid identifier {value:?}")]
    InvalidIdentifier {
        /// The rejected value.
        value: String,
    },
    /// A profile name outside `[a-z0-9][a-z0-9_-]{0,31}`. Nothing was sent.
    #[error("invalid browser profile name {name:?}")]
    InvalidProfile {
        /// The rejected name.
        name: String,
    },
    /// A URL that is not http(s) or `about:`. Nothing was sent.
    #[error("invalid URL {url:?}: use http, https or about:")]
    InvalidUrl {
        /// The rejected URL.
        url: String,
    },
    /// Request parameters that cannot be sent.
    #[error("invalid browser request: {detail}")]
    InvalidRequest {
        /// What was wrong.
        detail: String,
    },
    /// The client is not connected to a server; nothing was sent.
    #[error("Connect to the server before using remote browsers.")]
    NotConnected,
    /// HTTP 401: sign in again.
    #[error("not signed in: {reason}")]
    Unauthorized {
        /// The server's explanation.
        reason: String,
    },
    /// HTTP 403: the caller lacks read (list) or edit (create, delete) access.
    #[error("not allowed: {reason}")]
    Forbidden {
        /// The server's explanation.
        reason: String,
    },
    /// HTTP 404: the session does not exist (or its runner is not yet bound).
    #[error("not found: {reason}")]
    NotFound {
        /// The server's explanation.
        reason: String,
    },
    /// HTTP 503 with `browser_unavailable`: the machine has no browser host, or it cannot start.
    #[error("the remote browser is unavailable: {reason}")]
    BrowserUnavailable {
        /// The server's explanation.
        reason: String,
    },
    /// HTTP 409, 502 or 503: the session's runner is not reachable right now.
    #[error("the session's runner is unavailable (HTTP {status}): {reason}")]
    RunnerUnavailable {
        /// The status.
        status: u16,
        /// The server's explanation.
        reason: String,
    },
    /// Another 4xx, for example 400 for a profile or URL the server refuses.
    #[error("{message}")]
    Rejected {
        /// The status.
        status: u16,
        /// The server's explanation.
        message: String,
    },
    /// A 3xx. Redirects are never followed.
    #[error("the server redirected the browser request (HTTP {status})")]
    Redirected {
        /// The status.
        status: u16,
    },
    /// Another 5xx, or an unexpected 2xx.
    #[error("browser request failed with HTTP {status}: {reason}")]
    HttpStatus {
        /// The status.
        status: u16,
        /// The server's explanation.
        reason: String,
    },
    /// No response.
    #[error("could not reach the server: {0}")]
    Transport(TransportError),
    /// A success body that is not the documented shape.
    #[error("browser response is malformed: {detail}")]
    MalformedResponse {
        /// What was wrong.
        detail: String,
    },
}

impl RemoteBrowserError {
    /// Whether the user must sign in again.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        matches!(self, Self::Unauthorized { .. } | Self::NotConnected)
    }
}

/// One remote browser tab, from the resource list.
#[allow(
    clippy::struct_excessive_bools,
    reason = "independent facts of the wire resource, mirrored one to one as an FFI record"
)]
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "RemoteBrowserTab"))]
pub struct BrowserTab {
    /// Tab id.
    pub id: String,
    /// Owning session, when the payload names one.
    pub session_id: Option<String>,
    /// Display name (usually the title).
    pub name: String,
    /// URL.
    pub url: String,
    /// Title.
    pub title: String,
    /// Loading.
    pub loading: bool,
    /// Owner.
    pub owner: Owner,
    /// A handoff waits for the user.
    pub needs_attention: bool,
    /// Profile.
    pub profile: String,
    /// Creator.
    pub created_by: CreatedBy,
    /// History back possible.
    pub can_go_back: bool,
    /// History forward possible.
    pub can_go_forward: bool,
    /// A thumbnail to show before attaching.
    pub thumbnail_url: Option<String>,
}

/// One browser profile on the session's machine.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "RemoteBrowserProfile"))]
pub struct BrowserProfile {
    /// Name.
    pub name: String,
    /// Whether its host runs; `None` when unknown.
    pub running: Option<bool>,
}

/// A page of the tab list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BrowserPage {
    /// The tabs.
    pub tabs: Vec<BrowserTab>,
    /// More pages follow.
    pub has_more: bool,
    /// The cursor for the next page.
    pub last_id: Option<String>,
}

/// What a delete achieved.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeleteOutcome {
    /// The tab was closed.
    Deleted,
    /// It was already gone (404).
    AlreadyGone,
}

/// Whether `name` is a valid profile name.
#[must_use]
pub fn is_profile_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes
        .next()
        .is_some_and(|first| first.is_ascii_lowercase() || first.is_ascii_digit())
        && name.len() <= MAX_PROFILE_LEN
        && bytes.all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_' || byte == b'-'
        })
}

fn is_browsable_url(url: &str) -> bool {
    url.len() <= super::input::MAX_URL_LEN
        && Url::parse(url).is_ok_and(|parsed| matches!(parsed.scheme(), "http" | "https" | "about"))
}

/// The server and session browser requests go to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BrowserEndpoint {
    /// Server base URL including any mount path, `http` or `https`.
    pub server_url: Url,
    /// The session.
    pub session_id: String,
}

fn identifier(value: &str) -> Result<(), RemoteBrowserError> {
    if is_identifier(value) {
        Ok(())
    } else {
        Err(RemoteBrowserError::InvalidIdentifier {
            value: value.to_owned(),
        })
    }
}

fn json_request(method: &str, url: Url, body: Option<Vec<u8>>) -> HttpRequest {
    let mut headers = vec![HttpHeader::new("Accept", "application/json")];
    if body.is_some() {
        headers.push(HttpHeader::new("Content-Type", "application/json"));
    }
    HttpRequest {
        method: method.to_owned(),
        url: url.into(),
        headers,
        body,
    }
}

impl BrowserEndpoint {
    /// An endpoint for `session_id` on `server_url`.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidIdentifier`] for a malformed session id, and
    /// [`RemoteBrowserError::InvalidRequest`] for a base URL that is not `http(s)`.
    pub fn new(server_url: Url, session_id: impl Into<String>) -> Result<Self, RemoteBrowserError> {
        let session_id = session_id.into();
        identifier(&session_id)?;
        if !matches!(server_url.scheme(), "http" | "https") || !server_url.has_host() {
            return Err(RemoteBrowserError::InvalidRequest {
                detail: format!("server URL must be http(s) with a host, not {server_url}"),
            });
        }
        Ok(Self {
            server_url,
            session_id,
        })
    }

    fn url(&self, segments: &[&str]) -> Url {
        let mut url = self.server_url.clone();
        let mut path = format!(
            "{}/v1/sessions/{}/resources",
            self.server_url.path().trim_end_matches('/'),
            self.session_id
        );
        for segment in segments {
            path.push('/');
            path.push_str(segment);
        }
        url.set_path(&path);
        url.set_query(None);
        url.set_fragment(None);
        url
    }

    /// `GET …/resources/browsers`, oldest first.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidRequest`] for a limit outside `1..=1000`;
    /// [`RemoteBrowserError::InvalidIdentifier`] for a malformed cursor.
    pub fn list_request(
        &self,
        limit: u32,
        after: Option<&str>,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        if !(1..=MAX_PAGE).contains(&limit) {
            return Err(RemoteBrowserError::InvalidRequest {
                detail: format!("limit {limit} is outside 1..={MAX_PAGE}"),
            });
        }
        let mut url = self.url(&["browsers"]);
        {
            let mut pairs = url.query_pairs_mut();
            pairs.append_pair("limit", &limit.to_string());
            pairs.append_pair("order", "asc");
            if let Some(after) = after {
                identifier(after)?;
                pairs.append_pair("after", after);
            }
        }
        Ok(json_request("GET", url, None))
    }

    /// `POST …/resources/browsers`.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidUrl`] or [`RemoteBrowserError::InvalidProfile`].
    pub fn create_request(
        &self,
        url: Option<&str>,
        profile: Option<&str>,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        let mut body = Map::new();
        if let Some(url) = url {
            if !is_browsable_url(url) {
                return Err(RemoteBrowserError::InvalidUrl {
                    url: url.to_owned(),
                });
            }
            body.insert("url".to_owned(), Value::String(url.to_owned()));
        }
        if let Some(profile) = profile {
            if !is_profile_name(profile) {
                return Err(RemoteBrowserError::InvalidProfile {
                    name: profile.to_owned(),
                });
            }
            body.insert("profile".to_owned(), Value::String(profile.to_owned()));
        }
        Ok(json_request(
            "POST",
            self.url(&["browsers"]),
            Some(Value::Object(body).to_string().into_bytes()),
        ))
    }

    /// `DELETE …/resources/browsers/{tab_id}`.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidIdentifier`].
    pub fn delete_request(&self, tab_id: &str) -> Result<HttpRequest, RemoteBrowserError> {
        identifier(tab_id)?;
        Ok(json_request(
            "DELETE",
            self.url(&["browsers", tab_id]),
            None,
        ))
    }

    /// `GET …/resources/browser_profiles`.
    #[must_use]
    pub fn profiles_request(&self) -> HttpRequest {
        json_request("GET", self.url(&["browser_profiles"]), None)
    }

    /// The session's Chrome stream. Its pages are multiplexed over one WebSocket.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidIdentifier`] for a malformed slice key.
    pub fn chrome_attach_request(
        &self,
        options: &AttachOptions,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        let mut url = websocket_url(self.url(&["chrome_browser", "attach"]))?;
        if options.mode == AttachMode::View {
            url.query_pairs_mut().append_pair("read_only", "true");
        }
        if let Some(key) = &options.slice_key {
            identifier(key)?;
            url.query_pairs_mut().append_pair("omnigent_slice_key", key);
        }
        Ok(HttpRequest {
            method: "GET".to_owned(),
            url: url.into(),
            headers: Vec::new(),
            body: None,
        })
    }

    /// The attach upgrade: `ws(s)://…/resources/browsers/{tab_id}/attach?mode=…&v=1`.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidIdentifier`] for a malformed tab id or slice key.
    pub fn attach_request(
        &self,
        tab_id: &str,
        options: &AttachOptions,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        identifier(tab_id)?;
        let mut url = websocket_url(self.url(&["browsers", tab_id, "attach"]))?;
        {
            let mut pairs = url.query_pairs_mut();
            pairs.append_pair(
                "mode",
                if options.mode == AttachMode::Control {
                    "control"
                } else {
                    "view"
                },
            );
            pairs.append_pair("v", &PROTOCOL_VERSION.to_string());
            if let Some(key) = &options.slice_key {
                identifier(key)?;
                pairs.append_pair("omnigent_slice_key", key);
            }
        }
        Ok(HttpRequest {
            method: "GET".to_owned(),
            url: url.into(),
            headers: Vec::new(),
            body: None,
        })
    }

    /// The Mac app's agent browser tunnel upgrade:
    /// `ws(s)://…/resources/browser-devtools/attach?ticket=…`. The app dials it so the
    /// session's runner on another machine reaches the app's `DevTools` gate through the server.
    ///
    /// # Errors
    ///
    /// [`RemoteBrowserError::InvalidIdentifier`] for a malformed ticket.
    pub fn devtools_tunnel_request(&self, ticket: &str) -> Result<HttpRequest, RemoteBrowserError> {
        identifier(ticket)?;
        let mut url = websocket_url(self.url(&["browser-devtools", "attach"]))?;
        url.query_pairs_mut().append_pair("ticket", ticket);
        Ok(HttpRequest {
            method: "GET".to_owned(),
            url: url.into(),
            headers: Vec::new(),
            body: None,
        })
    }
}

/// `url` with its `ws`/`wss` scheme in place of `http`/`https`.
fn websocket_url(mut url: Url) -> Result<Url, RemoteBrowserError> {
    let scheme = if url.scheme() == "https" { "wss" } else { "ws" };
    url.set_scheme(scheme)
        .map_err(|()| RemoteBrowserError::InvalidRequest {
            detail: format!("cannot use the {scheme} scheme for {url}"),
        })?;
    Ok(url)
}

/// The `error.code` of a JSON error body.
fn error_code(body: &[u8]) -> Option<String> {
    let value: Value = serde_json::from_slice(body).ok()?;
    value
        .get("error")
        .and_then(|error| error.get("code"))
        .and_then(Value::as_str)
        .map(str::to_owned)
}

fn check(result: Result<HttpResponse, TransportError>) -> Result<HttpResponse, RemoteBrowserError> {
    let response = result.map_err(RemoteBrowserError::Transport)?;
    if response.status == 200 {
        return Ok(response);
    }
    let status = response.status;
    let reason = error_reason(&response.body, status);
    Err(match status {
        300..=399 => RemoteBrowserError::Redirected { status },
        401 => RemoteBrowserError::Unauthorized { reason },
        403 => RemoteBrowserError::Forbidden { reason },
        404 => RemoteBrowserError::NotFound { reason },
        503 if error_code(&response.body).as_deref() == Some("browser_unavailable") => {
            RemoteBrowserError::BrowserUnavailable { reason }
        }
        409 | 502 | 503 => RemoteBrowserError::RunnerUnavailable { status, reason },
        400..=499 => RemoteBrowserError::Rejected {
            status,
            message: reason,
        },
        _ => RemoteBrowserError::HttpStatus { status, reason },
    })
}

fn body_json(response: &HttpResponse) -> Result<Value, RemoteBrowserError> {
    serde_json::from_slice(&response.body).map_err(|error| RemoteBrowserError::MalformedResponse {
        detail: error.to_string(),
    })
}

fn malformed(detail: impl Into<String>) -> RemoteBrowserError {
    RemoteBrowserError::MalformedResponse {
        detail: detail.into(),
    }
}

fn string(map: &Map<String, Value>, field: &str) -> Result<String, RemoteBrowserError> {
    map.get(field)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or_else(|| malformed(format!("missing string {field}")))
}

fn flag(map: &Map<String, Value>, field: &str) -> bool {
    map.get(field).and_then(Value::as_bool).unwrap_or(false)
}

/// Decodes one browser resource object.
///
/// # Errors
///
/// [`RemoteBrowserError::MalformedResponse`] for a missing id, a non-browser resource, or a
/// missing metadata URL.
pub fn decode_tab(value: &Value) -> Result<BrowserTab, RemoteBrowserError> {
    let object = value
        .as_object()
        .ok_or_else(|| malformed("a browser resource is not an object"))?;
    let id = string(object, "id")?;
    if object.get("type").and_then(Value::as_str) != Some("browser") {
        return Err(malformed(format!("resource {id} is not a browser")));
    }
    let empty = Map::new();
    let metadata = object
        .get("metadata")
        .and_then(Value::as_object)
        .unwrap_or(&empty);
    let text = |field: &str| {
        metadata
            .get(field)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned()
    };
    Ok(BrowserTab {
        session_id: object
            .get("session_id")
            .and_then(Value::as_str)
            .map(str::to_owned),
        name: object
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned(),
        url: string(metadata, "url")?,
        title: text("title"),
        loading: flag(metadata, "loading"),
        owner: Owner::parse(
            metadata
                .get("owner")
                .and_then(Value::as_str)
                .unwrap_or("agent"),
        ),
        needs_attention: flag(metadata, "needs_attention"),
        profile: metadata
            .get("profile")
            .and_then(Value::as_str)
            .unwrap_or(DEFAULT_PROFILE)
            .to_owned(),
        created_by: CreatedBy::parse(
            metadata
                .get("created_by")
                .and_then(Value::as_str)
                .unwrap_or("agent"),
        ),
        can_go_back: flag(metadata, "can_go_back"),
        can_go_forward: flag(metadata, "can_go_forward"),
        thumbnail_url: metadata
            .get("thumbnail_url")
            .and_then(Value::as_str)
            .map(str::to_owned),
        id,
    })
}

/// Decodes the host's result for [`BrowserEndpoint::list_request`].
///
/// # Errors
///
/// [`RemoteBrowserError`].
pub fn list_response(
    result: Result<HttpResponse, TransportError>,
) -> Result<BrowserPage, RemoteBrowserError> {
    let body = body_json(&check(result)?)?;
    let data = body
        .get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| malformed("the browser list has no data array"))?;
    Ok(BrowserPage {
        tabs: data.iter().map(decode_tab).collect::<Result<_, _>>()?,
        has_more: body
            .get("has_more")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        last_id: body
            .get("last_id")
            .and_then(Value::as_str)
            .map(str::to_owned),
    })
}

/// Decodes the host's result for [`BrowserEndpoint::create_request`].
///
/// # Errors
///
/// [`RemoteBrowserError`].
pub fn create_response(
    result: Result<HttpResponse, TransportError>,
) -> Result<BrowserTab, RemoteBrowserError> {
    decode_tab(&body_json(&check(result)?)?)
}

/// Decodes the host's result for [`BrowserEndpoint::delete_request`]: 404 is
/// [`DeleteOutcome::AlreadyGone`].
///
/// # Errors
///
/// [`RemoteBrowserError`]; a 200 that does not confirm the deletion is malformed.
pub fn delete_response(
    tab_id: &str,
    result: Result<HttpResponse, TransportError>,
) -> Result<DeleteOutcome, RemoteBrowserError> {
    match check(result) {
        Ok(response) => {
            let body = body_json(&response)?;
            let confirmed = body.get("deleted").and_then(Value::as_bool) == Some(true)
                && body.get("id").and_then(Value::as_str) == Some(tab_id);
            if confirmed {
                Ok(DeleteOutcome::Deleted)
            } else {
                Err(malformed(format!(
                    "the delete of {tab_id} was not confirmed: {body}"
                )))
            }
        }
        Err(RemoteBrowserError::NotFound { .. }) => Ok(DeleteOutcome::AlreadyGone),
        Err(error) => Err(error),
    }
}

/// Decodes the host's result for [`BrowserEndpoint::profiles_request`]. A 404 is an older
/// server without the route: only `default` exists.
///
/// # Errors
///
/// [`RemoteBrowserError`].
pub fn profiles_response(
    result: Result<HttpResponse, TransportError>,
) -> Result<Vec<BrowserProfile>, RemoteBrowserError> {
    let body = match check(result) {
        Ok(response) => body_json(&response)?,
        Err(RemoteBrowserError::NotFound { .. }) => {
            return Ok(vec![BrowserProfile {
                name: DEFAULT_PROFILE.to_owned(),
                running: None,
            }]);
        }
        Err(error) => return Err(error),
    };
    body.get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| malformed("the profile list has no data array"))?
        .iter()
        .map(|entry| {
            let object = entry
                .as_object()
                .ok_or_else(|| malformed("a profile is not an object"))?;
            Ok(BrowserProfile {
                name: string(object, "name")?,
                running: object.get("running").and_then(Value::as_bool),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote_browser::test_support::fixture_json;

    fn ep() -> BrowserEndpoint {
        BrowserEndpoint::new(Url::parse("https://example.com/omni").unwrap(), "conv_a").unwrap()
    }

    #[allow(clippy::unnecessary_wraps, reason = "mirrors transport result")]
    fn reply(status: u16, body: &str) -> Result<HttpResponse, TransportError> {
        let body = body.as_bytes().to_vec();
        Ok(HttpResponse {
            status,
            headers: Vec::new(),
            body,
        })
    }

    fn rec(name: &str) -> (Value, Result<HttpResponse, TransportError>) {
        let fix = fixture_json(&format!("rest/{name}.json"));
        let st = u16::try_from(fix["status"].as_u64().unwrap()).unwrap();
        (fix["request"].clone(), reply(st, &fix["body"].to_string()))
    }

    fn path(req: &HttpRequest) -> String {
        let url = Url::parse(&req.url).unwrap();
        let mut p = url.path().trim_start_matches("/omni").to_owned();
        if let Some(q) = url.query() {
            p.push('?');
            p.push_str(q);
        }
        p
    }

    #[test]
    fn requests_and_input_validation() {
        use RemoteBrowserError as E;
        let ep = ep();
        let cr = ep
            .create_request(Some("https://github.com/login"), Some("default"))
            .unwrap();
        for (req, name) in [
            (ep.list_request(MAX_PAGE, None).unwrap(), "list"),
            (cr.clone(), "create"),
            (ep.delete_request("btab_7f3a9c2e").unwrap(), "delete"),
            (ep.profiles_request(), "profiles"),
        ] {
            assert_eq!(path(&req), rec(name).0["path"]);
        }
        let body: Value = serde_json::from_slice(cr.body.as_ref().unwrap()).unwrap();
        assert_eq!(body, rec("create").0["body"]);
        let opts = AttachOptions {
            mode: AttachMode::Control,
            slice_key: Some("h1".into()),
        };
        let u1 = ep.list_request(10, Some("btab_1")).unwrap().url;
        let u2 = ep.attach_request("btab_7f3a9c2e", &opts).unwrap().url;
        let u3 = ep.devtools_tunnel_request("a1b2_c3").unwrap().url;
        assert!(u1.ends_with("after=btab_1") && u2.ends_with("omnigent_slice_key=h1"));
        assert!(u3.ends_with("ticket=a1b2_c3"));

        assert!(BrowserEndpoint::new(Url::parse("ftp://example.com").unwrap(), "c").is_err());
        let bad_p = ep.create_request(None, Some("Bad Name")).unwrap_err();
        let bad_u = ep
            .create_request(Some("file:///etc/passwd"), None)
            .unwrap_err();
        assert!(matches!(bad_p, E::InvalidProfile { .. }));
        assert!(matches!(bad_u, E::InvalidUrl { .. }));
        assert!(ep.delete_request("../x").is_err() && ep.devtools_tunnel_request("../x").is_err());
        assert!(ep.list_request(0, None).is_err());
        assert!(is_profile_name("work-2") && !is_profile_name("_x"));
        let server_url = Url::parse("custom://x/o").unwrap();
        let custom = BrowserEndpoint {
            server_url,
            session_id: "c".into(),
        };
        assert!(custom.attach_request("tab_1", &opts).is_err());
    }

    #[test]
    fn responses_status_errors_and_malformed_bodies() {
        use RemoteBrowserError as E;
        let page = list_response(rec("list").1).unwrap();
        assert_eq!((page.tabs.len(), &page.tabs[1].owner), (2, &Owner::User));
        assert!(page.tabs[0].needs_attention);
        let created = create_response(rec("create").1).unwrap();
        assert_eq!(created.created_by, CreatedBy::User);
        let unav = create_response(rec("create_unavailable").1).unwrap_err();
        let badp = create_response(rec("create_bad_profile").1).unwrap_err();
        assert!(matches!(unav, E::BrowserUnavailable { .. }));
        assert!(matches!(badp, E::Rejected { status: 400, .. }));
        let d1 = delete_response("btab_7f3a9c2e", rec("delete").1);
        let d2 = delete_response("btab_missing", rec("delete_missing").1);
        assert_eq!(
            (d1, d2),
            (Ok(DeleteOutcome::Deleted), Ok(DeleteOutcome::AlreadyGone))
        );
        assert_eq!(profiles_response(rec("profiles").1).unwrap().len(), 2);
        let fallback = profiles_response(reply(404, "")).unwrap();
        assert_eq!(fallback[0].name, "default");

        let list = |s: u16, b: &str| list_response(reply(s, b)).unwrap_err();
        assert!(list(401, "").requires_sign_in());
        assert!(matches!(list(403, "{}"), E::Forbidden { .. }));
        for s in [409, 502, 503] {
            assert!(matches!(list(s, "{}"), E::RunnerUnavailable { .. }));
        }
        assert!(matches!(list(500, "{}"), E::HttpStatus { status: 500, .. }));
        for bad in [
            "not json",
            "{}",
            r#"{"data":[{"id":"t","type":"terminal"}]}"#,
        ] {
            assert!(matches!(list(200, bad), E::MalformedResponse { .. }));
        }
        for bad in [
            r#"{"id":"other","deleted":true}"#,
            r#"{"id":"btab_1","deleted":false}"#,
        ] {
            let err = delete_response("btab_1", reply(200, bad)).unwrap_err();
            assert!(matches!(err, E::MalformedResponse { .. }));
        }
        let bp = profiles_response(reply(200, r#"{"data":[7]}"#)).unwrap_err();
        assert!(matches!(bp, E::MalformedResponse { .. }));
    }
}
