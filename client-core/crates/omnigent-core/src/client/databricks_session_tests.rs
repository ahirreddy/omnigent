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
    let ck = cookie(domain, "/", "synthetic-session");
    resp(200, &[("Set-Cookie", &ck)])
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
    let uri = "https://login.databricks.com/mobile-redirect";
    let cfg = OAuthConfiguration::new("test-client", uri).unwrap();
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
fn session_create_exchanges_bearer_follows_shared_redirect_and_chooses_issuer_origin() {
    let srv = Srv::ok(|req| {
        if url_of(req).path() == "/auth/session/create" {
            assert_eq!(header(req, "Authorization"), Some("Bearer test-access"));
            assert_eq!(header(req, "Cookie"), None);
            let ck = cookie(None, "/", "synthetic-session");
            let hdrs = [("Location", "/omnigent/c/abc?o=123"), ("Set-Cookie", &ck)];
            return resp(302, &hdrs);
        }
        assert_eq!(header(req, "Authorization"), None);
        assert_eq!(header(req, "Cookie"), Some("DBAUTH=synthetic-session"));
        resp(200, &[])
    });
    let page = ws_url("workspace", "/omnigent/c/abc?o=123#message");
    let s = go(&srv, &page, None).unwrap();
    let ck = &s.cookies[0];
    assert!(s.page_url.as_str() == page && ck.http_only && ck.secure);
    assert_eq!(ck.expires_at_ms, Some(NOW + 3_600_000));
    let shared_srv = Srv::ok(|req| {
        if url_of(req).host_str() == Some(host("workspace").as_str()) {
            return redir(&ws_url("shared", "/omnigent?o=123"));
        }
        assert_eq!(header(req, "Authorization"), None);
        ok_ck(Some(&host("shared")))
    });
    let canon = ws_url("workspace", "/omnigent/c/abc#message");
    let r = go(&shared_srv, &canon, Some(&ws_url("workspace", "/oidc"))).unwrap();
    let want_url = ws_url("shared", "/omnigent/c/abc?o=123#message");
    assert!(r.page_url.as_str() == want_url && r.workspace_id.as_deref() == Some("123"));
    assert_eq!(r.cookies[0].domain, format!(".{}", host("shared")));
    let iss_srv = Srv::ok(|req| {
        if url_of(req).host_str() == Some(host("issuer").as_str()) {
            return redir(&ws_url("shared", "/omnigent?o=123"));
        }
        ok_ck(None)
    });
    let sh = ws_url("shared", "/omnigent?o=123");
    let iss_cases = [
        ("/oidc", "issuer"),
        ("/oidc/accounts/test-account", "shared"),
    ];
    for (p, want) in iss_cases {
        iss_srv.1.borrow_mut().clear();
        go(&iss_srv, &sh, Some(&ws_url("issuer", p))).unwrap();
        let got = url_of(&iss_srv.1.borrow()[0]);
        assert_eq!(got.host_str(), Some(host(want).as_str()));
    }
    let unused = Srv::ok(|_| panic!("no session request without workspace context"));
    let acct = "https://accounts.cloud.databricks.com/oidc/accounts/test-account";
    let res = go(&unused, &ws_url("workspace", ""), Some(acct));
    assert_eq!(res, Err(E::WorkspaceRequired));
}

