//! Server discovery through [`ClientCore::discover_server`].

use super::test_support::prelude::*;
use super::*;
use crate::AuthMode;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use std::cell::RefCell;
use std::future::{Future, ready};
struct Fake(
    Result<HttpResponse, TransportError>,
    RefCell<Vec<HttpRequest>>,
);
impl Fake {
    fn ok(status: u16, ct: &str, body: &[u8]) -> Self {
        Self(
            Ok(HttpResponse {
                status,
                headers: vec![HttpHeader::new("CONTENT-TYPE", ct)],
                body: body.to_vec(),
            }),
            RefCell::new(Vec::new()),
        )
    }
}
impl HttpTransport for Fake {
    fn send(&self, req: HttpRequest) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        self.1.borrow_mut().push(req);
        ready(self.0.clone())
    }
}
const REL: CoreConfig = CoreConfig {
    allows_insecure_http: false,
};
fn fx(name: &str) -> Vec<u8> {
    fixture_text(&format!("manifest/{name}")).into_bytes()
}
fn disc(
    t: Fake,
    cfg: CoreConfig,
    url: &str,
) -> (Result<ServerDiscovery, CoreError>, Vec<HttpRequest>) {
    let c = ClientCore::new(t, cfg);
    (run(c.discover_server(url)), c.transport.1.take())
}
fn rel(status: u16, ct: &str, body: &[u8], url: &str) -> Result<ServerDiscovery, CoreError> {
    disc(Fake::ok(status, ct, body), REL, url).0
}

#[test]
fn fetches_manifests_falls_back_and_maps_errors() {
    let (u, json, html) = (
        "https://h.example.com",
        "application/json",
        "text/html; charset=utf-8",
    );
    let (outcome, calls) = disc(
        Fake::ok(200, "application/json; charset=utf-8", &fx("oidc.json")),
        DEBUG,
        "localhost:6767/omnigent/?o=1#chat",
    );
    let oidc = outcome.unwrap();
    let acc = rel(200, json, &fx("accounts.json"), "omnigent.example.com").unwrap();
    let unk = rel(200, json, &fx("unknown-mode.json"), u).unwrap();
    let off = TransportError::Offline {
        message: "no route".into(),
    };
    let (bad_u, bad_calls) = disc(Fake::ok(200, json, b"{}"), REL, "http://example.com");
    asserts! {
        acc.base_url == "https://omnigent.example.com" && acc.auth_mode == Some(AuthMode::Accounts);
        rel(404, json, br#"{"detail":"x"}"#, "https://h.example.com/").unwrap().auth_mode.is_none();
        rel(200, html, br#"{"manifest_version":1}"#, u).unwrap().auth_mode.is_none();
        bad_calls.is_empty();
    }
    chk! {
        unk.auth_mode => Some(AuthMode::Unknown { value }) if value == "saml";
        rel(500, "text/plain", b"down", u) => Err(CoreError::HttpStatus { status: 500, body }) if body == "down";
        rel(200, json, br#"{"manifest_version":"1"}"#, u) => Err(CoreError::Decode { .. });
        bad_u => Err(CoreError::InvalidUrl { .. });
    }
    eqs! {
        (calls[0].url.as_str(), oidc.auth_mode, oidc.native_redirect_uris.len()) => ("http://localhost:6767/.well-known/omnigent.json", Some(AuthMode::Oidc), 2);
        disc(Fake(Err(off.clone()), RefCell::new(Vec::new())), REL, u).0 => Err(CoreError::Transport(off));
    }
}
