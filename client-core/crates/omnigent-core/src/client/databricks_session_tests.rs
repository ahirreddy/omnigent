//! Workspace session creation tests, ported from web/ios `DatabricksSessionClientTests`.

use std::cell::RefCell;
use std::future::{Future, ready};

use futures::executor::block_on;
use url::Url;

use super::*;
use crate::auth::SecretString;
use crate::auth::databricks::config::OAuthConfiguration;
use crate::auth::databricks::issuer::OAuthIssuer;
use crate::auth::testing::WORKSPACE_DOMAIN;

const NOW: u64 = 1_700_000_000_000;

fn host(label: &str) -> String {
    format!("{label}.cloud.{WORKSPACE_DOMAIN}")
}

fn workspace() -> String {
    format!("https://{}", host("workspace"))
}

fn shared() -> String {
    format!("https://{}", host("shared"))
}

type Handler = Box<dyn Fn(&HttpRequest) -> HttpResponse>;

struct Server {
    handler: Handler,
    requests: RefCell<Vec<HttpRequest>>,
}

impl Server {
    fn new(handler: impl Fn(&HttpRequest) -> HttpResponse + 'static) -> Self {
        Self {
            handler: Box::new(handler),
            requests: RefCell::new(Vec::new()),
        }
    }
}

impl HttpTransport for Server {
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        let response = (self.handler)(&request);
        self.requests.borrow_mut().push(request);
        ready(Ok(response))
    }
}

struct Failing(TransportError);

impl HttpTransport for Failing {
    fn send(&self, _: HttpRequest) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        ready(Err(self.0.clone()))
    }
}

fn response(status: u16, headers: &[(&str, &str)]) -> HttpResponse {
    HttpResponse {
        status,
        headers: headers
            .iter()
            .map(|(name, value)| HttpHeader::new(*name, *value))
            .collect(),
        body: Vec::new(),
    }
}

fn session_cookie(domain: Option<&str>, path: &str, value: &str) -> String {
    let mut header =
        format!("DBAUTH={value}; Path={path}; Secure; HttpOnly; SameSite=Lax; Max-Age=3600");
    if let Some(domain) = domain {
        header.push_str("; Domain=");
        header.push_str(domain);
    }
    header
}

fn default_cookie() -> String {
    session_cookie(None, "/", "synthetic-session")
}

fn context(raw: &str) -> WebContext {
    let config = OAuthConfiguration::new(
        "test-client",
        "https://login.databricks.com/mobile-redirect",
    )
    .unwrap();
    WebContext::new(&Url::parse(raw).unwrap(), &config).unwrap()
}

fn tokens(issuer: Option<&str>) -> DatabricksTokens {
    DatabricksTokens {
        access_token: SecretString::new("test-access"),
        refresh_token: SecretString::new("test-refresh"),
        expires_at_ms: NOW + 3_600_000,
        issuer: issuer.map(|raw| OAuthIssuer::parse(raw).unwrap()),
    }
}

fn url_of(request: &HttpRequest) -> Url {
    Url::parse(&request.url).unwrap()
}

fn header<'a>(request: &'a HttpRequest, name: &str) -> Option<&'a str> {
    request
        .headers
        .iter()
        .find(|header| header.name.eq_ignore_ascii_case(name))
        .map(|header| header.value.as_str())
}

fn create(
    server: &Server,
    context: &WebContext,
    tokens: &DatabricksTokens,
) -> Result<WorkspaceSession, DatabricksError> {
    block_on(create_workspace_session(server, context, tokens, NOW))
}

