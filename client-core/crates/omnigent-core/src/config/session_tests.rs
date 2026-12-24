//! Session configuration, harness switching, and execution-readiness tests.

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
    for (report, want) in [
        ("test-model.1.1[1m]", Some(1)),
        ("system.ai.test-model.1.1", Some(0)),
        ("future", None),
    ] {
        assert_eq!(
            reported_model_option(&rows, report, |row| (row.0, row.1)),
            want
        );
    }
    assert!(uses_harness_model_report(Some("claude-native"), None));
    assert!(!uses_harness_model_report(Some("claude-sdk"), None));
    let pfx = "SessionConfiguration--MissingIdentifiersAreNotDefaultsOrModelMatches";
    let missing = cfg(&fx_fields(&format!("{pfx}--missing"), "wire"), None);
    let cleared = cfg(&fx_fields(&format!("{pfx}--cleared"), "wire"), None);
    assert_eq!(missing.harness_label(), "Harness not reported");
    assert_eq!(missing.model_label(), "Model not reported");
    assert_eq!(cleared.model_label(), "Harness default");
    assert_eq!(cleared.effort_label(), "Harness default");
    let mut custom = demo_configuration();
    (custom.harness, custom.wrapper) = (Some("future-harness".into()), None);
    custom.model_override = Some("provider.unlisted-model".into());
    custom.effort = Some("future-effort".into());
    assert_eq!(
        custom.identity_label(),
        "future-harness · provider.unlisted-model"
    );
    assert!(
        ConfigurationEdit::new(custom.clone())
            .validate(&custom)
            .is_ok()
    );

    let unbound =
        val(r#"{"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}"#);
    let with = |status: Value| {
        let mut fields = unbound.clone();
        fields["sandbox_status"] = status;
        fields
    };
    assert!(cfg(&unbound, None).execution_unavailable_reason().is_some());
    for stage in "provisioning,action_required,cloning,starting,connecting".split(',') {
        let item = cfg(&with(json!({"stage": stage})), None);
        assert_eq!(item.sandbox_launching, Some(true));
        assert!(item.execution_unavailable_reason().is_none());
    }
    let waiting_st = val(r#"{"stage":"action_required","provider":"example"}"#);
    let waiting = summary(&with(waiting_st), None);
    let saved = waiting.configuration.as_ref().unwrap();
    assert_eq!(
        saved.sandbox_launch.as_ref().unwrap().stage,
        LaunchStage::ActionRequired
    );
    assert!(cfg(&unbound, Some(&waiting)).sandbox_launch.is_some());
    let ready = with(val(r#"{"stage":"ready"}"#));
    assert!(cfg(&ready, Some(&waiting)).sandbox_launch.is_none());
    let bound_raw = val(r#"{"harness":"codex-native","host_id":"sandbox-1","host_online":true}"#);
    let bound = cfg(&bound_raw, Some(&waiting));
    assert!(bound.sandbox_launching.is_none() && bound.sandbox_launch.is_none());
    assert_eq!(
        SessionConfiguration::from_value(&saved.to_value()).unwrap(),
        *saved
    );
}

#[test]
fn configuration_edit_validates_models_efforts_routing_and_conflicts() {
    let mut cur = demo_configuration();
    cur.effort = Some("high".into());
    let mut edit = ConfigurationEdit::new(cur.clone());
    edit.select_model(Some("sample-fast".into()));
    assert!(edit.effort.is_none() && edit.validate(&cur).is_ok());
    edit.effort = Some("high".into());
    assert!(edit.validate(&cur).is_err());
    let mut hidden = demo_configuration();
    let hid = ModelChoice::from_value(&val(r#"{"id":"hidden","hidden":true}"#)).unwrap();
    hidden.models.push(hid);
    for bad in ["hidden", "unknown"] {
        let mut att = ConfigurationEdit::new(hidden.clone());
        att.model = Some(bad.into());
        assert!(att.validate(&hidden).is_err(), "{bad}");
    }
    hidden.model_override = Some("hidden".into());
    assert!(
        ConfigurationEdit::new(hidden.clone())
            .validate(&hidden)
            .is_ok()
    );
    hidden.routing_mode = Some("on".into());
    assert_eq!(hidden.model_label(), "Smart routing");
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
    let absent = ModelChoice::from_value(&val(r#"{"id":"m"}"#)).unwrap();
    let empty_raw = val(r#"{"id":"m","supportedReasoningEfforts":[]}"#);
    let empty = ModelChoice::from_value(&empty_raw).unwrap();
    assert!(absent.supported_reasoning_efforts.is_none());
    assert_eq!(empty.supported_reasoning_efforts, Some(Vec::new()));
}

#[test]
fn harness_switch_safety_sdk_recognition_and_provider_families() {
    let cur = demo_configuration();
    let choice = |id: &str, harness: &str, builtin: bool| HarnessChoice {
        id: id.into(),
        name: "Claude".into(),
        harness: Some(harness.into()),
        builtin: Some(builtin),
    };
    let target = choice("target", "claude-native", true);
    let cat = demo_catalog();
    assert!(cat.unavailable_reason(&target, &cur).is_none());
    for (harness, builtin) in [("cursor-native", true), ("claude-native", false)] {
        let item = choice("target", harness, builtin);
        assert!(cat.unavailable_reason(&item, &cur).is_some());
    }
    let same = choice("target", "native-codex", true);
    assert_eq!(
        cat.unavailable_reason(&same, &cur).as_deref(),
        Some("Current harness")
    );
    let host_cat = |host_id: &str, ready: HarnessReadiness| {
        let map = BTreeMap::from([
            ("claude-native".into(), ready),
            ("agents_sdk".into(), ready),
        ]);
        let host = ConfigurationHost {
            host_id: host_id.into(),
            name: "Host".into(),
            status: "online".into(),
            configured_harnesses: Some(map),
        };
        let (agents, host) = (vec![target.clone()], Some(host));
        ConfigurationCatalog {
            agents,
            host,
            ..ConfigurationCatalog::default()
        }
    };
    let auth = host_cat("demo-host", HarnessReadiness::NeedsAuthentication);
    let req_auth = Some(crate::creation::AUTHENTICATION_REQUIRED);
    assert_eq!(auth.unavailable_reason(&target, &cur).as_deref(), req_auth);
    let sdk = choice("sdk", "agents_sdk", true);
    assert!(auth.unavailable_reason(&sdk, &cur).is_none());
    let other_host = host_cat("other", HarnessReadiness::Ready);
    assert!(other_host.unavailable_reason(&target, &cur).is_some());
    let mut child = cur;
    child.parent_id = Some("parent".into());
    assert!(cat.unavailable_reason(&target, &child).is_some());
    assert!(is_sdk_harness(Some("claude-sdk")) && is_sdk_harness(Some("agents_sdk")));
    assert!(!is_sdk_harness(Some("codex-native")));
    for (name, family) in [
        ("codex-native", Some("openai")),
        ("native-claude", Some("anthropic")),
        ("native-antigravity", Some("gemini")),
        ("pi-native", None),
    ] {
        assert_eq!(provider_family(Some(name)), family);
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
    let sw = step(&doc, 0, &detailed);
    assert!(sw.models.is_empty() && sw.wrapper.is_none() && sw.model_override.is_none());
    let mv = step(&doc, 1, &detailed);
    assert!(mv.host_online.is_none() && mv.runner_online.is_none());
    let res_name = "SessionExecutionReadiness--SparseProjectionPreservesManagedResumeButExplicitFalseDisablesIt";
    let res_fx = fx(res_name);
    let init = summary(&res_fx["base_fields"], None);
    let proj = summary(&res_fx["cases"][0]["fields"], Some(&init));
    let p_cfg = proj.configuration.as_ref().unwrap();
    assert!(p_cfg.host_resumable == Some(true) && p_cfg.execution_unavailable_reason().is_none());
    let dis = step(&res_fx, 1, &proj);
    assert!(dis.host_resumable == Some(false) && dis.execution_unavailable_reason().is_some());
    let null_name =
        "SessionExecutionReadiness--ExplicitNullClearsResumeAndChangingHostsClearsOldLiveness";
    let null_fx = fx(null_name);
    let base = summary(&null_fx["base_fields"], None);
    let clr = step(&null_fx, 0, &base);
    assert!(clr.host_resumable.is_none() && clr.execution_unavailable_reason().is_some());
    let moved = step(&null_fx, 1, &base);
    assert!(moved.host_online.is_none() && moved.host_resumable.is_none());

    let ready_name =
        "SessionExecutionReadiness--ReadinessUsesExecutionMetadataRatherThanHarnessOrPermissions";
    for case in fx(ready_name)["cases"].as_array().unwrap() {
        let item = cfg(&case["fields"], None);
        let ok = item.execution_unavailable_reason().is_none();
        let want = case["expect_available"].as_bool().unwrap();
        assert_eq!(ok, want, "{}", case["label"]);
    }
    let leg = fx("SessionConfiguration--ConfigurationFlagsDecodeFromOlderSavedConfiguration");
    let mut saved = demo_configuration().to_value();
    for key in leg["remove_keys"].as_array().unwrap() {
        saved.as_object_mut().unwrap().remove(key.as_str().unwrap());
    }
    let restored = SessionConfiguration::from_value(&saved).unwrap();
    assert!(restored.effort_reported.is_none());
    let rt = SessionConfiguration::from_value(&demo_configuration().to_value());
    assert_eq!(rt, Ok(demo_configuration()));
    assert!(SessionConfiguration::from_value(&val(r#"{"hostOnline":"yes"}"#)).is_err());
}
