//! Operator branding parsing and logo route enforcement.

use super::super::SessionError as E;
use super::super::test_support::{Reply, RouteTransport, connected, json_str, run};
use super::{Branding, MAX_LOGO_BYTES};

const LOGO: &str = "/v1/branding/logo/main";

#[test]
fn branding_parsing_and_logo_route_enforcement() {
    let raw = r#"{"branding":{"app_name":"Acme Agents","heading":"","powered_by":false,"logos":{"main":"/v1/branding/logo/main","loading":null,"favicon":7}}}"#;
    let b = Branding::from_info(&json_str(raw)).unwrap();
    assert!(b.app_name.as_deref() == Some("Acme Agents") && b.heading.as_deref() == Some(""));
    assert!(b.logo_main.as_deref() == Some(LOGO) && b.logo_loading.is_none());
    assert!(b.logo_favicon.is_none() && !b.powered_by);
    let none_cases = [
        "{}",
        r#"{"branding":{"app_name":"  ","powered_by":true,"logos":{"main":"https://example.com/x.png"}}}"#,
    ];
    for s in none_cases {
        assert_eq!(Branding::from_info(&json_str(s)), None);
    }
    let h = Branding::from_info(&json_str(r#"{"branding":{"heading":"Ship it"}}"#)).unwrap();
    assert!(h.powered_by && h.app_name.is_none());
    let png = |body| Reply::Typed {
        status: 200,
        content_type: "image/png".into(),
        body,
    };
    let c = connected(RouteTransport::local());
    let replies = vec![
        png(vec![0x89, b'P', b'N', b'G']),
        png(vec![0; MAX_LOGO_BYTES + 1]),
    ];
    c.transport().enqueue("GET", LOGO, replies);
    let logo = |p| run(c.branding_logo(p));
    assert_eq!(logo(LOGO).unwrap(), [0x89, b'P', b'N', b'G']);
    for p in [
        "/v1/sessions",
        "/v1/branding/logo/",
        "/v1/branding/logo/../me",
    ] {
        assert!(matches!(logo(p), Err(E::InvalidIdentifier { .. })));
    }
    assert!(matches!(logo(LOGO), Err(E::MalformedResponse { .. })));
}
