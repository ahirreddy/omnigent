//! Workspace session creation tests, ported from web/ios `DatabricksSessionClientTests`.

use std::cell::RefCell;
use std::future::{Future, ready};

use url::Url;

use super::DatabricksError as E;
use super::*;
use crate::auth::SecretString;
use crate::auth::databricks::config::OAuthConfiguration;
use crate::auth::databricks::issuer::OAuthIssuer;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::client::test_support::{header, run};

const NOW: u64 = 1_700_000_000_000;

type Handler = Box<dyn Fn(&HttpRequest) -> Result<HttpResponse, TransportError>>;
struct Srv(Handler, RefCell<Vec<HttpRequest>>);

impl Srv {
    fn ok(f: impl Fn(&HttpRequest) -> HttpResponse + 'static) -> Self {
        Self(Box::new(move |r| Ok(f(r))), RefCell::default())
    }
    fn fail(e: TransportError) -> Self {
        Self(Box::new(move |_| Err(e.clone())), RefCell::default())
    }
}
impl HttpTransport for Srv {
    fn send(&self, req: HttpRequest) -> impl Future<Output = Result<HttpResponse, TransportError>> {
        let res = (self.0)(&req);
        self.1.borrow_mut().push(req);
        ready(res)
    }
}

fn host(label: &str) -> String {
    format!("{label}.cloud.{WORKSPACE_DOMAIN}")
}
fn ws_url(label: &str, suffix: &str) -> String {
    format!("https://{}{suffix}", host(label))
}
fn resp(status: u16, headers: &[(&str, &str)]) -> HttpResponse {
    let headers = headers
        .iter()
        .map(|(n, v)| HttpHeader::new(*n, *v))
        .collect();
    HttpResponse {
        status,
        headers,
        body: Vec::new(),
    }
}
fn redir(loc: &str) -> HttpResponse {
    resp(302, &[("Location", loc)])
}
fn cookie(domain: Option<&str>, path: &str, val: &str) -> String {
    let dom = domain.map_or_else(String::new, |d| format!("; Domain={d}"));
    format!("DBAUTH={val}; Path={path}; Secure; HttpOnly; SameSite=Lax; Max-Age=3600{dom}")
}
fn ok_ck(domain: Option<&str>) -> HttpResponse {
    resp(
        200,
        &[("Set-Cookie", &cookie(domain, "/", "synthetic-session"))],
    )
}
fn on_create(loc: &'static str, then: impl Fn(&HttpRequest) -> HttpResponse + 'static) -> Srv {
    Srv::ok(move |r| {
        if url_of(r).path() == "/auth/session/create" {
            redir(loc)
        } else {
            then(r)
        }
    })
}
fn ctx(raw: &str) -> WebContext {
    let cfg = OAuthConfiguration::new(
        "test-client",
        "https://login.databricks.com/mobile-redirect",
    )
    .unwrap();
    WebContext::new(&Url::parse(raw).unwrap(), &cfg).unwrap()
}
fn toks(issuer: Option<&str>) -> DatabricksTokens {
    DatabricksTokens {
        access_token: SecretString::new("test-access"),
        refresh_token: SecretString::new("test-refresh"),
        expires_at_ms: NOW + 3_600_000,
        issuer: issuer.map(|r| OAuthIssuer::parse(r).unwrap()),
    }
}
fn url_of(r: &HttpRequest) -> Url {
    Url::parse(&r.url).unwrap()
}
fn go(srv: &Srv, url: &str, iss: Option<&str>) -> Result<WorkspaceSession, E> {
    run(create_workspace_session(srv, &ctx(url), &toks(iss), NOW))
}

