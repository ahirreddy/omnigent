//! Harness setup over REST: catalog, installs, credentials, device login, refresh, and startup.

use super::super::SessionError::{
    DeliveryUncertain, Forbidden, InvalidIdentifier, InvalidInput, MalformedResponse, Rejected,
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
    let info = r#"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#;
    let defs = r#"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[]}]}"#;
    api.ok("/v1/info", info).ok("/v1/harnesses", defs);
    let cat = run(core.harness_setup_catalog()).unwrap();
    assert!(cat.features.harness_install && cat.hosts[0].host_id == "h1");
    assert_eq!(cat.definition("codex-native").unwrap().label, "Codex");
    let avail = cat.host("h1").unwrap().availability("codex-native");
    assert_eq!(avail, Some(&BinaryMissing));
    let older = core_ok("/v1/hosts", HOSTS);
    let leg = run(older.harness_setup_catalog()).unwrap();
    assert!(!leg.features.harness_install);
    assert_eq!(leg.harnesses.len(), 0);
    older.transport().ok("/v1/harnesses", r#"{"harnesses":7}"#);
    let bad = run(older.harness_setup_catalog());
    assert!(
        matches!(bad, Err(MalformedResponse { detail }) if detail.starts_with("/v1/harnesses: "))
    );
    let r1 = r#"{"configured_harnesses":{"codex-native":true},"version":"0.50.0","gateway_inference":{"codex-native":false}}"#;
    let r2 = r#"{"configured_harnesses":{"codex-native":true},"version":7}"#;
    let cred = r#"{"configured_harnesses":{"codex-native":true}}"#;
    let det = r#"{"credentials":[{"family":"openai","source":"$OPENAI_API_KEY","env_var":"OPENAI_API_KEY"}]}"#;
    let inst = format!("{BASE}/codex-native/install");
    api.queue_ok("POST", &inst, [r1, r2]);
    api.ok(&format!("{BASE}/codex-native/credential"), cred);
    api.ok("/v1/hosts/h1/credentials/detected", det);
    let blank = CredentialInput::Key { secret: " ".into() };
    let e1 = run(core.store_harness_credential("h1", "codex-native", &blank));
    let e2 = run(core.install_harness("../x", "codex-native"));
    assert!(matches!(e1, Err(InvalidInput { .. })) && matches!(e2, Err(InvalidIdentifier { .. })));
    assert_eq!(api.writes(), []);
    let rep = run(core.install_harness_reporting("h1", "codex-native")).unwrap();
    assert!(rep.version.as_deref() == Some("0.50.0") && rep.snapshot.is_ready("codex-native"));
    let bad_ver = run(core.install_harness_reporting("h1", "codex-native"));
    assert!(matches!(bad_ver, Err(DeliveryUncertain { .. })));
    let key = CredentialInput::Key {
        secret: "sk-1".into(),
    };
    let saved = run(core.store_harness_credential("h1", "codex-native", &key)).unwrap();
    assert_eq!(saved.get("codex-native"), Some(&Ready));
    let want = json_str(r#"{"kind":"key","secret":"sk-1"}"#);
    assert_eq!(api.last_body(), want);
    let found = run(core.detected_credentials("h1")).unwrap();
    assert_eq!(found[0].env_var.as_deref(), Some("OPENAI_API_KEY"));
}

#[test]
fn login_sign_out_refresh_and_startup_contracts() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let q = |m, p, r: &[(u16, &str)]| api.queue(m, &format!("{BASE}/{p}"), r.iter().copied());
    let l1 = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":1700000000}"#;
    let l2 = r#"{"code":"login_busy","login_id":"l9"}"#;
    let l3 = r#"{"error":{"code":"login_unsupported","message":"no harness login here"}}"#;
    let lst = r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true}}"#;
    let lq = [(200, l1), (409, l2), (409, l3), (200, "not json")];
    q("POST", "codex/login", &lq);
    api.ok(&format!("{BASE}/codex/login/l1"), lst);

    let start = |h| run(core.start_harness_login("h1", h));
    assert!(
        matches!(start("codex-native"), Ok(LoginStartOutcome::Started(s)) if s.user_code == "AB-12")
    );
    let st = run(core.harness_login_status("h1", "native-codex", "l1")).unwrap();
    assert!(st.state == LoginState::Succeeded && st.snapshot.is_ready("codex-native"));
    run(core.cancel_harness_login("h1", "codex-native", "l1")).unwrap();
    let del = api.writes().pop().unwrap();
    assert!(del.method == "DELETE" && path_of(&del) == format!("{BASE}/codex/login/l1"));
    let busy = LoginStartOutcome::Busy {
        login_id: "l9".into(),
    };
    assert_eq!(start("codex-native"), Ok(busy));
    let rej = Rejected {
        status: 409,
        message: "no harness login here".into(),
    };
    assert_eq!(start("codex-native"), Err(rej));
    assert!(matches!(start("codex"), Err(DeliveryUncertain { .. })));

    let out = r#"{"configured_harnesses":{"claude-native":"needs-auth"},"harness_accounts":null}"#;
    let acct = r#"{"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@example.com"}}}"#;
    let nf = r#"{"detail":"Not Found"}"#;
    let unsup = r#"{"error":{"code":"refresh_unsupported"}}"#;
    let host = r#"{"host_id":"h1","configured_harnesses":{"codex-native":true}}"#;
    let cmd =
        r#"{"command":"claude","resolved_path":null,"command_source":"default","arg_count":0}"#;
    api.ok(&format!("{BASE}/claude/logout"), out)
        .ok("/v1/hosts/h1", host);
    q("POST", "accounts/refresh", &[(200, acct), (404, nf)]);
    q("POST", "refresh", &[(409, unsup), (403, "{}")]);
    q(
        "GET",
        "claude-native/startup",
        &[(200, cmd), (404, "{}"), (501, "{}")],
    );

    let so = run(core.sign_out_harness("h1", "claude-native")).unwrap();
    assert!(
        so.harnesses.unwrap().get("claude-native") == Some(&NeedsAuth) && so.accounts.is_none()
    );
    let probed = run(core.refresh_harness_accounts("h1")).unwrap().unwrap();
    assert!(probed.harnesses.is_none() && probed.accounts.is_some_and(|a| a.contains_key("codex")));
    assert_eq!(run(core.refresh_harness_accounts("h1")), Ok(None));
    assert!(
        run(core.refresh_harnesses("h1"))
            .unwrap()
            .is_ready("codex-native")
    );
    assert_eq!(run(core.refresh_harnesses("h1")), Err(Forbidden));

    let up = || run(core.harness_startup("h1", "claude-native", "Mac"));
    assert!(matches!(up(), Ok(StartupRead::Loaded(i)) if i.source == "Default command on Mac."));
    assert!(up() == Ok(StartupRead::NotReported) && up() == Ok(StartupRead::HostOutdated));
}