#[test]
fn session_create_exchanges_bearer_for_cookie_and_follows_shared_redirect() {
    let server = Server::new(|request| {
        let url = url_of(request);
        if url.path() == "/auth/session/create" {
            assert_eq!(header(request, "Authorization"), Some("Bearer test-access"));
            assert_eq!(header(request, "Cookie"), None);
            return response(
                302,
                &[
                    ("Location", "/omnigent/c/abc?o=123"),
                    ("Set-Cookie", &default_cookie()),
                ],
            );
        }
        assert_eq!(header(request, "Authorization"), None);
        assert_eq!(header(request, "Cookie"), Some("DBAUTH=synthetic-session"));
        response(200, &[])
    });
    let ctx = context(&format!("{}/omnigent/c/abc?o=123#message", workspace()));
    let session = create(&server, &ctx, &tokens(None)).unwrap();
    assert_eq!(&session.page_url, ctx.page_url());
    assert!(session.cookies[0].http_only && session.cookies[0].secure);
    assert_eq!(session.cookies[0].expires_at_ms, Some(NOW + 3_600_000));

    // Canonical workspace redirecting to shared host preserves path, org query, and fragment.
    let shared_server = Server::new(|request| {
        if url_of(request).host_str() == Some(host("workspace").as_str()) {
            return response(
                302,
                &[("Location", &format!("{}/omnigent?o=123", shared()))],
            );
        }
        assert_eq!(header(request, "Authorization"), None);
        response(
            200,
            &[(
                "Set-Cookie",
                &session_cookie(Some(host("shared").as_str()), "/", "synthetic-session"),
            )],
        )
    });
    let canonical = context(&format!("{}/omnigent/c/abc#message", workspace()));
    let redirected = create(
        &shared_server,
        &canonical,
        &tokens(Some(&format!("{}/oidc", workspace()))),
    )
    .unwrap();
    assert_eq!(
        redirected.page_url.as_str(),
        format!("{}/omnigent/c/abc?o=123#message", shared())
    );
    assert_eq!(redirected.workspace_id.as_deref(), Some("123"));
    assert_eq!(redirected.cookies[0].domain, format!(".{}", host("shared")));
}

#[test]
fn session_issuer_origin_choice_and_workspace_requirement() {
    let server = Server::new(|request| {
        if url_of(request).host_str() == Some(host("issuer").as_str()) {
            return response(
                302,
                &[("Location", &format!("{}/omnigent?o=123", shared()))],
            );
        }
        response(200, &[("Set-Cookie", &default_cookie())])
    });
    let ctx = context(&format!("{}/omnigent?o=123", shared()));
    create(
        &server,
        &ctx,
        &tokens(Some(&format!("https://{}/oidc", host("issuer")))),
    )
    .unwrap();
    assert_eq!(
        url_of(&server.requests.borrow()[0]).host_str(),
        Some(host("issuer").as_str())
    );
    server.requests.borrow_mut().clear();
    create(
        &server,
        &ctx,
        &tokens(Some(&format!(
            "https://{}/oidc/accounts/test-account",
            host("issuer")
        ))),
    )
    .unwrap();
    assert_eq!(
        url_of(&server.requests.borrow()[0]).host_str(),
        Some(host("shared").as_str())
    );

    let unused = Server::new(|_| panic!("no session request without workspace context"));
    assert_eq!(
        create(
            &unused,
            &context(&workspace()),
            &tokens(Some(
                "https://accounts.cloud.databricks.com/oidc/accounts/test-account"
            )),
        ),
        Err(DatabricksError::WorkspaceRequired)
    );
}

#[test]
fn session_blocks_unsafe_redirects_workspace_changes_and_loops() {
    for (location, expected) in [
        (
            "https://example.org/omnigent".to_owned(),
            DatabricksError::UnsafeRedirect,
        ),
        (
            format!("http://workspace.{WORKSPACE_DOMAIN}/omnigent"),
            DatabricksError::UnsafeRedirect,
        ),
        (
            "/omnigent?o=456".to_owned(),
            DatabricksError::WorkspaceChanged,
        ),
        (
            format!("//user@workspace.{WORKSPACE_DOMAIN}/omnigent"),
            DatabricksError::UnsafeRedirect,
        ),
    ] {
        let reply = location.clone();
        let server = Server::new(move |_| response(302, &[("Location", reply.as_str())]));
        assert_eq!(
            create(
                &server,
                &context(&format!("{}/omnigent?o=123", workspace())),
                &tokens(None)
            ),
            Err(expected),
            "{location}"
        );
    }
    let looping = Server::new(|_| response(302, &[("Location", "/again")]));
    assert_eq!(
        create(&looping, &context(&workspace()), &tokens(None)),
        Err(DatabricksError::UnsafeRedirect)
    );
    assert_eq!(looping.requests.borrow().len(), 9);
}

