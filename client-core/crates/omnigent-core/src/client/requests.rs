#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use std::collections::BTreeSet;
use std::sync::{Arc, Weak};

use serde_json::Value;
use url::Url;

use super::routing::{self, Addressing, SLICE_KEY_HEADER};
use super::sessions::decode_snapshot;
use super::{ClientCore, SessionError, lock};
use crate::attachments::policy::is_identifier;
use crate::auth::mode::error_text;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum InfoReadMode {
    Share,
    Refresh,
}

pub(super) type InfoRead = futures::lock::Mutex<Option<Result<Arc<Value>, SessionError>>>;

pub(crate) const MAX_PAGE_LIMIT: u32 = 1000;

const MAX_HOST_CHAIN_READS: usize = 16;

pub(super) const ROUTING_SNAPSHOT_QUERY: [(&str, &str); 4] = [
    ("include_items", "false"),
    ("include_liveness", "false"),
    ("include_live_status", "false"),
    ("include_usage", "false"),
];

#[derive(Debug)]
pub(crate) struct Prepared {
    pub(crate) request: HttpRequest,
    pub(crate) epoch: u64,
    pub(crate) addressing: Option<Addressing>,
}

pub(super) fn encoded_body(
    encoded: Result<Vec<u8>, serde_json::Error>,
) -> Result<Vec<u8>, SessionError> {
    encoded.map_err(|error| SessionError::MalformedResponse {
        detail: format!("could not encode the request body: {error}"),
    })
}

pub(super) fn connected_base_url(base_url: &str) -> Result<Url, SessionError> {
    Url::parse(base_url).map_err(|error| SessionError::MalformedResponse {
        detail: format!("connected base URL: {error}"),
    })
}

pub(super) fn invalid_input(reason: impl Into<String>) -> SessionError {
    SessionError::InvalidInput {
        reason: reason.into(),
    }
}

pub(super) fn invalid_identifier(value: impl Into<String>) -> SessionError {
    SessionError::InvalidIdentifier {
        value: value.into(),
    }
}

pub(super) fn uncertain(detail: impl Into<String>) -> SessionError {
    SessionError::DeliveryUncertain {
        detail: detail.into(),
    }
}

pub(super) fn session_path(session_id: &str, suffix: &str) -> Result<String, SessionError> {
    validate_identifier(session_id)?;
    Ok(format!("/v1/sessions/{session_id}{suffix}"))
}

pub(super) fn host_path(host_id: &str, suffix: &str) -> Result<String, SessionError> {
    validate_identifier(host_id)?;
    Ok(format!("/v1/hosts/{host_id}{suffix}"))
}

pub(crate) fn validate_identifier(value: &str) -> Result<(), SessionError> {
    if is_identifier(value) {
        Ok(())
    } else {
        Err(invalid_identifier(value))
    }
}

pub(super) fn malformed(path: &str) -> impl Fn(String) -> SessionError + '_ {
    move |detail| malformed_detail(format!("{path}: {detail}"))
}

pub(super) fn malformed_detail(detail: impl Into<String>) -> SessionError {
    SessionError::MalformedResponse {
        detail: detail.into(),
    }
}

pub(super) fn uncertain_ack(path: &str) -> impl Fn(String) -> SessionError + '_ {
    move |detail| uncertain(format!("unreadable {path} acknowledgement: {detail}"))
}

pub(super) fn rejected(status: u16, message: impl Into<String>) -> SessionError {
    SessionError::Rejected {
        status,
        message: message.into(),
    }
}

pub(super) fn bad_request(message: impl Into<String>) -> SessionError {
    rejected(400, message)
}

pub(super) fn session_not_found(session_id: &str) -> impl Fn(SessionError) -> SessionError + '_ {
    move |error| match error {
        SessionError::HttpStatus { status: 404 } => SessionError::SessionNotFound {
            session_id: session_id.to_owned(),
        },
        other => other,
    }
}

