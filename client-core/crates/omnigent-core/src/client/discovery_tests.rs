//! Server discovery through [`ClientCore::discover_server`].

use std::cell::RefCell;
use std::future::{Future, ready};

use futures::executor::block_on;

use super::*;
use crate::AuthMode;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};

struct FakeTransport {
    reply: Result<HttpResponse, TransportError>,
    requests: RefCell<Vec<HttpRequest>>,
}

impl FakeTransport {
    fn responding(status: u16, content_type: &str, body: &[u8]) -> Self {
        Self {
            reply: Ok(HttpResponse {
                status,
                headers: vec![HttpHeader::new("CONTENT-TYPE", content_type)],
                body: body.to_vec(),
            }),
            requests: RefCell::new(Vec::new()),
        }
    }
}

impl HttpTransport for FakeTransport {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        self.requests.borrow_mut().push(request);
        ready(self.reply.clone())
    }
}

const DEBUG: CoreConfig = CoreConfig {
    allows_insecure_http: true,
};
const RELEASE: CoreConfig = CoreConfig {
    allows_insecure_http: false,
};

fn fixture(name: &str) -> Vec<u8> {
    let path = format!(
        "{}/../../fixtures/manifest/{name}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&path).unwrap_or_else(|error| panic!("reading {path}: {error}"))
}

fn discover(
    transport: FakeTransport,
    config: CoreConfig,
    url: &str,
) -> (Result<ServerDiscovery, CoreError>, Vec<HttpRequest>) {
    let core = ClientCore::new(transport, config);
    let result = block_on(core.discover_server(url));
    (result, core.transport.requests.take())
}

fn release_discover(
    status: u16,
    content_type: &str,
    body: &[u8],
    url: &str,
) -> Result<ServerDiscovery, CoreError> {
    discover(
        FakeTransport::responding(status, content_type, body),
        RELEASE,
        url,
    )
    .0
}

#[test]
fn fetches_manifest_at_origin_and_maps_auth_modes() {
    let (result, requests) = discover(
        FakeTransport::responding(
            200,
            "application/json; charset=utf-8",
            &fixture("oidc.json"),
        ),
        DEBUG,
        "localhost:6767/omnigent/?o=1#chat",
    );
    assert_eq!(
        requests,
        [HttpRequest {
            method: "GET".into(),
            url: "http://localhost:6767/.well-known/omnigent.json".into(),
            headers: vec![HttpHeader::new("Accept", "application/json")],
            body: None,
        }]
    );
    let oidc = result.unwrap();
    assert_eq!(oidc.base_url, "http://localhost:6767/omnigent/?o=1#chat");
    assert_eq!(
        (oidc.server_name.as_deref(), oidc.server_version.as_deref()),
        (Some("Omnigent Dev"), Some("0.18.0"))
    );
    assert_eq!(oidc.auth_mode, Some(AuthMode::Oidc));
    assert_eq!(
        oidc.native_redirect_uris,
        [
            "ai.omnigent.android:/oauth/callback",
            "ai.omnigent.ios:/oauth/callback"
        ]
    );

    let accounts = release_discover(
        200,
        "application/json",
        &fixture("accounts.json"),
        "omnigent.example.com",
    )
    .unwrap();
    assert_eq!(accounts.base_url, "https://omnigent.example.com");
    assert_eq!(accounts.auth_mode, Some(AuthMode::Accounts));
    assert_eq!(accounts.min_client_version.as_deref(), Some("0.9.0"));
    assert_eq!(accounts.native_redirect_uris, Vec::<String>::new());

    let unknown = release_discover(
        200,
        "application/json",
        &fixture("unknown-mode.json"),
        "https://h.example.com",
    )
    .unwrap();
    assert_eq!(
        unknown.auth_mode,
        Some(AuthMode::Unknown {
            value: "saml".into()
        })
    );
}

#[test]
fn falls_back_to_baseline_and_maps_errors() {
    let not_found = release_discover(
        404,
        "application/json",
        br#"{"detail":"x"}"#,
        "https://h.example.com/",
    )
    .unwrap();
    assert!(not_found.base_url == "https://h.example.com" && not_found.auth_mode.is_none());
    let html = release_discover(
        200,
        "text/html; charset=utf-8",
        br#"{"manifest_version":1}"#,
        "https://h.example.com",
    )
    .unwrap();
    assert!(html.auth_mode.is_none() && html.server_version.is_none());

    assert_eq!(
        release_discover(500, "text/plain", b"down", "https://h.example.com").unwrap_err(),
        CoreError::HttpStatus {
            status: 500,
            body: "down".into()
        }
    );
    for (ct, body) in [
        (
            "application/json",
            br#"{"manifest_version":"1"}"#.as_slice(),
        ),
        ("text/plain", br#"{"manifest_version":1}"#.as_slice()),
    ] {
        assert!(matches!(
            release_discover(200, ct, body, "https://h.example.com"),
            Err(CoreError::Decode { .. })
        ));
    }
    let offline = TransportError::Offline {
        message: "no route".into(),
    };
    let transport = FakeTransport {
        reply: Err(offline.clone()),
        requests: RefCell::new(Vec::new()),
    };
    assert_eq!(
        discover(transport, RELEASE, "https://h.example.com")
            .0
            .unwrap_err(),
        CoreError::Transport(offline)
    );

    let (result, requests) = discover(
        FakeTransport::responding(200, "application/json", b"{}"),
        RELEASE,
        "http://example.com",
    );
    assert!(matches!(result, Err(CoreError::InvalidUrl { .. })) && requests.is_empty());
}