#[test]
fn session_blocks_unsafe_redirects_and_validates_cookie_security_and_scope() {
    let ws = ws_url("workspace", "");
    let org = ws_url("workspace", "/omnigent?o=123");
    let bad_locs = [
        ("https://example.org/omnigent", E::UnsafeRedirect),
        ("http://workspace.{D}/omnigent", E::UnsafeRedirect),
        ("/omnigent?o=456", E::WorkspaceChanged),
        ("//user@workspace.{D}/omnigent", E::UnsafeRedirect),
    ];
    for (raw, want) in bad_locs {
        let loc = raw.replace("{D}", WORKSPACE_DOMAIN);
        let got = go(&Srv::ok(move |_| redir(&loc)), &org, None);
        assert_eq!(got, Err(want), "{raw}");
    }
    let looping = Srv::ok(|_| redir("/again"));
    assert!(go(&looping, &ws, None) == Err(E::UnsafeRedirect) && looping.1.borrow().len() == 9);
    let bad_cookies = [
        "",
        "DBAUTH=; Path=/; Secure; HttpOnly",
        "DBAUTH=expired; Path=/; Secure; HttpOnly; Max-Age=0",
        "DBAUTH=insecure; Path=/; HttpOnly",
        "DBAUTH=readable; Path=/; Secure",
    ];
    for raw in bad_cookies {
        let srv = on_create("/omnigent", move |_| {
            let hdrs = [("Set-Cookie", raw)];
            resp(200, if raw.is_empty() { &[] } else { &hdrs })
        });
        assert!(matches!(
            go(&srv, &ws, None),
            Err(E::MissingCookie | E::UnsafeCookie)
        ));
    }
    let replace = Srv::ok(|req| {
        if url_of(req).path() == "/auth/session/create" {
            let hdrs = [
                ("Location", "/omnigent"),
                ("Set-Cookie", "DBAUTH=; Path=/; Max-Age=0"),
            ];
            return resp(302, &hdrs);
        }
        ok_ck(None)
    });
    assert_eq!(go(&replace, &ws, None).unwrap().cookies.len(), 1);
    let url = Url::parse(&ws_url("workspace", "/omnigent")).unwrap();
    let bad_doms = ["example.org".to_owned(), host("sibling"), ".com".to_owned()];
    for dom in bad_doms {
        let r = resp(200, &[("Set-Cookie", &cookie(Some(&dom), "/", "v"))]);
        assert_eq!(response_cookies(&r, &url, NOW), Err(E::UnsafeCookie));
    }
    let r = resp(200, &[("Set-Cookie", &cookie(None, "/omnigent", "v"))]);
    let ck = response_cookies(&r, &url, NOW).unwrap().remove(0);
    let scopes = [
        ("workspace", "/omnigent/c/abc", true),
        ("workspace", "/omnigent-other", false),
        ("sibling", "/omnigent", false),
    ];
    for (lbl, path, ok) in scopes {
        let u = Url::parse(&ws_url(lbl, path)).unwrap();
        assert_eq!(ck.applies_to(&u, NOW), ok);
    }
}

#[test]
fn session_errors_landing_transport_tokens_and_http_dates() {
    let ws = ws_url("workspace", "");
    for status in [401, 500] {
        let srv = Srv::ok(move |_| resp(status, &[]));
        assert_eq!(go(&srv, &ws, None), Err(E::Rejected { status }));
    }
    let login = go(&on_create("/login", |_| ok_ck(None)), &ws, None);
    assert_eq!(login, Err(E::UnexpectedLanding));
    let bad = DatabricksTokens {
        access_token: SecretString::new("has space"),
        ..toks(None)
    };
    let unsent = Srv::ok(|_| panic!("unsent"));
    let res = run(create_workspace_session(&unsent, &ctx(&ws), &bad, NOW));
    assert_eq!(res, Err(E::InvalidSessionResponse));
    let offline = TransportError::Offline {
        message: "down".into(),
    };
    let res = go(&Srv::fail(offline.clone()), &ws, None);
    assert_eq!(res, Err(E::NetworkUnavailable(offline)));
    let cancelled = go(&Srv::fail(TransportError::Cancelled), &ws, None);
    assert_eq!(cancelled, Err(E::Cancelled));
    let parsed = parse_http_date("Wed, 21 Oct 2015 07:28:00 GMT");
    assert_eq!(parsed, Some(1_445_412_480_000));
    let bad_dates = [
        "Thu, 01 Jan 1969 00:00:00 GMT",
        "Thu, 01 Feb 10000 00:00:00 GMT",
        "Thu, 01 Jan 2026 00:00:00 PST",
        "not a date",
    ];
    for raw in bad_dates {
        assert_eq!(parse_http_date(raw), None, "{raw}");
    }
}
