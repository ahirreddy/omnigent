//! Operator branding parsing and logo route enforcement.

use super::{Branding, MAX_LOGO_BYTES};
use crate::client::test_support::prelude::*;
use SessionError as E;
const LOGO: &str = "/v1/branding/logo/main";

#[test]
fn branding_parsing_and_logo_route_enforcement() {
    let b = Branding::from_info(&json_str(r#"{"branding":{"app_name":"Acme Agents","heading":"","powered_by":false,"logos":{"main":"/v1/branding/logo/main","loading":null,"favicon":7}}}"#)).unwrap();
    let h = Branding::from_info(&json!({"branding": {"heading": "Ship it"}})).unwrap();
    let png = |body| Reply::Typed {
        status: 200,
        content_type: "image/png".into(),
        body,
    };
    let c = core_local();
    c.transport().enqueue(
        "GET",
        LOGO,
        vec![png(b"\x89PNG".to_vec()), png(vec![0; MAX_LOGO_BYTES + 1])],
    );
    let logo = |p| run(c.branding_logo(p));
    let ok = logo(LOGO).unwrap();
    for p in [
        "/v1/sessions",
        "/v1/branding/logo/",
        "/v1/branding/logo/../me",
    ] {
        chk! { logo(p) => Err(E::InvalidIdentifier { .. }); }
    }
    asserts! { !b.powered_by && b.logo_loading.is_none() && b.logo_favicon.is_none(); h.powered_by && h.app_name.is_none(); }
    chk! { logo(LOGO) => Err(E::MalformedResponse { .. }); }
    eqs! {
        (b.app_name.as_deref(), b.heading.as_deref(), b.logo_main.as_deref(), ok.as_slice()) => (Some("Acme Agents"), Some(""), Some(LOGO), b"\x89PNG".as_slice());
        (Branding::from_info(&json!({})), Branding::from_info(&json_str(r#"{"branding":{"app_name":"  ","powered_by":true,"logos":{"main":"https://example.com/x.png"}}}"#))) => (None, None);
    }
}
