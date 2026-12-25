//! Server discovery through [`ClientCore::discover_server`].

use std::cell::RefCell;
use std::future::{Future, ready};

use super::test_support::{DEBUG, fixture_text, run};
use super::*;
use crate::AuthMode;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};

struct Fake(
    Result<HttpResponse, TransportError>,
    RefCell<Vec<HttpRequest>>,
);

impl Fake {
    fn ok(status: u16, ct: &str, body: &[u8]) -> Self {
        let headers = vec![HttpHeader::new("CONTENT-TYPE", ct)];
        let r = HttpResponse {
            status,
            headers,
            body: body.to_vec(),
        };
        Self(Ok(r), RefCell::new(Vec::new()))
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
    let f = Fake::ok(200, "application/json; charset=utf-8", &fx("oidc.json"));
    let (outcome, calls) = disc(f, DEBUG, "localhost:6767/omnigent/?o=1#chat");
    assert_eq!(
        calls[0].url,
        "http://localhost:6767/.well-known/omnigent.json"
    );
    let oidc = outcome.unwrap();
    assert_eq!(oidc.auth_mode, Some(AuthMode::Oidc));
    assert_eq!(oidc.native_redirect_uris.len(), 2);
    let acc = rel(
        200,
        "application/json",
        &fx("accounts.json"),
        "omnigent.example.com",
    )
    .unwrap();
    assert!(
        acc.base_url == "https://omnigent.example.com" && acc.auth_mode == Some(AuthMode::Accounts)
    );
    let unk = rel(
        200,
        "application/json",
        &fx("unknown-mode.json"),
        "https://h.example.com",
    )
    .unwrap();
    assert!(matches!(unk.auth_mode, Some(AuthMode::Unknown { value }) if value == "saml"));

    let u = "https://h.example.com";
    let (json, html) = ("application/json", "text/html; charset=utf-8");
    assert!(
        rel(404, json, br#"{"detail":"x"}"#, "https://h.example.com/")
            .unwrap()
            .auth_mode
            .is_none()
    );
    assert!(
        rel(200, html, br#"{"manifest_version":1}"#, u)
            .unwrap()
            .auth_mode
            .is_none()
    );
    let e500 = rel(500, "text/plain", b"down", u).unwrap_err();
    assert!(matches!(e500, CoreError::HttpStatus { status: 500, body } if body == "down"));
    assert!(matches!(
        rel(200, json, br#"{"manifest_version":"1"}"#, u),
        Err(CoreError::Decode { .. })
    ));
    let off = TransportError::Offline {
        message: "no route".into(),
    };
    let got = disc(Fake(Err(off.clone()), RefCell::new(Vec::new())), REL, u).0;
    assert_eq!(got, Err(CoreError::Transport(off)));
    let (bad_u, calls) = disc(Fake::ok(200, json, b"{}"), REL, "http://example.com");
    assert!(matches!(bad_u, Err(CoreError::InvalidUrl { .. })) && calls.is_empty());
}
