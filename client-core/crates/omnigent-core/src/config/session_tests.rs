//! Session configuration, harness switching, and execution-readiness tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::client::sessions::SessionSummary;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::fixture_json;
use crate::sandbox_state::LaunchStage;
use crate::testing::{asserts, chk, eqs};
use serde_json::{Value, json};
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
fn test_configuration() -> SessionConfiguration {
    let model = |id: &str, name: &str, is_default: Option<bool>, efforts: &[&str]| ModelChoice {
        id: id.into(),
        display_name: Some(name.into()),
        is_default,
        supported_reasoning_efforts: Some(
            efforts
                .iter()
                .map(|e| ReasoningChoice {
                    reasoning_effort: (*e).into(),
                    description: None,
                })
                .collect(),
        ),
        title: name.into(),
        value: id.into(),
        ..ModelChoice::default()
    };
    SessionConfiguration {
        agent_id: Some("sample-codex".into()),
        harness: Some("codex-native".into()),
        wrapper: Some("codex-native-ui".into()),
        model_override: Some("sample-balanced".into()),
        base_model: Some("sample-balanced".into()),
        model_reported: Some(true),
        effort_reported: Some(true),
        host_id: Some("test-host".into()),
        host_online: Some(true),
        runner_online: Some(true),
        models: vec![
            model(
                "sample-balanced",
                "Sample Balanced",
                Some(true),
                &["low", "high"],
            ),
            model("sample-fast", "Sample Fast", None, &["low"]),
        ],
        ..SessionConfiguration::default()
    }
}
fn test_catalog() -> ConfigurationCatalog {
    ConfigurationCatalog {
        host: Some(ConfigurationHost {
            host_id: "test-host".into(),
            name: "Host".into(),
            status: "online".into(),
            configured_harnesses: Some(vec![
                HarnessStatus {
                    harness: "codex-native".into(),
                    readiness: HarnessReadiness::Ready,
                },
                HarnessStatus {
                    harness: "claude-native".into(),
                    readiness: HarnessReadiness::Ready,
                },
            ]),
        }),
        ..ConfigurationCatalog::default()
    }
}

