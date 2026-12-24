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
        Self(
            Ok(HttpResponse {
                status,
                headers,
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

const RELEASE: CoreConfig = CoreConfig {
    allows_insecure_http: false,
};

fn fixture(name: &str) -> Vec<u8> {
    fixture_text(&format!("manifest/{name}")).into_bytes()
}

fn discover(
    t: Fake,
    cfg: CoreConfig,
    url: &str,
) -> (Result<ServerDiscovery, CoreError>, Vec<HttpRequest>) {
    let c = ClientCore::new(t, cfg);
    let r = run(c.discover_server(url));
    (r, c.transport.1.take())
}

fn rel(status: u16, ct: &str, body: &[u8], url: &str) -> Result<ServerDiscovery, CoreError> {
    discover(Fake::ok(status, ct, body), RELEASE, url).0
}

fn json_rel(name: &str, url: &str) -> ServerDiscovery {
    rel(200, "application/json", &fixture(name), url).unwrap()
}

#[test]
fn fetches_manifest_at_origin_and_maps_auth_modes() {
    let f = Fake::ok(
        200,
        "application/json; charset=utf-8",
        &fixture("oidc.json"),
    );
    let (outcome, reqs) = discover(f, DEBUG, "localhost:6767/omnigent/?o=1#chat");
    assert_eq!(reqs.len(), 1);
    let r = &reqs[0];
    assert!(r.method == "GET" && r.url == "http://localhost:6767/.well-known/omnigent.json");
    assert!(r.headers == [HttpHeader::new("Accept", "application/json")] && r.body.is_none());
    let oidc = outcome.unwrap();
    assert_eq!(oidc.base_url, "http://localhost:6767/omnigent/?o=1#chat");
    assert_eq!(oidc.auth_mode, Some(AuthMode::Oidc));
    assert_eq!(oidc.server_name.as_deref(), Some("Omnigent Dev"));
    assert_eq!(oidc.server_version.as_deref(), Some("0.18.0"));
    let redirs = "ai.omnigent.android:/oauth/callback,ai.omnigent.ios:/oauth/callback";
    assert_eq!(oidc.native_redirect_uris.join(","), redirs);

    let acc = json_rel("accounts.json", "omnigent.example.com");
    assert_eq!(acc.base_url, "https://omnigent.example.com");
    assert_eq!(acc.auth_mode, Some(AuthMode::Accounts));
    assert_eq!(acc.min_client_version.as_deref(), Some("0.9.0"));
    assert_eq!(acc.native_redirect_uris, Vec::<String>::new());

    let unk = json_rel("unknown-mode.json", "https://h.example.com");
    assert!(matches!(unk.auth_mode, Some(AuthMode::Unknown { value }) if value == "saml"));
}

#[test]
fn falls_back_to_baseline_and_maps_errors() {
    let url = "https://h.example.com";
    let (json, html_ct) = ("application/json", "text/html; charset=utf-8");
    let nf = rel(404, json, br#"{"detail":"x"}"#, "https://h.example.com/").unwrap();
    assert!(nf.base_url == url && nf.auth_mode.is_none());
    let html = rel(200, html_ct, br#"{"manifest_version":1}"#, url).unwrap();
    assert!(html.auth_mode.is_none() && html.server_version.is_none());
    let s500 = rel(500, "text/plain", b"down", url).unwrap_err();
    assert!(matches!(s500, CoreError::HttpStatus { status: 500, body } if body == "down"));
    let b1 = rel(200, json, br#"{"manifest_version":"1"}"#, url);
    let b2 = rel(200, "text/plain", br#"{"manifest_version":1}"#, url);
    assert!(
        matches!(b1, Err(CoreError::Decode { .. })) && matches!(b2, Err(CoreError::Decode { .. }))
    );
    let off = TransportError::Offline {
        message: "no route".into(),
    };
    let t = Fake(Err(off.clone()), RefCell::new(Vec::new()));
    let got = discover(t, RELEASE, url).0.unwrap_err();
    assert_eq!(got, CoreError::Transport(off));
    let (outcome, reqs) = discover(Fake::ok(200, json, b"{}"), RELEASE, "http://example.com");
    assert!(matches!(outcome, Err(CoreError::InvalidUrl { .. })));
    assert_eq!(reqs, []);
}
