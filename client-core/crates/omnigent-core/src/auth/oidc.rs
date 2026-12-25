//! Native OIDC sign-in: PKCE against the server's `/auth/login` native parameters, the `POST /auth/native-token` exchange, and the per-origin refresh grant behind `POST /oauth/token` and `POST /oauth/revoke`.

use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::task::{Context, Poll, Waker};

use serde_json::{Map, Value, json};
use url::Url;

use super::errors::{ExchangeFailure, NetworkCause, OidcError, RevokeOutcome};
use super::oidc_session::SignOutGenerations;
use super::pkce::{self, CODE_CHALLENGE_METHOD, PkcePair};
use super::{
    EntropySource, SecretString, SecureStore, SecureStoreError, SecureStoreKey,
    is_header_safe_token,
};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::server_url;

use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};
pub use omnigent_protocol::manifest::IOS_NATIVE_REDIRECT_URI;
pub_consts! {
    pub const MAX_SESSION_LIFETIME_MS: u64 = 400 * 24 * 3_600_000 => "Longest session lifetime accepted from the server: the 400-day cookie cap of RFC 6265bis.";
    pub const GRANT_RECORD_VERSION: u64 = 1 => "Version of the stored grant record.";
}
pub_structs! {
    /// A server URL resolved to its credential origin, host label and mount-aware endpoints.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct OidcServer { url: Url, origin: String, host: String }
    /// A redirect URI the native sign-in delivers its code to.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct NativeRedirect { uri: String, url: Url }
    /// One sign-in in progress. `Debug` is redacted: the state and verifier are secrets.
    #[derive(Clone, PartialEq, Eq)] pub struct OidcSignInAttempt { server: OidcServer, redirect: NativeRedirect, state: SecretString, pkce: PkcePair, authorize_url: String }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct OidcSession { pub token: SecretString, pub expires_at_ms: Option<u64> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct OidcGrant { pub refresh_token: SecretString, pub user_id: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SignedIn { pub session: OidcSession, pub user_id: Option<String>, pub stale_grant_error: Option<SecureStoreError> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PendingRevocation { server: OidcServer, grant: OidcGrant }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ForgottenGrant { pub revocation: Option<PendingRevocation>, pub load_error: Option<OidcError>, pub delete_error: Option<OidcError> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SignOutReport { pub revocation: Option<RevokeOutcome>, pub load_error: Option<OidcError>, pub delete_error: Option<OidcError> }
    /// The OIDC credential manager for every server, over the host transport and secure store.
    #[derive(Debug)] pub struct OidcCredentials<T, S> { transport: T, store: S, flights: Mutex<HashMap<String, Arc<Flight>>>, next_flight: AtomicU64, sign_outs: Mutex<SignOutGenerations> }
    #[derive(Debug)] struct Flight { id: u64, cancelled: AtomicBool, state: Mutex<FlightState> }
}
impl OidcServer {
    methods! {
        pub fn new(server_url: &str) -> Result<Self, OidcError> => "Parses a normalized server URL.\n# Errors\n[`OidcError::InvalidServerUrl`]." {
            Self::from_url(Url::parse(server_url).map_err(|_| OidcError::InvalidServerUrl)?)
        }
        pub fn from_url(url: Url) -> Result<Self, OidcError> => "See [`OidcServer::new`].\n# Errors\n[`OidcError::InvalidServerUrl`]." {
            if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none_or(str::is_empty) { return Err(OidcError::InvalidServerUrl); }
            Ok(Self { origin: server_url::origin(&url), host: server_url::host_label(&url), url })
        }
        #[must_use] pub const fn url(&self) -> &Url => "The server URL as given." { &self.url }
        #[must_use] pub fn origin(&self) -> &str => "`scheme://host[:port]`, lower-cased." { &self.origin }
        #[must_use] pub fn host(&self) -> &str => "`host[:port]`, for messages." { &self.host }
        #[must_use] pub fn is_https(&self) -> bool => "Whether the server is https." { self.url.scheme() == "https" }
        pub fn endpoint(&self, route: &str) -> Result<Url, OidcError> => "`route` under the server's mount.\n# Errors\n[`OidcError::InvalidServerUrl`] for a relative route." {
            server_url::endpoint(&self.url, route).ok_or(OidcError::InvalidServerUrl)
        }
        #[must_use] pub fn grant_key(&self) -> SecureStoreKey => "Where this server's refresh grant is stored." { SecureStoreKey::new(SecureStoreKey::OIDC_NAMESPACE, self.origin.clone()) }
    }
}
impl NativeRedirect {
    methods! {
        #[must_use] pub fn parse(uri: &str) -> Option<Self> => "Validates `uri`'s shape." {
            let url = Url::parse(uri).ok()?;
            let loopback = omnigent_protocol::manifest::is_loopback_redirect_uri(uri);
            let private_use = !matches!(url.scheme(), "http" | "https") && url.scheme().contains('.') && url.host().is_none() && url.path().starts_with('/');
            if !(loopback || private_use) || url.query().is_some() || url.fragment().is_some() || !url.username().is_empty() { return None; }
            Some(Self { uri: uri.to_owned(), url })
        }
        #[must_use] pub fn as_str(&self) -> &str => "The URI exactly as registered." { &self.uri }
        #[must_use] pub fn scheme(&self) -> &str => "The callback scheme to hand `ASWebAuthenticationSession`, or `http`." { self.url.scheme() }
        #[must_use] pub fn matches(&self, callback: &Url) -> bool => "Whether `callback` was delivered to this redirect." {
            callback.scheme() == self.url.scheme() && callback.host() == self.url.host() && callback.port() == self.url.port()
                && callback.path() == self.url.path() && callback.username().is_empty() && callback.password().is_none()
        }
    }
}
impl std::fmt::Debug for OidcSignInAttempt {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OidcSignInAttempt")
            .field("origin", &self.server.origin)
            .field("redirect", &self.redirect.uri)
            .finish_non_exhaustive()
    }
}
methods! {
    pub fn begin_sign_in(server: &OidcServer, redirect_uri: &str, entropy: &dyn EntropySource) -> Result<OidcSignInAttempt, OidcError> => "Starts a sign-in to `server`.\n# Errors\n[`OidcError::RedirectNotAccepted`] or [`OidcError::BrowserUnavailable`]." {
        let redirect = NativeRedirect::parse(redirect_uri).ok_or_else(|| OidcError::RedirectNotAccepted { host: server.host.clone() })?;
        let unavailable = |_| OidcError::BrowserUnavailable { host: server.host.clone() };
        let pkce = PkcePair::generate(entropy).map_err(unavailable)?;
        let state = SecretString::new(pkce::random_value(entropy).map_err(unavailable)?);
        let mut login = server.endpoint("/auth/login")?;
        login.query_pairs_mut()
            .append_pair("native_redirect_uri", redirect.as_str()).append_pair("native_state", state.expose())
            .append_pair("code_challenge", &pkce.challenge).append_pair("code_challenge_method", CODE_CHALLENGE_METHOD);
        Ok(build! { OidcSignInAttempt { server: server.clone(), redirect, state, pkce, authorize_url: login.into() } })
    }
    #[must_use] pub fn form_items(query: Option<&str>) -> Option<Vec<(String, Option<String>)>> => "A query decoded as `application/x-www-form-urlencoded`." {
        let Some(query) = query.filter(|q| !q.is_empty()) else { return Some(Vec::new()); };
        query.split('&').filter(|p| !p.is_empty()).map(|pair| {
            let (name, value) = pair.split_once('=').map_or((pair, None), |(n, v)| (n, Some(v)));
            let decoded = if let Some(v) = value { Some(form_decode(v)?) } else { None };
            Some((form_decode(name)?, decoded))
        }).collect()
    }
    fn form_decode(raw: &str) -> Option<String> {
        let (mut bytes, mut input) = (Vec::with_capacity(raw.len()), raw.bytes());
        while let Some(b) = input.next() {
            lut! { b; b'+' => bytes.push(b' '); b'%' => bytes.push((crate::deeplink::hex_value(input.next()?)? << 4) | crate::deeplink::hex_value(input.next()?)?); o => bytes.push(o); }
        }
        String::from_utf8(bytes).ok()
    }
    fn form_post(server: &OidcServer, route: &str, fields: &[(&str, &str)]) -> Result<HttpRequest, OidcError> {
        Ok(build! { HttpRequest { method: "POST".into(), url: server.endpoint(route)?.into(), headers: vec![HttpHeader::new("Content-Type", "application/x-www-form-urlencoded"), HttpHeader::new("Accept", "application/json")], body: Some(pkce::form_body(fields)) } })
    }
    fn network(server: &OidcServer, cause: NetworkCause) -> OidcError { OidcError::Network { host: server.host.clone(), cause } }
    fn store_error(server: &OidcServer, error: SecureStoreError) -> OidcError { OidcError::Store { host: server.host.clone(), error } }
    fn json_body(response: &HttpResponse) -> Option<Map<String, Value>> { lut! { serde_json::from_slice(&response.body); Ok(Value::Object(o)) => Some(o); _ => None; } }
    fn session_from(body: Option<&Map<String, Value>>, key: &str, requested_at_ms: u64) -> Option<OidcSession> {
        let body = body?;
        let token = body.get(key).and_then(Value::as_str).filter(|t| is_header_safe_token(t))?;
        let expires_at_ms = body.get("expires_in").and_then(Value::as_f64).filter(|s| s.is_finite() && *s > 0.0)
            .map(|s| requested_at_ms.saturating_add(super::accounts::seconds_to_ms(s).min(MAX_SESSION_LIFETIME_MS)));
        Some(OidcSession { token: SecretString::new(token), expires_at_ms })
    }
    fn string_field(body: Option<&Map<String, Value>>, key: &str) -> Option<String> { body?.get(key).and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_owned) }
}
impl OidcSignInAttempt {
    methods! {
        #[must_use] pub fn authorize_url(&self) -> &str => "The page to open in the sign-in sheet." { &self.authorize_url }
        #[must_use] pub const fn server(&self) -> &OidcServer => "The server." { &self.server }
        #[must_use] pub const fn redirect(&self) -> &NativeRedirect => "The redirect the sheet must capture." { &self.redirect }
        pub fn authorization_code(&self, callback: &str) -> Result<SecretString, OidcError> => "The code in a callback for this sign-in.\n# Errors\n[`OidcError::InvalidCallback`] or [`OidcError::SignInRefused`]." {
            let invalid = || OidcError::InvalidCallback { host: self.server.host.clone() };
            let url = Url::parse(callback).map_err(|_| invalid())?;
            if !self.redirect.matches(&url) || url.fragment().is_some() { return Err(invalid()); }
            let items = form_items(url.query()).ok_or_else(invalid)?;
            let states: Vec<_> = items.iter().filter(|(n, _)| n == "state").collect();
            if states.len() != 1 || states.first().and_then(|(_, v)| v.as_deref()) != Some(self.state.expose()) { return Err(invalid()); }
            if items.iter().any(|(n, _)| n == "error") {
                let description = items.iter().find(|(n, _)| n == "error_description").and_then(|(_, v)| v.clone());
                return Err(OidcError::SignInRefused { host: self.server.host.clone(), description });
            }
            let codes: Vec<_> = items.iter().filter(|(n, _)| n == "code").collect();
            lut! { codes.as_slice(); [(_, Some(code))] if !code.is_empty() => Ok(SecretString::new(code.clone())); _ => Err(invalid()); }
        }
        pub fn exchange_request(&self, code: &SecretString) -> Result<HttpRequest, OidcError> => "`POST /auth/native-token` with the code, verifier and redirect URI.\n# Errors\n[`OidcError::InvalidServerUrl`]." {
            form_post(&self.server, "/auth/native-token", &[("code", code.expose()), ("code_verifier", self.pkce.verifier.expose()), ("redirect_uri", self.redirect.as_str())])
        }
    }
}
impl OidcSession {
    methods! { #[must_use] pub fn renewal_delay_ms(&self, now_ms: u64) -> Option<u64> => "Renewal delay per [`super::renewal_delay_ms`], or `None` if expiry is unknown." { self.expires_at_ms.map(|e| super::renewal_delay_ms(e, now_ms)) } }
}
impl OidcGrant {
    methods! {
        #[must_use] pub fn to_record(&self) -> Vec<u8> => "Encodes the versioned JSON grant record." {
            let mut record = Map::new();
            record.insert("version".into(), json!(GRANT_RECORD_VERSION));
            record.insert("refreshToken".into(), json!(self.refresh_token.expose()));
            if let Some(id) = &self.user_id { record.insert("userID".into(), json!(id)); }
            Value::Object(record).to_string().into_bytes()
        }
        #[must_use] pub fn from_record(bytes: &[u8]) -> Option<Self> => "Decodes a stored grant record." {
            let v: Value = serde_json::from_slice(bytes).ok()?;
            if v.get("version").and_then(Value::as_u64) != Some(GRANT_RECORD_VERSION) { return None; }
            let refresh_token = v.get("refreshToken").and_then(Value::as_str).filter(|t| !t.is_empty())?;
            let user_id = lut! { v.get("userID"); None | Some(Value::Null) => None; Some(Value::String(id)) => Some(id.clone()); Some(_) => return None; };
            Some(Self { refresh_token: SecretString::new(refresh_token), user_id })
        }
    }
}
impl SignOutReport {
    methods! { #[must_use] pub const fn is_complete(&self) -> bool => "Whether the grant is gone locally (the revoke is best effort)." { self.delete_error.is_none() } }
}
/// How a session check presents the token.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionPresentation<'a> {
    /// As the named session cookie (the web shell).
    Cookie(&'a str),
    /// As `Authorization: Bearer` (native API clients).
    Bearer,
}
pub_enums! { #[derive(Debug)] enum FlightState { Running(Vec<Waker>), Done(Result<OidcSession, OidcError>), Abandoned } }
fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}
impl Flight {
    methods! {
        fn settle(&self, state: FlightState) {
            let prev = std::mem::replace(&mut *lock(&self.state), state);
            if let FlightState::Running(wakers) = prev {
                for waker in wakers { waker.wake(); }
            }
        }
    }
}
struct JoinFlight(Arc<Flight>);
impl Future for JoinFlight {
    type Output = Option<Result<OidcSession, OidcError>>;
    fn poll(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        let mut state = lock(&self.0.state);
        lut! { &mut *state;
            FlightState::Running(wakers) => { if !wakers.iter().any(|w| w.will_wake(cx.waker())) { wakers.push(cx.waker().clone()); } Poll::Pending };
            FlightState::Done(result) => Poll::Ready(Some(result.clone()));
            FlightState::Abandoned => Poll::Ready(None);
        }
    }
}
struct Leader<'a> {
    flights: &'a Mutex<HashMap<String, Arc<Flight>>>,
    origin: String,
    flight: Arc<Flight>,
    finished: bool,
}
impl Leader<'_> {
    methods! {
        fn release(&self) { let mut fs = lock(self.flights); if fs.get(&self.origin).is_some_and(|c| c.id == self.flight.id) { fs.remove(&self.origin); } }
        fn finish(mut self, result: &Result<OidcSession, OidcError>) { self.finished = true; self.release(); self.flight.settle(FlightState::Done(result.clone())); }
    }
}
impl Drop for Leader<'_> {
    fn drop(&mut self) {
        if !self.finished {
            self.release();
            self.flight.settle(FlightState::Abandoned);
        }
    }
}
#[allow(clippy::future_not_send, reason = "WASM hosts are !Send by design")]
impl<T: HttpTransport, S: SecureStore> OidcCredentials<T, S> {
    methods! {
        pub fn new(transport: T, store: S) -> Self => "A manager over the host's transport and secure store." {
            build! { Self { transport, store, flights: Mutex::new(HashMap::new()), sign_outs: Mutex::new(SignOutGenerations::default()), next_flight: AtomicU64::new(0) } }
        }
        pub const fn transport(&self) -> &T => "The transport." { &self.transport }
        pub const fn store(&self) -> &S => "The store." { &self.store }
        async fn send(&self, server: &OidcServer, request: HttpRequest) -> Result<HttpResponse, OidcError> {
            self.transport.send(request).await.map_err(|e| network(server, NetworkCause::Transport(e)))
        }
        pub async fn complete_sign_in(&self, attempt: &OidcSignInAttempt, callback_url: &str, now_ms: u64) -> Result<SignedIn, OidcError> => "Exchanges the callback's code and stores the server's refresh grant.\n# Errors\nCallback, network, exchange, store or cancellation errors." {
            let (server, code) = (&attempt.server, attempt.authorization_code(callback_url)?);
            let started = lock(&self.sign_outs).current(&server.origin);
            let signed_out_since = || !lock(&self.sign_outs).is_current(started, &server.origin);
            let response = self.send(server, attempt.exchange_request(&code)?).await?;
            let body = json_body(&response);
            let exchange_failed = |cause| OidcError::ExchangeFailed { host: server.host.clone(), cause };
            if response.status != 200 { return Err(exchange_failed(ExchangeFailure::Status { status: response.status, error: string_field(body.as_ref(), "error") })); }
            let session = session_from(body.as_ref(), "token", now_ms).ok_or_else(|| exchange_failed(ExchangeFailure::InvalidToken))?;
            let (user_id, mut stale_grant_error) = (string_field(body.as_ref(), "user_id"), None);
            if let Some(refresh_token) = string_field(body.as_ref(), "refresh_token") {
                let grant = OidcGrant { refresh_token: SecretString::new(refresh_token), user_id: user_id.clone() };
                if signed_out_since() { self.revoke(PendingRevocation { server: server.clone(), grant }).await; return Err(OidcError::Cancelled); }
                if let Err(error) = self.store.set(server.grant_key(), grant.to_record()).await {
                    let revocation = self.revoke(PendingRevocation { server: server.clone(), grant }).await;
                    return Err(OidcError::GrantNotSaved { host: server.host.clone(), error, revocation });
                }
                if signed_out_since() { return Err(self.undo_save_after_sign_out(server, grant).await); }
            } else if let Err(error) = self.store.delete(server.grant_key()).await { stale_grant_error = Some(error); }
            Ok(SignedIn { session, user_id, stale_grant_error })
        }
        pub async fn refresh(&self, server: &OidcServer, now_ms: u64) -> Result<OidcSession, OidcError> => "Mints a session from the stored grant, with one request in flight per origin.\n# Errors\nGrant, network, store or cancellation errors." {
            loop {
                let (flight, leads) = self.claim_flight(&server.origin);
                if leads {
                    let leader = build! { Leader { flights: &self.flights, origin: server.origin.clone(), flight: Arc::clone(&flight), finished: false } };
                    let result = self.perform_refresh(server, now_ms, &flight).await;
                    leader.finish(&result);
                    return result;
                }
                if let Some(result) = JoinFlight(flight).await { return result; }
            }
        }
        fn claim_flight(&self, origin: &str) -> (Arc<Flight>, bool) {
            let mut flights = lock(&self.flights);
            if let Some(f) = flights.get(origin).map(Arc::clone) { drop(flights); return (f, false); }
            let flight = Arc::new(build! { Flight { id: self.next_flight.fetch_add(1, Ordering::Relaxed), cancelled: AtomicBool::new(false), state: Mutex::new(FlightState::Running(Vec::new())) } });
            flights.insert(origin.to_owned(), Arc::clone(&flight));
            drop(flights);
            (flight, true)
        }
        async fn perform_refresh(&self, server: &OidcServer, now_ms: u64, flight: &Flight) -> Result<OidcSession, OidcError> {
            let no_grant = || OidcError::NoStoredGrant { host: server.host.clone() };
            let stored = self.store.get(server.grant_key()).await.map_err(|e| store_error(server, e))?.ok_or_else(no_grant)?;
            let Some(grant) = OidcGrant::from_record(&stored) else { self.forget(server).await?; return Err(no_grant()); };
            let request = form_post(server, "/oauth/token", &[("grant_type", "refresh_token"), ("refresh_token", grant.refresh_token.expose())])?;
            let response = self.send(server, request).await?;
            if flight.cancelled.load(Ordering::Acquire) { return Err(OidcError::Cancelled); }
            let body = json_body(&response);
            if response.status == 200 {
                let session = session_from(body.as_ref(), "access_token", now_ms).ok_or_else(|| network(server, NetworkCause::InvalidToken))?;
                if let Some(rotated) = string_field(body.as_ref(), "refresh_token").filter(|t| t != grant.refresh_token.expose()) {
                    let rotated = OidcGrant { refresh_token: SecretString::new(rotated), user_id: grant.user_id };
                    self.store.set(server.grant_key(), rotated.to_record()).await.map_err(|e| store_error(server, e))?;
                    if flight.cancelled.load(Ordering::Acquire) { return Err(self.undo_save_after_sign_out(server, rotated).await); }
                }
                return Ok(session);
            }
            let dead = lut! { (string_field(body.as_ref(), "error").as_deref(), response.status);
                (Some("invalid_grant"), _) => OidcError::GrantRejected { host: server.host.clone() };
                (Some("expired_token"), _) => OidcError::GrantExpired { host: server.host.clone() };
                (_, 404) => no_grant();
                (_, status) => return Err(network(server, NetworkCause::Status(status)));
            };
            self.forget(server).await?;
            Err(dead)
        }
        async fn undo_save_after_sign_out(&self, server: &OidcServer, grant: OidcGrant) -> OidcError {
            let forgotten = self.forget(server).await;
            self.revoke(PendingRevocation { server: server.clone(), grant }).await;
            forgotten.err().unwrap_or(OidcError::Cancelled)
        }
        async fn forget(&self, server: &OidcServer) -> Result<(), OidcError> { self.store.delete(server.grant_key()).await.map_err(|e| store_error(server, e)) }
        pub async fn has_stored_grant(&self, server: &OidcServer) -> Result<bool, OidcError> => "Whether a readable refresh grant is stored for the server's origin.\n# Errors\n[`OidcError::Store`]." {
            Ok(self.store.get(server.grant_key()).await.map_err(|e| store_error(server, e))?.is_some_and(|b| OidcGrant::from_record(&b).is_some()))
        }
        pub async fn forget_grant(&self, server: &OidcServer) -> ForgottenGrant => "Drops any refresh or code exchange in flight and deletes the stored grant." {
            lock(&self.sign_outs).sign_out(&server.origin);
            let flight = lock(&self.flights).remove(&server.origin);
            if let Some(flight) = flight { flight.cancelled.store(true, Ordering::Release); }
            let (grant, load_error) = lut! { self.store.get(server.grant_key()).await;
                Ok(Some(bytes)) => OidcGrant::from_record(&bytes).map_or_else(|| (None, Some(OidcError::InvalidGrantRecord { host: server.host.clone() })), |g| (Some(g), None));
                Ok(None) => (None, None);
                Err(error) => (None, Some(store_error(server, error)));
            };
            let delete_error = self.forget(server).await.err();
            build! { ForgottenGrant { revocation: grant.map(|grant| PendingRevocation { server: server.clone(), grant }), load_error, delete_error } }
        }
        pub async fn revoke(&self, pending: PendingRevocation) -> RevokeOutcome => "Best-effort `POST /oauth/revoke` of a forgotten grant." { self.revoke_at(pending, "/oauth/revoke").await }
        async fn revoke_at(&self, pending: PendingRevocation, route: &str) -> RevokeOutcome {
            let Ok(request) = form_post(&pending.server, route, &[("refresh_token", pending.grant.refresh_token.expose())]) else {
                return RevokeOutcome::Failed(NetworkCause::Transport(TransportError::Other { message: "server URL has no revoke endpoint".into() }));
            };
            lut! { self.transport.send(request).await;
                Ok(r) if r.status == 200 => RevokeOutcome::Revoked;
                Ok(r) => RevokeOutcome::Failed(NetworkCause::Status(r.status));
                Err(e) => RevokeOutcome::Failed(NetworkCause::Transport(e));
            }
        }
        pub async fn sign_out(&self, server: &OidcServer) -> SignOutReport => "[`OidcCredentials::forget_grant`], then [`OidcCredentials::revoke`]." {
            let f = self.forget_grant(server).await;
            let revocation = match f.revocation { Some(p) => Some(self.revoke(p).await), None => None };
            SignOutReport { revocation, load_error: f.load_error, delete_error: f.delete_error }
        }
        pub async fn is_accepted(&self, server: &OidcServer, token: &SecretString, presentation: SessionPresentation<'_>) -> Result<bool, OidcError> => "Whether the server accepts `token`: `GET /v1/me` answers 200.\n# Errors\n[`OidcError::Network`] or [`OidcError::SessionRejected`]." {
            if !is_header_safe_token(token.expose()) { return Err(OidcError::SessionRejected { host: server.host.clone() }); }
            let credential = lut! { presentation;
                SessionPresentation::Cookie(name) => HttpHeader::new("Cookie", format!("{name}={}", token.expose()));
                SessionPresentation::Bearer => HttpHeader::new("Authorization", format!("Bearer {}", token.expose()));
            };
            let request = build! { HttpRequest { method: "GET".into(), url: server.endpoint("/v1/me")?.into(), headers: vec![credential, HttpHeader::new("Accept", "application/json")], body: None } };
            lut! { self.send(server, request).await?.status; 200 => Ok(true); 401 | 403 | 300..=399 => Ok(false); status => Err(network(server, NetworkCause::Status(status))); }
        }
    }
}

#[cfg(test)]
mod tests;