#[test]
fn model_report_labels_and_sandbox_launch_lifecycle() {
    let rows = [
        ("test-model-1-1", None),
        ("large", Some("test-model.1.1[1m]")),
    ];
    let pfx = "SessionConfiguration--MissingIdentifiersAreNotDefaultsOrModelMatches";
    let missing = cfg(&fx_fields(&format!("{pfx}--missing"), "wire"), None);
    let cleared = cfg(&fx_fields(&format!("{pfx}--cleared"), "wire"), None);
    let unbound =
        val(r#"{"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}"#);
    let with = |status: Value| {
        let mut f = unbound.clone();
        f["sandbox_status"] = status;
        f
    };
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
    let bound = cfg(
        &val(r#"{"harness":"codex-native","host_id":"sbx","host_online":true}"#),
        Some(&waiting),
    );
    asserts! {
        uses_harness_model_report(Some("claude-native"), None); !uses_harness_model_report(Some("claude-sdk"), None);
        cfg(&unbound, None).execution_unavailable_reason().is_some(); cfg(&unbound, Some(&waiting)).sandbox_launch.is_some();
        cfg(&with(val(r#"{"stage":"ready"}"#)), Some(&waiting)).sandbox_launch.is_none();
        bound.sandbox_launching.is_none(); bound.sandbox_launch.is_none();
    }
    eqs! {
        (reported_model_option(&rows, "test-model.1.1[1m]", |r| (r.0, r.1)), reported_model_option(&rows, "system.ai.test-model.1.1", |r| (r.0, r.1))) => (Some(1), Some(0));
        (missing.harness_label().as_str(), missing.model_label().as_str(), cleared.model_label().as_str(), cleared.effort_label().as_str()) => ("Harness not reported", "Model not reported", "Harness default", "Harness default");
        (saved.sandbox_launch.as_ref().unwrap().stage, SessionConfiguration::from_value(&saved.to_value()).unwrap()) => (LaunchStage::ActionRequired, saved.clone());
    }
}

#[test]
fn configuration_edit_and_harness_switch_safety() {
    let mut cur = test_configuration();
    cur.effort = Some("high".into());
    let mut edit = ConfigurationEdit::new(cur.clone());
    edit.select_model(Some("sample-fast".into()));
    let (e_none, e_ok) = (edit.effort.is_none(), edit.validate(&cur).is_ok());
    edit.effort = Some("high".into());
    let mut hidden = test_configuration();
    hidden
        .models
        .push(ModelChoice::from_value(&val(r#"{"id":"hidden","hidden":true}"#)).unwrap());
    let mut att = ConfigurationEdit::new(hidden.clone());
    att.model = Some("hidden".into());
    let att_err = att.validate(&hidden).is_err();
    hidden.model_override = Some("hidden".into());
    let orig = test_configuration();
    let mut pending = ConfigurationEdit::new(orig.clone());
    pending.model = Some("sample-fast".into());
    let mut shrunk = orig.clone();
    shrunk.models.retain(|item| item.id != "sample-fast");
    let mut drifted = orig;
    drifted.effort = Some("high".into());
    let choice = |id: &str, harness: &str, builtin: bool| HarnessChoice {
        id: id.into(),
        name: "Claude".into(),
        harness: Some(harness.into()),
        builtin: Some(builtin),
        ..HarnessChoice::default()
    };
    let target = choice("target", "claude-native", true);
    let cat = test_catalog();
    let map = vec![
        HarnessStatus {
            harness: "claude-native".into(),
            readiness: HarnessReadiness::NeedsAuthentication,
        },
        HarnessStatus {
            harness: "agents_sdk".into(),
            readiness: HarnessReadiness::NeedsAuthentication,
        },
    ];
    let auth = ConfigurationCatalog {
        agents: vec![target.clone()],
        host: Some(ConfigurationHost {
            host_id: "test-host".into(),
            name: "Host".into(),
            status: "online".into(),
            configured_harnesses: Some(map),
        }),
        ..ConfigurationCatalog::default()
    };
    asserts! {
        e_none; e_ok; edit.validate(&cur).is_err(); att_err; ConfigurationEdit::new(hidden.clone()).validate(&hidden).is_ok();
        cat.unavailable_reason(&target, &cur).is_none(); cat.unavailable_reason(&choice("t", "cursor-native", true), &cur).is_some();
        auth.unavailable_reason(&choice("sdk", "agents_sdk", true), &cur).is_none();
    }
    chk! { pending.validate(&shrunk) => Err(ConfigurationError::Unavailable(_)); }
    eqs! {
        (pending.validate(&drifted), cat.unavailable_reason(&choice("t", "native-codex", true), &cur).as_deref(), auth.unavailable_reason(&target, &cur).as_deref()) => (Err(ConfigurationError::ChangedElsewhere), Some("Current harness"), Some(crate::creation::AUTHENTICATION_REQUIRED));
        (provider_family(Some("codex-native")), provider_family(Some("native-claude"))) => (Some("openai"), Some("anthropic"));
    }
}

#[test]
fn sparse_projection_readiness_matrix_and_older_saved_configs() {
    let step = |doc: &Value, idx: usize, prev: &SessionSummary| {
        cfg(&doc["cases"][idx]["fields"], Some(prev))
    };
    let name = "SessionConfiguration--HarnessAndHostChangesDoNotBorrowStaleCapabilities";
    let doc = fx(name);
    let detailed = summary(&fx_fields(name, "base_wire"), None);
    let (sw, mv) = (step(&doc, 0, &detailed), step(&doc, 1, &detailed));
    let res_fx = fx(
        "SessionExecutionReadiness--SparseProjectionPreservesManagedResumeButExplicitFalseDisablesIt",
    );
    let init = summary(&res_fx["base_fields"], None);
    let proj = summary(&res_fx["cases"][0]["fields"], Some(&init));
    let (p_cfg, dis) = (
        proj.configuration.as_ref().unwrap(),
        step(&res_fx, 1, &proj),
    );
    let null_fx =
        fx("SessionExecutionReadiness--ExplicitNullClearsResumeAndChangingHostsClearsOldLiveness");
    let base = summary(&null_fx["base_fields"], None);
    let (clr, moved) = (step(&null_fx, 0, &base), step(&null_fx, 1, &base));
    for case in fx(
        "SessionExecutionReadiness--ReadinessUsesExecutionMetadataRatherThanHarnessOrPermissions",
    )["cases"]
        .as_array()
        .unwrap()
    {
        assert_eq!(
            cfg(&case["fields"], None)
                .execution_unavailable_reason()
                .is_none(),
            case["expect_available"].as_bool().unwrap(),
            "{}",
            case["label"]
        );
    }
    let leg = fx("SessionConfiguration--ConfigurationFlagsDecodeFromOlderSavedConfiguration");
    let mut saved = test_configuration().to_value();
    for key in leg["remove_keys"].as_array().unwrap() {
        saved.as_object_mut().unwrap().remove(key.as_str().unwrap());
    }
    asserts! {
        sw.models.is_empty(); sw.wrapper.is_none(); sw.model_override.is_none(); mv.host_online.is_none(); mv.runner_online.is_none();
        p_cfg.host_resumable == Some(true); p_cfg.execution_unavailable_reason().is_none();
        dis.host_resumable == Some(false); dis.execution_unavailable_reason().is_some();
        clr.host_resumable.is_none(); clr.execution_unavailable_reason().is_some(); moved.host_online.is_none(); moved.host_resumable.is_none();
        SessionConfiguration::from_value(&saved).unwrap().effort_reported.is_none(); SessionConfiguration::from_value(&val(r#"{"hostOnline":"yes"}"#)).is_err();
    }
}
