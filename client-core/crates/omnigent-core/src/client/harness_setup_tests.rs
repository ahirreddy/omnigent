//! Harness setup over REST: catalog, installs, credentials, device login, and refresh.

use super::super::test_support::prelude::*;
use crate::harness_accounts::{LoginStartOutcome, LoginState};
use crate::harness_setup::CredentialInput;
use crate::harness_setup::HarnessAvailability::{BinaryMissing, Ready};
use SessionError as E;

const HOSTS: &str = r#"{"hosts":[{"host_id":"off","name":"Old","status":"offline","configured_harnesses":null},{"host_id":"h1","name":"Mac","status":"online","configured_harnesses":{"codex-native":"binary-missing"}}]}"#;
const BASE: &str = "/v1/hosts/h1/harnesses";

#[test]
fn catalog_install_and_credential_contracts() {
    let core = core_ok("/v1/hosts", HOSTS);
    let api = core.transport();
    api.ok("/v1/info", r#"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#)
        .ok("/v1/harnesses", r#"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[]}]}"#);
    let cat = run(core.harness_setup_catalog()).unwrap();
    let older = core_ok("/v1/hosts", HOSTS);
    let old_install = run(older.harness_setup_catalog())
        .unwrap()
        .features
        .harness_install;
    older.transport().ok("/v1/harnesses", r#"{"harnesses":7}"#);
    let bad_cat = run(older.harness_setup_catalog());
    api.queue_ok("POST", &format!("{BASE}/codex-native/install"), [r#"{"configured_harnesses":{"codex-native":true}}"#, r#"{"version":7}"#])
        .ok(&format!("{BASE}/codex-native/credential"), r#"{"configured_harnesses":{"codex-native":true}}"#)
        .ok("/v1/hosts/h1/credentials/detected", r#"{"credentials":[{"family":"openai","source":"$OPENAI_API_KEY","env_var":"OPENAI_API_KEY"}]}"#);
    let blank_err = run(core.store_harness_credential(
        "h1",
        "codex-native",
        &CredentialInput::Key { secret: " ".into() },
    ));
    let installed = run(core.install_harness("h1", "codex-native")).unwrap();
    let unc_err = run(core.install_harness("h1", "codex-native"));
    let stored = run(core.store_harness_credential(
        "h1",
        "codex-native",
        &CredentialInput::Key {
            secret: "sk-1".into(),
        },
    ))
    .unwrap();
    let det = run(core.detected_credentials("h1")).unwrap();
    asserts! { cat.features.harness_install && cat.hosts[0].host_id == "h1"; !old_install; installed.get("codex-native") == Some(&Ready); }
    chk! { bad_cat => Err(E::MalformedResponse { .. }); blank_err => Err(E::InvalidInput { .. }); unc_err => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (cat.host("h1").unwrap().availability("codex-native"), stored.get("codex-native")) => (Some(&BinaryMissing), Some(&Ready));
        (api.last_body(), det[0].env_var.as_deref()) => (json!({"kind": "key", "secret": "sk-1"}), Some("OPENAI_API_KEY"));
    }
}

#[test]
fn login_and_refresh_contracts() {
    let core = core_local();
    let api = core.transport();
    let q = |m, p, r: &[(u16, &str)]| api.queue(m, &format!("{BASE}/{p}"), r.iter().copied());
    let l1 = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":1700000000}"#;
    q(
        "POST",
        "codex/login",
        &[
            (200, l1),
            (409, r#"{"code":"login_busy","login_id":"l9"}"#),
            (
                409,
                r#"{"error":{"code":"login_unsupported","message":"no login"}}"#,
            ),
        ],
    );
    api.ok(&format!("{BASE}/codex/login/l1"), r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true}}"#)
        .ok("/v1/hosts/h1", r#"{"host_id":"h1","configured_harnesses":{"codex-native":true}}"#);
    q(
        "POST",
        "refresh",
        &[
            (409, r#"{"error":{"code":"refresh_unsupported"}}"#),
            (403, "{}"),
        ],
    );
    let s1 = run(core.start_harness_login("h1", "codex-native"));
    let st = run(core.harness_login_status("h1", "native-codex", "l1")).unwrap();
    run(core.cancel_harness_login("h1", "codex-native", "l1")).unwrap();
    let cancel_path = path_of(&api.writes().pop().unwrap());
    let (s2, s3) = (
        run(core.start_harness_login("h1", "codex-native")),
        run(core.start_harness_login("h1", "codex-native")),
    );
    let (r1, r2) = (
        run(core.refresh_harnesses("h1")).unwrap(),
        run(core.refresh_harnesses("h1")),
    );
    asserts! { st.state == LoginState::Succeeded && st.snapshot.is_ready("codex-native"); r1.is_ready("codex-native"); }
    chk! { s1 => Ok(LoginStartOutcome::Started(s)) if s.user_code == "AB-12"; }
    eqs! {
        (cancel_path, s2, s3, r2) => (format!("{BASE}/codex/login/l1"), Ok(LoginStartOutcome::Busy { login_id: "l9".into() }), Err(E::Rejected { status: 409, message: "no login".into() }), Err(E::Forbidden));
    }
}