#[test]
fn session_cookie_security_deletion_and_scope_matching() {
    for cookie in [
        None,
        Some("DBAUTH=; Path=/; Secure; HttpOnly"),
        Some("DBAUTH=expired; Path=/; Secure; HttpOnly; Max-Age=0"),
        Some("DBAUTH=insecure; Path=/; HttpOnly"),
        Some("DBAUTH=readable; Path=/; Secure"),
    ] {
        let server = Server::new(move |request| {
            if url_of(request).path() == "/auth/session/create" {
                return response(302, &[("Location", "/omnigent")]);
            }
            cookie.map_or_else(
                || response(200, &[]),
                |cookie| response(200, &[("Set-Cookie", cookie)]),
            )
        });
        assert!(matches!(
            create(&server, &context(&workspace()), &tokens(None)),
            Err(DatabricksError::MissingCookie | DatabricksError::UnsafeCookie)
        ));
    }

    // Expired deletion cookie before fresh cookie leaves only the fresh one.
    let replace = Server::new(|request| {
        if url_of(request).path() == "/auth/session/create" {
            return response(
                302,
                &[
                    ("Location", "/omnigent"),
                    ("Set-Cookie", "DBAUTH=; Path=/; Max-Age=0"),
                ],
            );
        }
        response(200, &[("Set-Cookie", &default_cookie())])
    });
    let session = create(&replace, &context(&workspace()), &tokens(None)).unwrap();
    assert_eq!(session.cookies.len(), 1);

    // Reject domain widening and check path/host matching.
    let url = Url::parse(&format!("{}/omnigent", workspace())).unwrap();
    for domain in ["example.org".to_owned(), host("sibling"), ".com".to_owned()] {
        let reply = response(
            200,
            &[("Set-Cookie", &session_cookie(Some(&domain), "/", "v"))],
        );
        assert_eq!(
            response_cookies(&reply, &url, NOW),
            Err(DatabricksError::UnsafeCookie)
        );
    }
    let reply = response(
        200,
        &[("Set-Cookie", &session_cookie(None, "/omnigent", "v"))],
    );
    let cookie = response_cookies(&reply, &url, NOW).unwrap().remove(0);
    assert!(cookie.applies_to(
        &Url::parse(&format!("{}/omnigent/c/abc", workspace())).unwrap(),
        NOW
    ));
    assert!(!cookie.applies_to(
        &Url::parse(&format!("{}/omnigent-other", workspace())).unwrap(),
        NOW
    ));
    assert!(!cookie.applies_to(
        &Url::parse(&format!("https://{}/omnigent", host("sibling"))).unwrap(),
        NOW
    ));
}

#[test]
fn session_errors_landing_transport_tokens_and_http_dates() {
    for status in [401, 500] {
        let server = Server::new(move |_| response(status, &[]));
        assert_eq!(
            create(&server, &context(&workspace()), &tokens(None)),
            Err(DatabricksError::Rejected { status })
        );
    }
    let login = Server::new(|request| {
        if url_of(request).path() == "/auth/session/create" {
            return response(302, &[("Location", "/login")]);
        }
        response(200, &[("Set-Cookie", &default_cookie())])
    });
    assert_eq!(
        create(&login, &context(&workspace()), &tokens(None)),
        Err(DatabricksError::UnexpectedLanding)
    );

    let mut bad = tokens(None);
    bad.access_token = SecretString::new("has space");
    assert_eq!(
        create(
            &Server::new(|_| panic!("unsent")),
            &context(&workspace()),
            &bad
        ),
        Err(DatabricksError::InvalidSessionResponse)
    );

    let offline = TransportError::Offline {
        message: "down".into(),
    };
    assert_eq!(
        block_on(create_workspace_session(
            &Failing(offline.clone()),
            &context(&workspace()),
            &tokens(None),
            NOW
        )),
        Err(DatabricksError::NetworkUnavailable(offline))
    );
    assert_eq!(
        block_on(create_workspace_session(
            &Failing(TransportError::Cancelled),
            &context(&workspace()),
            &tokens(None),
            NOW
        )),
        Err(DatabricksError::Cancelled)
    );

    assert_eq!(
        parse_http_date("Wed, 21 Oct 2015 07:28:00 GMT"),
        Some(1_445_412_480_000)
    );
    for invalid in [
        "Thu, 01 Jan 1969 00:00:00 GMT",
        "Thu, 01 Feb 10000 00:00:00 GMT",
        "Thu, 01 Jan 2026 00:00:00 PST",
        "not a date",
    ] {
        assert_eq!(parse_http_date(invalid), None, "{invalid}");
    }
}