#[test]
fn session_create_exchanges_bearer_redirects_and_chooses_issuer_origin() {
    let srv = Srv::ok(|req| {
        if url_of(req).path() == "/auth/session/create" {
            assert_eq!(header(req, "Authorization"), Some("Bearer test-access"));
            let ck = cookie(None, "/", "synthetic-session");
            return resp(
                302,
                &[("Location", "/omnigent/c/abc?o=123"), ("Set-Cookie", &ck)],
            );
        }
        assert_eq!(
            (header(req, "Authorization"), header(req, "Cookie")),
            (None, Some("DBAUTH=synthetic-session"))
        );
        resp(200, &[])
    });
    let page = ws_url("workspace", "/omnigent/c/abc?o=123#message");
    let s = go(&srv, &page, None).unwrap();
    assert!(
        s.page_url.as_str() == page
            && s.cookies[0].http_only
            && s.cookies[0].expires_at_ms == Some(NOW + 3_600_000)
    );
    let shared_srv = Srv::ok(|req| {
        if url_of(req).host_str() == Some(host("workspace").as_str()) {
            return redir(&ws_url("shared", "/omnigent?o=123"));
        }
        assert_eq!(header(req, "Authorization"), None);
        ok_ck(Some(&host("shared")))
    });
    let r = go(
        &shared_srv,
        &ws_url("workspace", "/omnigent/c/abc#message"),
        Some(&ws_url("workspace", "/oidc")),
    )
    .unwrap();
    assert_eq!(
        r.page_url.as_str(),
        ws_url("shared", "/omnigent/c/abc?o=123#message")
    );
    assert_eq!(r.cookies[0].domain, format!(".{}", host("shared")));
    let iss_srv = Srv::ok(|req| {
        if url_of(req).host_str() == Some(host("issuer").as_str()) {
            redir(&ws_url("shared", "/omnigent?o=123"))
        } else {
            ok_ck(None)
        }
    });
    let sh = ws_url("shared", "/omnigent?o=123");
    for (p, want) in [
        ("/oidc", "issuer"),
        ("/oidc/accounts/test-account", "shared"),
    ] {
        iss_srv.1.borrow_mut().clear();
        go(&iss_srv, &sh, Some(&ws_url("issuer", p))).unwrap();
        assert_eq!(
            url_of(&iss_srv.1.borrow()[0]).host_str(),
            Some(host(want).as_str())
        );
    }
    let unused = Srv::ok(|_| panic!("unsent"));
    let acct = "https://accounts.cloud.databricks.com/oidc/accounts/test-account";
    assert_eq!(
        go(&unused, &ws_url("workspace", ""), Some(acct)),
        Err(E::WorkspaceRequired)
    );
}

#[test]
fn session_blocks_unsafe_redirects_cookies_and_errors() {
    let ws = ws_url("workspace", "");
    let org = ws_url("workspace", "/omnigent?o=123");
    for (raw, want) in [
        ("https://example.org/omnigent", E::UnsafeRedirect),
        ("http://workspace.{D}/omnigent", E::UnsafeRedirect),
        ("/omnigent?o=456", E::WorkspaceChanged),
    ] {
        let loc = raw.replace("{D}", WORKSPACE_DOMAIN);
        assert_eq!(
            go(&Srv::ok(move |_| redir(&loc)), &org, None),
            Err(want),
            "{raw}"
        );
    }
    let looping = Srv::ok(|_| redir("/again"));
    assert!(go(&looping, &ws, None) == Err(E::UnsafeRedirect) && looping.1.borrow().len() == 9);
    for raw in ["", "DBAUTH=x; Path=/; HttpOnly", "DBAUTH=x; Path=/; Secure"] {
        let srv = on_create("/omnigent", move |_| {
            let hdrs = [("Set-Cookie", raw)];
            resp(200, if raw.is_empty() { &[] } else { &hdrs })
        });
        assert!(matches!(
            go(&srv, &ws, None),
            Err(E::MissingCookie | E::UnsafeCookie)
        ));
    }
    let url = Url::parse(&ws_url("workspace", "/omnigent")).unwrap();
    for dom in ["example.org".to_owned(), host("sibling")] {
        let r = resp(200, &[("Set-Cookie", &cookie(Some(&dom), "/", "v"))]);
        assert_eq!(response_cookies(&r, &url, NOW), Err(E::UnsafeCookie));
    }
    let ck = response_cookies(
        &resp(200, &[("Set-Cookie", &cookie(None, "/omnigent", "v"))]),
        &url,
        NOW,
    )
    .unwrap()
    .remove(0);
    assert!(ck.applies_to(
        &Url::parse(&ws_url("workspace", "/omnigent/c/abc")).unwrap(),
        NOW
    ));
    assert!(!ck.applies_to(
        &Url::parse(&ws_url("workspace", "/omnigent-other")).unwrap(),
        NOW
    ));
    assert_eq!(
        go(&Srv::ok(|_| resp(401, &[])), &ws, None),
        Err(E::Rejected { status: 401 })
    );
    assert_eq!(
        go(&on_create("/login", |_| ok_ck(None)), &ws, None),
        Err(E::UnexpectedLanding)
    );
    let bad = DatabricksTokens {
        access_token: SecretString::new("has space"),
        ..toks(None)
    };
    assert_eq!(
        run(create_workspace_session(
            &Srv::ok(|_| panic!()),
            &ctx(&ws),
            &bad,
            NOW
        )),
        Err(E::InvalidSessionResponse)
    );
    assert_eq!(
        go(&Srv::fail(TransportError::Cancelled), &ws, None),
        Err(E::Cancelled)
    );
    assert_eq!(
        parse_http_date("Wed, 21 Oct 2015 07:28:00 GMT"),
        Some(1_445_412_480_000)
    );
    assert_eq!(parse_http_date("Thu, 01 Jan 2026 00:00:00 PST"), None);
}
