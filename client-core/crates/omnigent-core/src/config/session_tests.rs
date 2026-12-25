//! Session configuration, harness switching, and execution-readiness tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::*;
use crate::client::sessions::SessionSummary;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::fixture_json;
use crate::demo::{demo_catalog, demo_configuration};
use crate::sandbox_state::LaunchStage;

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}
fn fx(name: &str) -> Value {
    fixture_json(&format!("sessions/{name}.json"))
}
fn summary(fields: &Value, prev: Option<&SessionSummary>) -> SessionSummary {
    summary_of(fields, prev, true)
}
fn cfg(fields: &Value, prev: Option<&SessionSummary>) -> SessionConfiguration {
    summary(fields, prev).configuration.unwrap()
}
fn fx_fields(name: &str, key: &str) -> Value {
    let mut value = fx(name)[key].clone();
    if let Value::Object(obj) = &mut value {
        for base in ["id", "status", "created_at", "permission_level"] {
            obj.remove(base);
        }
    }
    value
}

#[test]
fn model_report_labels_and_sandbox_launch_lifecycle() {
    let rows = [
        ("test-model-1-1", None),
        ("large", Some("test-model.1.1[1m]")),
    ];
    assert_eq!(
        reported_model_option(&rows, "test-model.1.1[1m]", |r| (r.0, r.1)),
        Some(1)
    );
    assert_eq!(
        reported_model_option(&rows, "system.ai.test-model.1.1", |r| (r.0, r.1)),
        Some(0)
    );
    assert!(uses_harness_model_report(Some("claude-native"), None));
    assert!(!uses_harness_model_report(Some("claude-sdk"), None));
    let pfx = "SessionConfiguration--MissingIdentifiersAreNotDefaultsOrModelMatches";
    let missing = cfg(&fx_fields(&format!("{pfx}--missing"), "wire"), None);
    let cleared = cfg(&fx_fields(&format!("{pfx}--cleared"), "wire"), None);
    assert_eq!(
        (
            missing.harness_label().as_str(),
            missing.model_label().as_str()
        ),
        ("Harness not reported", "Model not reported")
    );
    assert_eq!(
        (
            cleared.model_label().as_str(),
            cleared.effort_label().as_str()
        ),
        ("Harness default", "Harness default")
    );
    let unbound =
        val(r#"{"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}"#);
    let with = |status: Value| {
        let mut f = unbound.clone();
        f["sandbox_status"] = status;
        f
    };
    assert!(cfg(&unbound, None).execution_unavailable_reason().is_some());
    for stage in ["provisioning", "action_required", "connecting"] {
        let item = cfg(&with(json!({"stage": stage})), None);
        assert!(
            item.sandbox_launching == Some(true) && item.execution_unavailable_reason().is_none()
        );
    }
    let waiting = summary(
        &with(val(r#"{"stage":"action_required","provider":"example"}"#)),
        None,
    );
    let saved = waiting.configuration.as_ref().unwrap();
    assert_eq!(
        saved.sandbox_launch.as_ref().unwrap().stage,
        LaunchStage::ActionRequired
    );
    assert!(cfg(&unbound, Some(&waiting)).sandbox_launch.is_some());
    assert!(
        cfg(&with(val(r#"{"stage":"ready"}"#)), Some(&waiting))
            .sandbox_launch
            .is_none()
    );
    let bound = cfg(
        &val(r#"{"harness":"codex-native","host_id":"sbx","host_online":true}"#),
        Some(&waiting),
    );
    assert!(bound.sandbox_launching.is_none() && bound.sandbox_launch.is_none());
    assert_eq!(
        SessionConfiguration::from_value(&saved.to_value()).unwrap(),
        *saved
    );
}

#[test]
fn configuration_edit_and_harness_switch_safety() {
    let mut cur = demo_configuration();
    cur.effort = Some("high".into());
    let mut edit = ConfigurationEdit::new(cur.clone());
    edit.select_model(Some("sample-fast".into()));
    assert!(edit.effort.is_none() && edit.validate(&cur).is_ok());
    edit.effort = Some("high".into());
    assert!(edit.validate(&cur).is_err());
    let mut hidden = demo_configuration();
    hidden
        .models
        .push(ModelChoice::from_value(&val(r#"{"id":"hidden","hidden":true}"#)).unwrap());
    let mut att = ConfigurationEdit::new(hidden.clone());
    att.model = Some("hidden".into());
    assert!(att.validate(&hidden).is_err());
    hidden.model_override = Some("hidden".into());
    assert!(
        ConfigurationEdit::new(hidden.clone())
            .validate(&hidden)
            .is_ok()
    );
    let orig = demo_configuration();
    let mut pending = ConfigurationEdit::new(orig.clone());
    pending.model = Some("sample-fast".into());
    let mut shrunk = orig.clone();
    shrunk.models.retain(|item| item.id != "sample-fast");
    assert!(matches!(
        pending.validate(&shrunk),
        Err(ConfigurationError::Unavailable(_))
    ));
    let mut drifted = orig;
    drifted.effort = Some("high".into());
    assert_eq!(
        pending.validate(&drifted),
        Err(ConfigurationError::ChangedElsewhere)
    );
    let choice = |id: &str, harness: &str, builtin: bool| HarnessChoice {
        id: id.into(),
        name: "Claude".into(),
        harness: Some(harness.into()),
        builtin: Some(builtin),
    };
    let target = choice("target", "claude-native", true);
    let cat = demo_catalog();
    assert!(cat.unavailable_reason(&target, &cur).is_none());
    assert!(
        cat.unavailable_reason(&choice("t", "cursor-native", true), &cur)
            .is_some()
    );
    assert_eq!(
        cat.unavailable_reason(&choice("t", "native-codex", true), &cur)
            .as_deref(),
        Some("Current harness")
    );
    let map = BTreeMap::from([
        (
            "claude-native".into(),
            HarnessReadiness::NeedsAuthentication,
        ),
        ("agents_sdk".into(), HarnessReadiness::NeedsAuthentication),
    ]);
    let host = ConfigurationHost {
        host_id: "demo-host".into(),
        name: "Host".into(),
        status: "online".into(),
        configured_harnesses: Some(map),
    };
    let auth = ConfigurationCatalog {
        agents: vec![target.clone()],
        host: Some(host),
        ..ConfigurationCatalog::default()
    };
    assert_eq!(
        auth.unavailable_reason(&target, &cur).as_deref(),
        Some(crate::creation::AUTHENTICATION_REQUIRED)
    );
    assert!(
        auth.unavailable_reason(&choice("sdk", "agents_sdk", true), &cur)
            .is_none()
    );
    assert_eq!(provider_family(Some("codex-native")), Some("openai"));
    assert_eq!(provider_family(Some("native-claude")), Some("anthropic"));
}

#[test]
fn sparse_projection_readiness_matrix_and_older_saved_configs() {
    let step = |doc: &Value, idx: usize, prev: &SessionSummary| {
        cfg(&doc["cases"][idx]["fields"], Some(prev))
    };
    let name = "SessionConfiguration--HarnessAndHostChangesDoNotBorrowStaleCapabilities";
    let doc = fx(name);
    let detailed = summary(&fx_fields(name, "base_wire"), None);
    let sw = step(&doc, 0, &detailed);
    assert!(sw.models.is_empty() && sw.wrapper.is_none() && sw.model_override.is_none());
    let mv = step(&doc, 1, &detailed);
    assert!(mv.host_online.is_none() && mv.runner_online.is_none());
    let res_fx = fx(
        "SessionExecutionReadiness--SparseProjectionPreservesManagedResumeButExplicitFalseDisablesIt",
    );
    let init = summary(&res_fx["base_fields"], None);
    let proj = summary(&res_fx["cases"][0]["fields"], Some(&init));
    let p_cfg = proj.configuration.as_ref().unwrap();
    assert!(p_cfg.host_resumable == Some(true) && p_cfg.execution_unavailable_reason().is_none());
    let dis = step(&res_fx, 1, &proj);
    assert!(dis.host_resumable == Some(false) && dis.execution_unavailable_reason().is_some());
    let null_fx =
        fx("SessionExecutionReadiness--ExplicitNullClearsResumeAndChangingHostsClearsOldLiveness");
    let base = summary(&null_fx["base_fields"], None);
    let clr = step(&null_fx, 0, &base);
    assert!(clr.host_resumable.is_none() && clr.execution_unavailable_reason().is_some());
    let moved = step(&null_fx, 1, &base);
    assert!(moved.host_online.is_none() && moved.host_resumable.is_none());
    let ready_fx = fx(
        "SessionExecutionReadiness--ReadinessUsesExecutionMetadataRatherThanHarnessOrPermissions",
    );
    for case in ready_fx["cases"].as_array().unwrap() {
        let ok = cfg(&case["fields"], None)
            .execution_unavailable_reason()
            .is_none();
        assert_eq!(
            ok,
            case["expect_available"].as_bool().unwrap(),
            "{}",
            case["label"]
        );
    }
    let leg = fx("SessionConfiguration--ConfigurationFlagsDecodeFromOlderSavedConfiguration");
    let mut saved = demo_configuration().to_value();
    for key in leg["remove_keys"].as_array().unwrap() {
        saved.as_object_mut().unwrap().remove(key.as_str().unwrap());
    }
    assert!(
        SessionConfiguration::from_value(&saved)
            .unwrap()
            .effort_reported
            .is_none()
    );
    assert!(SessionConfiguration::from_value(&val(r#"{"hostOnline":"yes"}"#)).is_err());
}