pub(super) fn decode_list_field<R>(
    value: &Value,
    path: &str,
    key: &str,
    decode: impl Fn(&Value) -> Result<R, String>,
) -> Result<Vec<R>, SessionError> {
    let object = super::json::as_object(value, path).map_err(malformed(path))?;
    super::json::req_array(object, key)
        .map_err(malformed(path))?
        .iter()
        .map(decode)
        .collect::<Result<_, _>>()
        .map_err(malformed(path))
}

pub(crate) fn missing_session(session_id: &str) -> impl Fn(SessionError) -> SessionError + '_ {
    move |error| match error {
        SessionError::Rejected { status: 404, .. } => SessionError::SessionNotFound {
            session_id: session_id.to_owned(),
        },
        other => other,
    }
}

pub(crate) fn refused_write(session_id: &str) -> impl Fn(SessionError) -> SessionError + '_ {
    move |error| match error {
        SessionError::Forbidden => SessionError::ReadOnly,
        other => missing_session(session_id)(other),
    }
}

pub(crate) fn page_query(
    after: Option<&str>,
    limit: u32,
) -> Result<Vec<(&'static str, String)>, SessionError> {
    if !(1..=MAX_PAGE_LIMIT).contains(&limit) {
        return Err(SessionError::InvalidPageLimit { limit });
    }
    let mut query = vec![("limit", limit.to_string()), ("order", "desc".to_owned())];
    if let Some(after) = after {
        if after.is_empty() {
            return Err(SessionError::InvalidPagination);
        }
        query.push(("after", after.to_owned()));
    }
    Ok(query)
}

pub(crate) fn rejection_message(body: &[u8], status: u16) -> String {
    let parsed: Option<Value> = serde_json::from_slice(body).ok();
    parsed
        .as_ref()
        .and_then(|value| {
            value
                .get("error")
                .and_then(|error| error.get("message"))
                .and_then(Value::as_str)
                .or_else(|| value.get("error").and_then(Value::as_str))
                .or_else(|| value.get("detail").and_then(Value::as_str))
        })
        .filter(|message| !message.trim().is_empty())
        .map_or_else(
            || format!("The server refused this request (HTTP {status})."),
            |message| message.chars().take(1000).collect(),
        )
}

pub(crate) fn error_code(body: &[u8]) -> Option<String> {
    let parsed: Value = serde_json::from_slice(body).ok()?;
    parsed
        .get("error")?
        .get("code")?
        .as_str()
        .map(str::to_owned)
}

pub(crate) const HOST_OFFLINE_HOLD_HEADER: &str = "x-omnigent-hold-when-host-offline";

const HOST_OFFLINE_CODE: &str = "host_offline";

const BACKGROUND_TITLES_HEADER: &str = "X-Omnigent-Background-Session-Titles";

fn starts_session_turn(method: &str, path: &str) -> bool {
    method == "POST"
        && (path == "/v1/sessions"
            || path
                .strip_prefix("/v1/sessions/")
                .and_then(|rest| rest.strip_suffix("/events"))
                .is_some_and(|id| !id.is_empty() && !id.contains('/')))
}

fn read_transport_error(error: TransportError) -> SessionError {
    match error {
        TransportError::Cancelled => SessionError::Cancelled,
        other => SessionError::Transport(other),
    }
}

pub(super) fn address_built_request(
    state: &super::State,
    request: &mut HttpRequest,
) -> Option<Addressing> {
    if !state.routes_by_host() {
        return None;
    }
    let endpoint = state.connection.as_ref()?.endpoint();
    let url = Url::parse(&request.url).ok()?;
    let path = url
        .path()
        .strip_prefix(endpoint.mount())
        .unwrap_or_else(|| url.path())
        .to_owned();
    let addressing = state.routing.address(&request.method, &path, &[], None);
    if let (Some(host), true) = (&addressing.host, addressing.keyed) {
        request
            .headers
            .push(HttpHeader::new(SLICE_KEY_HEADER, host.as_str()));
    }
    Some(addressing)
}

