//! Harness setup over REST: catalog, installs, credentials, device login, refresh, and startup.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, body_json, connected, path_of};
use crate::harness_accounts::{LoginStartOutcome, LoginState, StartupRead};
use crate::harness_setup::{CredentialInput, HarnessAvailability};

const HOSTS: &str = r#"{"hosts":[
  {"host_id":"off","name":"Old","status":"offline","configured_harnesses":null},
  {"host_id":"h1","name":"Mac","status":"online","configured_harnesses":{"codex-native":"binary-missing"}}]}"#;

#[test]
fn catalog_reads_features_hosts_online_first_and_legacy_fallback() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/info", r#"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#)
        .ok("/v1/harnesses", r#"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[]}]}"#)
        .ok("/v1/hosts", HOSTS);
    let catalog = block_on(core.harness_setup_catalog()).unwrap();
    assert!(catalog.features.harness_install);
    assert_eq!(
        (
            catalog.definition("codex-native").unwrap().label.as_str(),
            catalog.hosts[0].host_id.as_str()
        ),
        ("Codex", "h1")
    );
    assert_eq!(
        catalog.host("h1").unwrap().availability("codex-native"),
        Some(&HarnessAvailability::BinaryMissing)
    );

    let older = connected(RouteTransport::local());
    older.transport().ok("/v1/hosts", HOSTS);
    let legacy = block_on(older.harness_setup_catalog()).unwrap();
    assert!(!legacy.features.harness_install && legacy.harnesses.is_empty());
    older.transport().ok("/v1/harnesses", r#"{"harnesses":7}"#);
    assert!(
        matches!(block_on(older.harness_setup_catalog()), Err(SessionError::MalformedResponse { detail }) if detail.starts_with("/v1/harnesses: "))
    );
}

#[test]
fn install_credentials_and_validation_contracts() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("POST", "/v1/hosts/h1/harnesses/codex-native/install", vec![
            Reply::json(200, r#"{"configured_harnesses":{"codex-native":true},"version":"0.50.0","gateway_inference":{"codex-native":false}}"#),
            Reply::json(200, r#"{"configured_harnesses":{"codex-native":true},"version":7}"#),
        ])
        .ok("/v1/hosts/h1/harnesses/codex-native/credential", r#"{"configured_harnesses":{"codex-native":true}}"#)
        .ok("/v1/hosts/h1/credentials/detected", r#"{"credentials":[{"family":"openai","source":"$OPENAI_API_KEY","env_var":"OPENAI_API_KEY"}]}"#);

    let blank = CredentialInput::Key { secret: " ".into() };
    assert!(matches!(
        block_on(core.store_harness_credential("h1", "codex-native", &blank)),
        Err(SessionError::InvalidInput { .. })
    ));
    assert!(matches!(
        block_on(core.install_harness("../x", "codex-native")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(core.transport().writes(), []);

    let reported = block_on(core.install_harness_reporting("h1", "codex-native")).unwrap();
    assert_eq!(reported.version.as_deref(), Some("0.50.0"));
    assert!(reported.snapshot.is_ready("codex-native"));
    assert!(matches!(
        block_on(core.install_harness_reporting("h1", "codex-native")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    let key = CredentialInput::Key {
        secret: "sk-1".into(),
    };
    assert_eq!(
        block_on(core.store_harness_credential("h1", "codex-native", &key))
            .unwrap()
            .get("codex-native"),
        Some(&HarnessAvailability::Ready)
    );
    assert_eq!(
        body_json(core.transport().writes().last().unwrap()),
        json!({"kind": "key", "secret": "sk-1"})
    );
    assert_eq!(
        block_on(core.detected_credentials("h1")).unwrap()[0]
            .env_var
            .as_deref(),
        Some("OPENAI_API_KEY")
    );
}

#[test]
fn device_login_lifecycle_and_conflict_handling() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("POST", "/v1/hosts/h1/harnesses/codex/login", vec![
            Reply::json(200, r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":1700000000}"#),
            Reply::json(409, r#"{"code":"login_busy","login_id":"l9"}"#),
            Reply::json(409, r#"{"error":{"code":"login_unsupported","message":"no harness login here"}}"#),
            Reply::json(200, "not json"),
        ])
        .ok("/v1/hosts/h1/harnesses/codex/login/l1", r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true}}"#);

    let LoginStartOutcome::Started(start) =
        block_on(core.start_harness_login("h1", "codex-native")).unwrap()
    else {
        panic!("expected sign-in start");
    };
    assert_eq!(start.user_code, "AB-12");
    let status = block_on(core.harness_login_status("h1", "native-codex", "l1")).unwrap();
    assert_eq!(status.state, LoginState::Succeeded);
    assert!(status.snapshot.is_ready("codex-native"));
    block_on(core.cancel_harness_login("h1", "codex-native", "l1")).unwrap();
    let cancel = core.transport().writes().pop().unwrap();
    assert_eq!(
        (cancel.method.as_str(), path_of(&cancel).as_str()),
        ("DELETE", "/v1/hosts/h1/harnesses/codex/login/l1")
    );
    assert_eq!(
        block_on(core.start_harness_login("h1", "codex-native")).unwrap(),
        LoginStartOutcome::Busy {
            login_id: "l9".into()
        }
    );
    assert_eq!(
        block_on(core.start_harness_login("h1", "codex-native")),
        Err(SessionError::Rejected {
            status: 409,
            message: "no harness login here".into()
        })
    );
    assert!(matches!(
        block_on(core.start_harness_login("h1", "codex")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn sign_out_account_probe_refresh_and_startup_contracts() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/hosts/h1/harnesses/claude/logout", r#"{"configured_harnesses":{"claude-native":"needs-auth"},"harness_accounts":null}"#)
        .enqueue("POST", "/v1/hosts/h1/harnesses/accounts/refresh", vec![
            Reply::json(200, r#"{"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@example.com"}}}"#),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
        ])
        .enqueue("POST", "/v1/hosts/h1/harnesses/refresh", vec![
            Reply::json(409, r#"{"error":{"code":"refresh_unsupported"}}"#),
            Reply::json(403, "{}"),
        ])
        .ok("/v1/hosts/h1", r#"{"host_id":"h1","configured_harnesses":{"codex-native":true}}"#)
        .enqueue("GET", "/v1/hosts/h1/harnesses/claude-native/startup", vec![
            Reply::json(200, r#"{"command":"claude","resolved_path":null,"command_source":"default","arg_count":0}"#),
            Reply::json(404, "{}"),
            Reply::json(501, "{}"),
        ]);

    let signed_out = block_on(core.sign_out_harness("h1", "claude-native")).unwrap();
    assert_eq!(
        signed_out.harnesses.unwrap().get("claude-native"),
        Some(&HarnessAvailability::NeedsAuth)
    );
    assert_eq!(signed_out.accounts, None);
    let probed = block_on(core.refresh_harness_accounts("h1"))
        .unwrap()
        .unwrap();
    assert!(probed.harnesses.is_none() && probed.accounts.is_some_and(|a| a.contains_key("codex")));
    assert!(
        block_on(core.refresh_harness_accounts("h1"))
            .unwrap()
            .is_none()
    );
    assert!(
        block_on(core.refresh_harnesses("h1"))
            .unwrap()
            .is_ready("codex-native")
    );
    assert_eq!(
        block_on(core.refresh_harnesses("h1")),
        Err(SessionError::Forbidden)
    );
    let StartupRead::Loaded(startup) =
        block_on(core.harness_startup("h1", "claude-native", "Mac")).unwrap()
    else {
        panic!("expected startup command");
    };
    assert_eq!(startup.source, "Default command on Mac.");
    assert_eq!(
        block_on(core.harness_startup("h1", "claude-native", "Mac")),
        Ok(StartupRead::NotReported)
    );
    assert_eq!(
        block_on(core.harness_startup("h1", "claude-native", "Mac")),
        Ok(StartupRead::HostOutdated)
    );
}
