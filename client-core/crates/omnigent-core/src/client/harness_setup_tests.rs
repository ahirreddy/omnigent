//! Harness setup over REST: catalog, installs, credentials, device login, refresh, and startup.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError::{
    DeliveryUncertain, Forbidden, InvalidInput, MalformedResponse, Rejected,
};
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, path_of, run};
use crate::harness_accounts::{LoginStartOutcome, LoginState, StartupRead};
use crate::harness_setup::CredentialInput;
use crate::harness_setup::HarnessAvailability::{BinaryMissing, NeedsAuth, Ready};

const HOSTS: &str = r#"{"hosts":[{"host_id":"off","name":"Old","status":"offline","configured_harnesses":null},{"host_id":"h1","name":"Mac","status":"online","configured_harnesses":{"codex-native":"binary-missing"}}]}"#;
const BASE: &str = "/v1/hosts/h1/harnesses";

#[test]
fn catalog_install_and_credential_contracts() {
    let core = core_ok("/v1/hosts", HOSTS);
    let api = core.transport();
    api.ok("/v1/info", r#"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#)
        .ok("/v1/harnesses", r#"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[]}]}"#);
    let cat = run(core.harness_setup_catalog()).unwrap();
    assert!(cat.features.harness_install && cat.hosts[0].host_id == "h1");
    assert_eq!(
        cat.host("h1").unwrap().availability("codex-native"),
        Some(&BinaryMissing)
    );
    let older = core_ok("/v1/hosts", HOSTS);
    assert!(
        !run(older.harness_setup_catalog())
            .unwrap()
            .features
            .harness_install
    );
    older.transport().ok("/v1/harnesses", r#"{"harnesses":7}"#);
    assert!(matches!(
        run(older.harness_setup_catalog()),
        Err(MalformedResponse { .. })
    ));

    let r1 = r#"{"configured_harnesses":{"codex-native":true},"version":"0.50.0"}"#;
    api.queue_ok(
        "POST",
        &format!("{BASE}/codex-native/install"),
        [r1, r#"{"version":7}"#],
    );
    api.ok(
        &format!("{BASE}/codex-native/credential"),
        r#"{"configured_harnesses":{"codex-native":true}}"#,
    );
    api.ok("/v1/hosts/h1/credentials/detected", r#"{"credentials":[{"family":"openai","source":"$OPENAI_API_KEY","env_var":"OPENAI_API_KEY"}]}"#);
    let blank = CredentialInput::Key { secret: " ".into() };
    assert!(matches!(
        run(core.store_harness_credential("h1", "codex-native", &blank)),
        Err(InvalidInput { .. })
    ));
    let rep = run(core.install_harness_reporting("h1", "codex-native")).unwrap();
    assert!(rep.version.as_deref() == Some("0.50.0") && rep.snapshot.is_ready("codex-native"));
    assert!(matches!(
        run(core.install_harness_reporting("h1", "codex-native")),
        Err(DeliveryUncertain { .. })
    ));
    let key = CredentialInput::Key {
        secret: "sk-1".into(),
    };
    assert_eq!(
        run(core.store_harness_credential("h1", "codex-native", &key))
            .unwrap()
            .get("codex-native"),
        Some(&Ready)
    );
    assert_eq!(
        api.last_body(),
        json_str(r#"{"kind":"key","secret":"sk-1"}"#)
    );
    assert_eq!(
        run(core.detected_credentials("h1")).unwrap()[0]
            .env_var
            .as_deref(),
        Some("OPENAI_API_KEY")
    );
}

#[test]
fn login_sign_out_refresh_and_startup_contracts() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let q = |m, p, r: &[(u16, &str)]| api.queue(m, &format!("{BASE}/{p}"), r.iter().copied());
    let l1 = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":1700000000}"#;
    let l2 = r#"{"code":"login_busy","login_id":"l9"}"#;
    let l3 = r#"{"error":{"code":"login_unsupported","message":"no login"}}"#;
    q("POST", "codex/login", &[(200, l1), (409, l2), (409, l3)]);
    api.ok(&format!("{BASE}/codex/login/l1"), r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true}}"#);
    assert!(
        matches!(run(core.start_harness_login("h1", "codex-native")), Ok(LoginStartOutcome::Started(s)) if s.user_code == "AB-12")
    );
    let st = run(core.harness_login_status("h1", "native-codex", "l1")).unwrap();
    assert!(st.state == LoginState::Succeeded && st.snapshot.is_ready("codex-native"));
    run(core.cancel_harness_login("h1", "codex-native", "l1")).unwrap();
    assert_eq!(
        path_of(&api.writes().pop().unwrap()),
        format!("{BASE}/codex/login/l1")
    );
    assert_eq!(
        run(core.start_harness_login("h1", "codex-native")),
        Ok(LoginStartOutcome::Busy {
            login_id: "l9".into()
        })
    );
    assert_eq!(
        run(core.start_harness_login("h1", "codex-native")),
        Err(Rejected {
            status: 409,
            message: "no login".into()
        })
    );

    api.ok(
        &format!("{BASE}/claude/logout"),
        r#"{"configured_harnesses":{"claude-native":"needs-auth"}}"#,
    )
    .ok(
        "/v1/hosts/h1",
        r#"{"host_id":"h1","configured_harnesses":{"codex-native":true}}"#,
    );
    q(
        "POST",
        "accounts/refresh",
        &[
            (
                200,
                r#"{"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@example.com"}}}"#,
            ),
            (404, "{}"),
        ],
    );
    q(
        "POST",
        "refresh",
        &[
            (409, r#"{"error":{"code":"refresh_unsupported"}}"#),
            (403, "{}"),
        ],
    );
    q(
        "GET",
        "claude-native/startup",
        &[
            (
                200,
                r#"{"command":"claude","resolved_path":null,"command_source":"default","arg_count":0}"#,
            ),
            (404, "{}"),
            (501, "{}"),
        ],
    );
    assert_eq!(
        run(core.sign_out_harness("h1", "claude-native"))
            .unwrap()
            .harnesses
            .unwrap()
            .get("claude-native"),
        Some(&NeedsAuth)
    );
    assert!(run(core.refresh_harness_accounts("h1")).unwrap().is_some());
    assert_eq!(run(core.refresh_harness_accounts("h1")), Ok(None));
    assert!(
        run(core.refresh_harnesses("h1"))
            .unwrap()
            .is_ready("codex-native")
    );
    assert_eq!(run(core.refresh_harnesses("h1")), Err(Forbidden));
    assert!(matches!(
        run(core.harness_startup("h1", "claude-native", "Mac")),
        Ok(StartupRead::Loaded(_))
    ));
    assert_eq!(
        run(core.harness_startup("h1", "claude-native", "Mac")),
        Ok(StartupRead::NotReported)
    );
    assert_eq!(
        run(core.harness_startup("h1", "claude-native", "Mac")),
        Ok(StartupRead::HostOutdated)
    );
}