fn keyed_by(mut request: HttpRequest, addressing: &Addressing) -> HttpRequest {
    if let (Some(host), true) = (&addressing.host, addressing.keyed) {
        request
            .headers
            .push(HttpHeader::new(SLICE_KEY_HEADER, host.as_str()));
    }
    request
}

fn parse_json(response: &HttpResponse, path: &str) -> Result<Value, SessionError> {
    serde_json::from_slice(&response.body).map_err(|error| SessionError::MalformedResponse {
        detail: format!("{path}: {error}"),
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Turns the server's automatic session titles on or off for this device's requests (the web's "Automatically name new sessions").
    pub fn set_background_session_titles(&self, enabled: bool) {
        lock(&self.state).background_titles_off = !enabled;
    }

    pub(crate) fn prepare(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, String)],
        body: Option<&Value>,
    ) -> Result<Prepared, SessionError> {
        let state = lock(&self.state);
        let connection = state
            .connection
            .as_ref()
            .filter(|connection| connection.is_connected())
            .ok_or(SessionError::NotConnected)?;
        let pairs: Vec<(&str, &str)> = query
            .iter()
            .map(|(name, value)| (*name, value.as_str()))
            .collect();
        let mut request = connection.request(method, path, &pairs, "application/json")?;
        let addressing = state
            .routes_by_host()
            .then(|| state.routing.address(method, path, query, body));
        if let Some(Addressing {
            host: Some(host),
            keyed: true,
            ..
        }) = &addressing
        {
            request
                .headers
                .push(HttpHeader::new(SLICE_KEY_HEADER, host.as_str()));
        }
        if state.background_titles_off && starts_session_turn(method, path) {
            request
                .headers
                .push(HttpHeader::new(BACKGROUND_TITLES_HEADER, "off"));
        }
        if let Some(body) = body {
            request
                .headers
                .push(HttpHeader::new("Content-Type", "application/json"));
            request.body = Some(encoded_body(serde_json::to_vec(body))?);
        }
        Ok(Prepared {
            request,
            epoch: state.epoch,
            addressing,
        })
    }

    pub(crate) async fn send_routed(
        &self,
        request: HttpRequest,
        addressing: Option<Addressing>,
    ) -> Result<HttpResponse, TransportError> {
        let Some(addressing) = addressing else {
            return self.transport.send(request).await;
        };
        let (request, addressing) = self.look_up_host_first(request, addressing).await;
        let response = self.transport.send(request.clone()).await?;
        if !routing::is_wrong_replica(response.status, &response.body) {
            return Ok(response);
        }
        if addressing.keyed {
            let mut keyless = request;
            keyless
                .headers
                .retain(|header| !header.name.eq_ignore_ascii_case(SLICE_KEY_HEADER));
            let retried = self.transport.send(keyless).await?;
            if (200..300).contains(&retried.status)
                && let Some(host) = &addressing.host
            {
                lock(&self.state).routing.mark_keyless(host);
            }
            return Ok(retried);
        }
        if let Some(host) = &addressing.host {
            // Sent keyless because the host was demoted, yet still the wrong replica: key it
            // again from the next request.
            lock(&self.state).routing.clear_keyless(host);
            return Ok(response);
        }
        let Some(session) = &addressing.unresolved_session else {
            return Ok(response);
        };
        let Some(host) = self.learn_session_host(session).await else {
            return Ok(response);
        };
        let mut keyed = request;
        keyed
            .headers
            .push(HttpHeader::new(SLICE_KEY_HEADER, host.as_str()));
        self.transport.send(keyed).await
    }

    async fn look_up_host_first(
        &self,
        request: HttpRequest,
        addressing: Addressing,
    ) -> (HttpRequest, Addressing) {
        let Some(session) = addressing.unresolved_session.clone() else {
            return (request, addressing);
        };
        // Another request may have learned the host since this one was built.
        let known = {
            let state = lock(&self.state);
            let host = state.routing.session_host(&session);
            let learned = host.map(|host| state.routing.addressed_to(host));
            (learned, state.routing.needs_lookup(&session))
        };
        let learned = match known {
            (Some(learned), _) => learned,
            (None, false) => return (request, addressing),
            (None, true) => {
                let Some(host) = self.learn_session_host(&session).await else {
                    return (request, addressing);
                };
                lock(&self.state).routing.addressed_to(&host)
            }
        };
        (keyed_by(request, &learned), learned)
    }

    /// The routing key to send on an event stream or WebSocket for `path` (a `GET`), on a host-sharded server; `None` elsewhere, or when the request should go keyless.
    pub fn slice_key(&self, path: &str) -> Option<String> {
        let state = lock(&self.state);
        if !state.routes_by_host() {
            return None;
        }
        let addressing = state.routing.address("GET", path, &[], None);
        addressing.keyed.then_some(addressing.host).flatten()
    }

    /// The modal host for routes with no host of their own (the session updates socket), once the first session list froze it, on a host-sharded server.
    pub fn modal_slice_key(&self) -> Option<String> {
        let state = lock(&self.state);
        if !state.routes_by_host() {
            return None;
        }
        state.routing.modal().map(str::to_owned)
    }

    /// An event stream on `path` was refused with HTTP 400 (the wrong replica; a stream's body is not read).
    pub fn stream_refused(&self, path: &str, keyed: bool) {
        let mut state = lock(&self.state);
        if !state.routes_by_host() {
            return;
        }
        let Some(host) = state.routing.address("GET", path, &[], None).host else {
            return;
        };
        if keyed {
            state.routing.mark_keyless(&host);
        } else {
            state.routing.clear_keyless(&host);
        }
    }

    /// Whether opening `session_id`'s event stream should first look its host up: the server routes by host and none is known for the session or its recorded parents.
    pub fn stream_needs_host(&self, session_id: &str) -> bool {
        let state = lock(&self.state);
        state.routes_by_host() && state.routing.session_host(session_id).is_none()
    }

    /// Looks up the host `session_id` routes by, for a stream or socket about to open.
    pub async fn resolve_session_host(&self, session_id: &str) -> bool {
        if !self.stream_needs_host(session_id) {
            return lock(&self.state).routing.session_host(session_id).is_some();
        }
        self.learn_session_host(session_id).await.is_some()
    }

    pub(super) async fn session_inventory_host(
        &self,
        session_id: &str,
        reads_inventory: bool,
    ) -> Option<String> {
        {
            let state = lock(&self.state);
            if let Some(host) = state.routing.session_host(session_id) {
                return Some(host.to_owned());
            }
            if !reads_inventory
                || !(state.routes_by_host() || state.routing.parent(session_id).is_some())
            {
                return None;
            }
        }
        self.read_host_chain(session_id).await
    }

    async fn learn_session_host(&self, session_id: &str) -> Option<String> {
        let host = self.read_host_chain(session_id).await;
        if host.is_none() {
            lock(&self.state).routing.mark_hostless(session_id);
        }
        host
    }

    async fn read_host_chain(&self, session_id: &str) -> Option<String> {
        let mut visited = BTreeSet::new();
        let mut current = session_id.to_owned();
        while visited.len() < MAX_HOST_CHAIN_READS && visited.insert(current.clone()) {
            // A child whose parent is already recorded (its parent's child list or stream
            // named it) has nothing more to say: go straight to the parent.
            let parent_known = lock(&self.state).routing.parent(&current).is_some();
            if current != session_id || !parent_known {
                self.read_routing_snapshot(&current).await?;
            }
            let state = lock(&self.state);
            if let Some(host) = state.routing.session_host(session_id) {
                return Some(host.to_owned());
            }
            current = state.routing.parent(&current)?.to_owned();
        }
        None
    }

    async fn read_routing_snapshot(&self, session_id: &str) -> Option<()> {
        let path = format!("/v1/sessions/{session_id}");
        let (request, epoch) = {
            let state = lock(&self.state);
            let connection = state.connection.as_ref()?;
            let request = connection
                .request("GET", &path, &ROUTING_SNAPSHOT_QUERY, "application/json")
                .ok()?;
            (request, state.epoch)
        };
        let response = self.transport.send(request).await.ok()?;
        if !(200..300).contains(&response.status) {
            return None;
        }
        let decoded = decode_snapshot(&response.body).ok()?;
        let mut state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() {
            return None;
        }
        decoded.projection.record_routing(&mut state.routing);
        Some(())
    }

    pub(crate) async fn read(&self, prepared: Prepared) -> Result<HttpResponse, SessionError> {
        self.read_with_bearer_revision(prepared, None).await
    }

    pub(super) async fn send_checked(
        &self,
        prepared: Prepared,
        bearer_revision: Option<u64>,
    ) -> Result<HttpResponse, SessionError> {
        let result = self
            .send_routed(prepared.request, prepared.addressing)
            .await;
        let mut state = lock(&self.state);
        if state.epoch != prepared.epoch
            || !state.is_connected()
            || bearer_revision.is_some_and(|revision| state.bearer_revision != revision)
        {
            return Err(SessionError::NotConnected);
        }
        let response = result.map_err(read_transport_error)?;
        if response.status == 401 {
            state.authentication_failed();
            return Err(SessionError::Unauthorized {
                reason: error_text(&response.body),
            });
        }
        Ok(response)
    }

    async fn read_with_bearer_revision(
        &self,
        prepared: Prepared,
        bearer_revision: Option<u64>,
    ) -> Result<HttpResponse, SessionError> {
        let response = self.send_checked(prepared, bearer_revision).await?;
        match response.status {
            200 | 202 => Ok(response),
            status @ 300..=399 => Err(SessionError::RedirectNotAllowed { status }),
            403 => Err(SessionError::Forbidden),
            status => Err(SessionError::HttpStatus { status }),
        }
    }

    pub(super) async fn server_info(&self, mode: InfoReadMode) -> Result<Arc<Value>, SessionError> {
        let (flight, epoch, revision) = {
            let mut state = lock(&self.state);
            if !state.is_connected() {
                return Err(SessionError::NotConnected);
            }
            let flight = if mode == InfoReadMode::Share
                && let Some(flight) = state.info_read.upgrade()
            {
                flight
            } else {
                let flight = Arc::new(InfoRead::default());
                state.info_read = Arc::downgrade(&flight);
                flight
            };
            (flight, state.epoch, state.bearer_revision)
        };
        // Dropping the reader releases the async lock. The next waiter can issue its own read.
        let mut result = flight.lock().await;
        {
            let state = lock(&self.state);
            if state.epoch != epoch || state.bearer_revision != revision {
                return Err(SessionError::NotConnected);
            }
        }
        if let Some(previous) = &*result {
            return previous.clone();
        }
        let prepared = self.prepare("GET", "/v1/info", &[], None)?;
        if prepared.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        let read = self
            .read_with_bearer_revision(prepared, Some(revision))
            .await
            .and_then(|response| parse_json(&response, "/v1/info").map(Arc::new));
        let mut state = lock(&self.state);
        if Weak::ptr_eq(&state.info_read, &Arc::downgrade(&flight)) {
            state.info_read = Weak::new();
        }
        if read.is_ok() && (state.epoch != epoch || state.bearer_revision != revision) {
            return Err(SessionError::NotConnected);
        }
        result.replace(read.clone());
        read
    }

    pub(crate) async fn get_json(
        &self,
        path: &str,
        query: &[(&str, String)],
    ) -> Result<Value, SessionError> {
        self.read_json(self.prepare("GET", path, query, None)?, path)
            .await
    }

    pub(super) async fn read_json(
        &self,
        prepared: Prepared,
        path: &str,
    ) -> Result<Value, SessionError> {
        let response = self.read(prepared).await?;
        parse_json(&response, path)
    }

    pub(crate) async fn write(&self, prepared: Prepared) -> Result<HttpResponse, SessionError> {
        self.write_allowing(prepared, None).await
    }

    pub(crate) async fn write_allowing(
        &self,
        prepared: Prepared,
        allowed: Option<u16>,
    ) -> Result<HttpResponse, SessionError> {
        self.write_outcome(prepared, allowed)
            .await
            .map_err(|failed| failed.error)
    }

    pub(crate) async fn write_or_lose(
        &self,
        prepared: Prepared,
    ) -> Result<HttpResponse, FailedWrite> {
        self.write_outcome(prepared, None).await
    }

    async fn write_outcome(
        &self,
        prepared: Prepared,
        allowed: Option<u16>,
    ) -> Result<HttpResponse, FailedWrite> {
        let path = prepared.request.url.clone();
        // A `wrong_replica` refusal did not deliver, so re-addressing it cannot duplicate a write.
        let result = self
            .send_routed(prepared.request, prepared.addressing)
            .await;
        let mut state = lock(&self.state);
        let uncertain = |detail: String| SessionError::DeliveryUncertain { detail };
        // A connection never made sent nothing: the write did not deliver, whatever came after.
        let response = result.map_err(|error| FailedWrite {
            link_lost: matches!(
                error,
                TransportError::Offline { .. } | TransportError::Other { .. }
            ),
            error: if error.is_unsent() {
                SessionError::Transport(error)
            } else {
                uncertain(error.to_string())
            },
        })?;
        if state.epoch != prepared.epoch || !state.is_connected() {
            return Err(
                uncertain("the connection ended while the write was in flight".into()).into(),
            );
        }
        let answer = match response.status {
            200..=202 | 204 => Ok(response),
            status if Some(status) == allowed => Ok(response),
            status @ 300..=399 => Err(uncertain(format!(
                "the server redirected the write (HTTP {status})"
            ))),
            401 => {
                state.authentication_failed();
                Err(SessionError::Unauthorized {
                    reason: error_text(&response.body),
                })
            }
            403 => Err(SessionError::Forbidden),
            status @ 400..=499 => Err(SessionError::Rejected {
                status,
                message: rejection_message(&response.body, status),
            }),
            503 if error_code(&response.body).as_deref() == Some(HOST_OFFLINE_CODE) => {
                Err(SessionError::HostOffline {
                    message: rejection_message(&response.body, 503),
                })
            }
            status => Err(uncertain(format!(
                "{} answered HTTP {status}",
                redact_query(&path)
            ))),
        };
        answer.map_err(FailedWrite::from)
    }

    pub(crate) async fn write_json(
        &self,
        method: &str,
        path: &str,
        body: &Value,
    ) -> Result<Value, SessionError> {
        let response = self
            .write(self.prepare(method, path, &[], Some(body))?)
            .await?;
        acknowledgement(path, &response)
    }
}

pub(crate) fn acknowledgement(path: &str, response: &HttpResponse) -> Result<Value, SessionError> {
    serde_json::from_slice(&response.body).map_err(|error| SessionError::DeliveryUncertain {
        detail: format!("unreadable acknowledgement from {path}: {error}"),
    })
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct FailedWrite {
    pub(crate) error: SessionError,
    pub(crate) link_lost: bool,
}

impl FailedWrite {
    pub(crate) const fn is_not_found(&self) -> bool {
        matches!(self.error, SessionError::Rejected { status: 404, .. })
    }
}

impl From<SessionError> for FailedWrite {
    fn from(error: SessionError) -> Self {
        Self {
            error,
            link_lost: false,
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    pub(super) async fn get_decoded<R>(
        &self,
        path: &str,
        query: &[(&str, String)],
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let result = self.get_json(path, query).await;
        self.dispatch();
        decode(&result?).map_err(malformed(path))
    }

    pub(super) async fn get_list<R>(
        &self,
        path: &str,
        query: &[(&str, String)],
        key: &str,
        decode: impl Fn(&Value) -> Result<R, String>,
    ) -> Result<Vec<R>, SessionError> {
        let result = self.get_json(path, query).await;
        self.dispatch();
        decode_list_field(&result?, path, key, decode)
    }

    pub(super) async fn write_empty(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<(), SessionError> {
        let result = match self.prepare(method, path, &[], body) {
            Ok(prepared) => self.write(prepared).await.map(drop),
            Err(error) => Err(error),
        };
        self.dispatch();
        result
    }

    pub(super) async fn write_decoded<R>(
        &self,
        method: &str,
        path: &str,
        body: &Value,
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let result = self.write_json(method, path, body).await;
        self.dispatch();
        decode(&result?).map_err(malformed(path))
    }

    pub(super) async fn write_json_empty(
        &self,
        method: &str,
        path: &str,
        body: &Value,
    ) -> Result<(), SessionError> {
        let result = self.write_json(method, path, body).await;
        self.dispatch();
        result.map(drop)
    }

    pub(super) async fn collect_pages<R>(
        &self,
        path: &str,
        base_query: &[(&str, String)],
        max_pages: usize,
        mut step: impl FnMut(&Value, Option<&str>) -> Result<(Vec<R>, Option<String>), SessionError>,
    ) -> Result<Vec<R>, SessionError> {
        let mut items = Vec::new();
        let mut after: Option<String> = None;
        let mut cursors = BTreeSet::new();
        for _ in 0..max_pages {
            let mut query = base_query.to_vec();
            if let Some(cursor) = &after {
                query.push(("after", cursor.clone()));
            }
            let value = self.get_json(path, &query).await?;
            let (page, next) = step(&value, after.as_deref())?;
            items.extend(page);
            match next {
                Some(cursor) if cursors.insert(cursor.clone()) => after = Some(cursor),
                Some(_) => return Err(SessionError::InvalidPagination),
                None => break,
            }
        }
        Ok(items)
    }

    pub(super) async fn write_acked<R>(
        &self,
        method: &str,
        path: &str,
        body: &Value,
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        let result = self.write_json(method, path, body).await;
        self.dispatch();
        decode(&result?).map_err(uncertain_ack(path))
    }

    pub(crate) async fn write_json_or_conflict(
        &self,
        method: &str,
        path: &str,
        body: &Value,
    ) -> Result<Result<Value, Value>, SessionError> {
        let prepared = self.prepare(method, path, &[], Some(body))?;
        let response = self.write_allowing(prepared, Some(409)).await?;
        let parsed = serde_json::from_slice(&response.body);
        if response.status == 409 {
            return Ok(Err(parsed.unwrap_or(Value::Null)));
        }
        parsed
            .map(Ok)
            .map_err(|error| SessionError::DeliveryUncertain {
                detail: format!("unreadable acknowledgement from {path}: {error}"),
            })
    }
}

fn redact_query(url: &str) -> &str {
    url.split_once('?').map_or(url, |(path, _)| path)
}

#[cfg(test)]
mod tests {
    use std::pin::pin;

    use futures::executor::block_on;
    use serde_json::json;

    use super::super::test_support::{
        Reply, RouteTransport, connected, lines_after_connect, still_pending,
    };
    use super::*;

    const WRITE_PATH: &str = "/v1/sessions/conv_a/read-state";

    fn write_core(reply: Reply) -> ClientCore<RouteTransport> {
        let t = RouteTransport::local();
        t.respond(Some("POST"), WRITE_PATH, None, reply);
        connected(t)
    }

    #[test]
    fn write_delivery_uncertainty_disconnect_and_malformed_read() {
        use SessionError as E;

        let post = |reply| block_on(write_core(reply).write_json("POST", WRITE_PATH, &json!({})));
        assert!(
            matches!(post(Reply::json(302, "")), Err(E::DeliveryUncertain { detail }) if detail.contains("HTTP 302"))
        );
        assert!(
            matches!(post(Reply::json(200, "bad")), Err(E::DeliveryUncertain { detail }) if detail.contains("unreadable"))
        );
        let c401 = write_core(Reply::json(401, r#"{"detail":"expired"}"#));
        assert!(matches!(
            block_on(c401.write_json("POST", WRITE_PATH, &json!({}))),
            Err(E::Unauthorized { .. })
        ));
        assert!(!lock(&c401.state).is_connected());

        let msg = || "no answer".to_owned();
        let failed = |err: TransportError| {
            let core = write_core(Reply::Fail(err));
            let res = block_on(core.write_json("POST", WRITE_PATH, &json!({})));
            assert_eq!(lines_after_connect(&core), [format!("POST {WRITE_PATH}")]);
            res.unwrap_err()
        };
        let offline = TransportError::Offline { message: msg() };
        assert_eq!(failed(offline.clone()), E::Transport(offline));
        for sent in [
            TransportError::Timeout { message: msg() },
            TransportError::Cancelled,
            TransportError::Tls { message: msg() },
        ] {
            assert_eq!(
                failed(sent.clone()),
                E::DeliveryUncertain {
                    detail: sent.to_string()
                }
            );
        }

        let disc = write_core(Reply::json(200, "{}"));
        let gate = disc.transport().gate("POST", WRITE_PATH);
        let body = json!({});
        let mut w = pin!(disc.write_json("POST", WRITE_PATH, &body));
        assert!(still_pending(w.as_mut()));
        disc.disconnect();
        gate.open();
        assert!(
            matches!(block_on(w), Err(E::DeliveryUncertain { detail }) if detail.contains("in flight"))
        );

        let rt = RouteTransport::local();
        rt.ok("/v1/odd", "bad");
        assert!(
            matches!(block_on(connected(rt).get_json("/v1/odd", &[])), Err(E::MalformedResponse { detail }) if detail.starts_with("/v1/odd: "))
        );
    }

    #[test]
    fn query_identifiers_turns_error_codes_and_rejections() {
        use SessionError as E;

        assert_eq!(page_query(None, 0), Err(E::InvalidPageLimit { limit: 0 }));
        assert_eq!(
            page_query(None, 1001),
            Err(E::InvalidPageLimit { limit: 1001 })
        );
        assert_eq!(page_query(Some(""), 5), Err(E::InvalidPagination));
        let want_q = vec![
            ("limit", "1000".into()),
            ("order", "desc".into()),
            ("after", "c".into()),
        ];
        assert_eq!(page_query(Some("c"), 1000).unwrap(), want_q);

        for id in ["", "../info", "a/b", "a?x", "a#f", "a b"] {
            assert!(validate_identifier(id).is_err(), "{id:?}");
        }
        assert_eq!(validate_identifier("conv_A-1"), Ok(()));

        for (m, p, want) in [
            ("POST", "/v1/sessions", true),
            ("POST", "/v1/sessions/c1/events", true),
            ("GET", "/v1/sessions", false),
            ("POST", "/v1/sessions/c1/fork", false),
            ("POST", "/v1/sessions//events", false),
        ] {
            assert_eq!(starts_session_turn(m, p), want);
        }

        let off = br#"{"error":{"code":"host_offline","message":"off"}}"#;
        assert_eq!(error_code(off).as_deref(), Some("host_offline"));
        assert_eq!(error_code(br#"{"error":"busy"}"#), None);

        let gone = E::SessionNotFound {
            session_id: "c".into(),
        };
        let rej = |status| E::Rejected {
            status,
            message: "no".into(),
        };
        assert_eq!(refused_write("c")(E::Forbidden), E::ReadOnly);
        assert_eq!(refused_write("c")(rej(404)), gone);
        assert_eq!(missing_session("c")(rej(404)), gone);
        assert_eq!(
            rejection_message(br#"{"error":{"message":"busy"}}"#, 409),
            "busy"
        );
        assert_eq!(rejection_message(br#"{"detail":"nope"}"#, 422), "nope");
        assert_eq!(
            rejection_message(b"<html>", 400),
            "The server refused this request (HTTP 400)."
        );
    }
}
