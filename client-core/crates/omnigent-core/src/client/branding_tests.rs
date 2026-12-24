//! Operator branding parsing and logo route enforcement.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected};
use super::{Branding, MAX_LOGO_BYTES};

#[test]
fn branding_parses_explicit_fields_and_ignores_defaults_or_external_logos() {
    let info = json!({"branding": {
        "app_name": "Acme Agents", "heading": "", "powered_by": false,
        "logos": {"main": "/v1/branding/logo/main", "loading": null, "favicon": 7}
    }});
    assert_eq!(
        Branding::from_info(&info),
        Some(Branding {
            app_name: Some("Acme Agents".into()),
            heading: Some(String::new()),
            logo_main: Some("/v1/branding/logo/main".into()),
            logo_loading: None,
            logo_favicon: None,
            powered_by: false,
        })
    );
    assert_eq!(Branding::from_info(&json!({})), None);
    assert_eq!(
        Branding::from_info(&json!({"branding": {"app_name": "  ", "powered_by": true,
            "logos": {"main": "https://example.com/x.png"}}})),
        None
    );
    let heading = Branding::from_info(&json!({"branding": {"heading": "Ship it"}})).unwrap();
    assert!(heading.powered_by && heading.app_name.is_none());
}

#[test]
fn logo_reads_only_from_logo_route_within_size_limit() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        "/v1/branding/logo/main",
        vec![
            Reply::Typed {
                status: 200,
                content_type: "image/png".into(),
                body: vec![0x89, b'P', b'N', b'G'],
            },
            Reply::Typed {
                status: 200,
                content_type: "image/png".into(),
                body: vec![0; MAX_LOGO_BYTES + 1],
            },
        ],
    );
    assert_eq!(
        block_on(core.branding_logo("/v1/branding/logo/main")).unwrap(),
        [0x89, b'P', b'N', b'G']
    );
    for path in [
        "/v1/sessions",
        "/v1/branding/logo/",
        "/v1/branding/logo/../me",
    ] {
        assert!(matches!(
            block_on(core.branding_logo(path)),
            Err(SessionError::InvalidIdentifier { .. })
        ));
    }
    assert!(matches!(
        block_on(core.branding_logo("/v1/branding/logo/main")),
        Err(SessionError::MalformedResponse { .. })
    ));
}
