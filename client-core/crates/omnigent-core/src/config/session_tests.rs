//! Session configuration, harness switching, and execution-readiness tests.

use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::*;
use crate::client::sessions::SessionSummary;
use crate::client::sessions::test_support::summary_of;
use crate::client::test_support::fixture_json;
use crate::demo::{demo_catalog, demo_configuration};

fn summary(fields: &Value, previous: Option<&SessionSummary>) -> SessionSummary {
    summary_of(fields, previous, true)
}

fn configuration(fields: &Value, previous: Option<&SessionSummary>) -> SessionConfiguration {
    summary(fields, previous).configuration.unwrap()
}

fn fixture_fields(path: &str, key: &str) -> Value {
    let mut value = fixture_json(path)[key].clone();
    if let Value::Object(object) = &mut value {
        for base in ["id", "status", "created_at", "permission_level"] {
            object.remove(base);
        }
    }
    value
}

fn choice(id: &str) -> ModelChoice {
    ModelChoice {
        id: id.into(),
        ..ModelChoice::default()
    }
}

#[test]
fn model_report_matching_and_missing_or_unknown_labels() {
    let rows = [
        ("test-model-1-1", None),
        ("large", Some("test-model.1.1[1m]")),
    ];
    let match_row = |report| reported_model_option(&rows, report, |row| (row.0, row.1));
    assert_eq!(match_row("test-model.1.1[1m]"), Some(1));
    assert_eq!(match_row("system.ai.test-model.1.1"), Some(0));
    assert_eq!(match_row("future"), None);
    assert!(uses_harness_model_report(Some("claude-native"), None));
    assert!(!uses_harness_model_report(Some("claude-sdk"), None));

    let missing = configuration(
        &fixture_fields(
            "sessions/SessionConfiguration--MissingIdentifiersAreNotDefaultsOrModelMatches--missing.json",
            "wire",
        ),
        None,
    );
    assert_eq!(missing.harness_label(), "Harness not reported");
    assert_eq!(missing.model_label(), "Model not reported");
    let cleared = configuration(
        &fixture_fields(
            "sessions/SessionConfiguration--MissingIdentifiersAreNotDefaultsOrModelMatches--cleared.json",
            "wire",
        ),
        None,
    );
    assert_eq!(cleared.model_label(), "Harness default");
    assert_eq!(cleared.effort_label(), "Harness default");

    // Unknown identifiers stay visible and validate when unchanged.
    let mut custom = demo_configuration();
    custom.harness = Some("future-harness".into());
    custom.wrapper = None;
    custom.model_override = Some("provider.unlisted-model".into());
    custom.effort = Some("future-effort".into());
    assert_eq!(
        custom.identity_label(),
        "future-harness · provider.unlisted-model"
    );
    assert_eq!(
        ConfigurationEdit::new(custom.clone()).validate(&custom),
        Ok(())
    );
}

#[test]
fn configuration_edit_validates_models_efforts_routing_and_conflicts() {
    let mut current = demo_configuration();
    current.effort = Some("high".into());
    let mut edit = ConfigurationEdit::new(current.clone());
    edit.select_model(Some("sample-fast".into()));
    assert_eq!(edit.effort, None);
    assert_eq!(edit.validate(&current), Ok(()));
    edit.effort = Some("high".into());
    assert!(edit.validate(&current).is_err());

    // Hidden, unknown, and smart-routed selections are rejected; unchanged hidden is kept.
    let mut with_hidden = demo_configuration();
    with_hidden.models.push(ModelChoice {
        hidden: Some(true),
        ..choice("hidden")
    });
    for bad in ["hidden", "unknown"] {
        let mut e = ConfigurationEdit::new(with_hidden.clone());
        e.model = Some(bad.into());
        assert!(e.validate(&with_hidden).is_err(), "{bad}");
    }
    with_hidden.model_override = Some("hidden".into());
    assert_eq!(
        ConfigurationEdit::new(with_hidden.clone()).validate(&with_hidden),
        Ok(())
    );
    with_hidden.routing_mode = Some("on".into());
    assert_eq!(with_hidden.model_label(), "Smart routing");

    // Catalog removal -> Unavailable; concurrent selection change -> ChangedElsewhere.
    let original = demo_configuration();
    let mut pending = ConfigurationEdit::new(original.clone());
    pending.model = Some("sample-fast".into());
    let mut shrunk = original.clone();
    shrunk.models.retain(|m| m.id != "sample-fast");
    assert!(matches!(
        pending.validate(&shrunk),
        Err(ConfigurationError::Unavailable(_))
    ));
    let mut drifted = original;
    drifted.effort = Some("high".into());
    assert_eq!(
        pending.validate(&drifted),
        Err(ConfigurationError::ChangedElsewhere)
    );

    // ModelChoice keeps absent vs empty efforts distinct.
    assert_eq!(
        ModelChoice::from_value(&json!({"id": "m"}))
            .unwrap()
            .supported_reasoning_efforts,
        None
    );
    assert_eq!(
        ModelChoice::from_value(&json!({"id": "m", "supportedReasoningEfforts": []}))
            .unwrap()
            .supported_reasoning_efforts,
        Some(Vec::new())
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn harness_switch_safety_sdk_recognition_and_provider_families() {
    let current = demo_configuration();
    let target = HarnessChoice {
        id: "target".into(),
        name: "Claude".into(),
        harness: Some("claude-native".into()),
        builtin: Some(true),
    };
    assert_eq!(demo_catalog().unavailable_reason(&target, &current), None);
    assert!(
        demo_catalog()
            .unavailable_reason(
                &HarnessChoice {
                    harness: Some("cursor-native".into()),
                    ..target.clone()
                },
                &current
            )
            .is_some()
    );
    assert!(
        demo_catalog()
            .unavailable_reason(
                &HarnessChoice {
                    builtin: Some(false),
                    ..target.clone()
                },
                &current
            )
            .is_some()
    );
    assert_eq!(
        demo_catalog()
            .unavailable_reason(
                &HarnessChoice {
                    harness: Some("native-codex".into()),
                    ..target.clone()
                },
                &current
            )
            .as_deref(),
        Some("Current harness")
    );

    let host = |host_id: &str, readiness: HarnessReadiness| ConfigurationHost {
        host_id: host_id.into(),
        name: "Host".into(),
        status: "online".into(),
        configured_harnesses: Some(BTreeMap::from([
            ("claude-native".to_owned(), readiness),
            ("agents_sdk".to_owned(), readiness),
        ])),
    };
    let needs_auth = ConfigurationCatalog {
        agents: vec![target.clone()],
        host: Some(host("demo-host", HarnessReadiness::NeedsAuthentication)),
        ..ConfigurationCatalog::default()
    };
    assert_eq!(
        needs_auth.unavailable_reason(&target, &current).as_deref(),
        Some(crate::creation::AUTHENTICATION_REQUIRED)
    );
    // SDK harness sign-in is only a warning; wrong host or child session blocks switching.
    let sdk = HarnessChoice {
        id: "sdk".into(),
        harness: Some("agents_sdk".into()),
        ..target.clone()
    };
    assert_eq!(needs_auth.unavailable_reason(&sdk, &current), None);
    let wrong_host = ConfigurationCatalog {
        agents: vec![target.clone()],
        host: Some(host("other", HarnessReadiness::Ready)),
        ..ConfigurationCatalog::default()
    };
    assert!(wrong_host.unavailable_reason(&target, &current).is_some());
    let mut child = current;
    child.parent_id = Some("parent".into());
    assert!(demo_catalog().unavailable_reason(&target, &child).is_some());

    assert!(
        is_sdk_harness(Some("claude-sdk"))
            && is_sdk_harness(Some("agents_sdk"))
            && !is_sdk_harness(Some("codex-native"))
    );
    assert_eq!(provider_family(Some("codex-native")), Some("openai"));
    assert_eq!(provider_family(Some("native-claude")), Some("anthropic"));
    assert_eq!(provider_family(Some("native-antigravity")), Some("gemini"));
    assert_eq!(provider_family(Some("pi-native")), None);
}

#[test]
fn sparse_projection_and_host_or_harness_transitions_clear_stale_metadata() {
    let path =
        "sessions/SessionConfiguration--HarnessAndHostChangesDoNotBorrowStaleCapabilities.json";
    let fixture = fixture_json(path);
    let detailed = summary(&fixture_fields(path, "base_wire"), None);
    let cases = fixture["cases"].as_array().unwrap();
    let switched = configuration(&cases[0]["fields"], Some(&detailed));
    assert_eq!(
        (switched.models, switched.wrapper, switched.model_override),
        (vec![], None, None)
    );
    let moved = configuration(&cases[1]["fields"], Some(&detailed));
    assert_eq!((moved.host_online, moved.runner_online), (None, None));

    // Sparse projection keeps managed resume, while explicit false or null disables it.
    let resume_fx = fixture_json(
        "sessions/SessionExecutionReadiness--SparseProjectionPreservesManagedResumeButExplicitFalseDisablesIt.json",
    );
    let initial = summary(&resume_fx["base_fields"], None);
    let projected = summary(&resume_fx["cases"][0]["fields"], Some(&initial));
    assert_eq!(
        projected.configuration.as_ref().unwrap().host_resumable,
        Some(true)
    );
    assert_eq!(
        projected
            .configuration
            .as_ref()
            .unwrap()
            .execution_unavailable_reason(),
        None
    );
    let disabled = configuration(&resume_fx["cases"][1]["fields"], Some(&projected));
    assert_eq!(disabled.host_resumable, Some(false));
    assert!(disabled.execution_unavailable_reason().is_some());

    // Explicit null clears resume; changing host clears old liveness.
    let null_fx = fixture_json(
        "sessions/SessionExecutionReadiness--ExplicitNullClearsResumeAndChangingHostsClearsOldLiveness.json",
    );
    let base = summary(&null_fx["base_fields"], None);
    let cleared = configuration(&null_fx["cases"][0]["fields"], Some(&base));
    assert_eq!(cleared.host_resumable, None);
    assert!(cleared.execution_unavailable_reason().is_some());
    let changed_host = configuration(&null_fx["cases"][1]["fields"], Some(&base));
    assert_eq!(
        (changed_host.host_online, changed_host.host_resumable),
        (None, None)
    );
}

#[test]
fn execution_readiness_matrix_and_older_saved_configs() {
    let fixture = fixture_json(
        "sessions/SessionExecutionReadiness--ReadinessUsesExecutionMetadataRatherThanHarnessOrPermissions.json",
    );
    for case in fixture["cases"].as_array().unwrap() {
        let value = summary(&case["fields"], None);
        let available = case["expect_available"].as_bool().unwrap();
        assert_eq!(
            value
                .configuration
                .as_ref()
                .unwrap()
                .execution_unavailable_reason()
                .is_none(),
            available,
            "{}",
            case["label"]
        );
    }

    let legacy_fx = fixture_json(
        "sessions/SessionConfiguration--ConfigurationFlagsDecodeFromOlderSavedConfiguration.json",
    );
    let mut saved = demo_configuration().to_value();
    for key in legacy_fx["remove_keys"].as_array().unwrap() {
        saved.as_object_mut().unwrap().remove(key.as_str().unwrap());
    }
    let restored = SessionConfiguration::from_value(&saved).unwrap();
    assert_eq!(restored.effort_reported, None);
    assert_eq!(
        SessionConfiguration::from_value(&demo_configuration().to_value()),
        Ok(demo_configuration())
    );
    assert!(SessionConfiguration::from_value(&json!({"hostOnline": "yes"})).is_err());
}

#[test]
fn sandbox_launch_tracks_stages_clears_on_completion_or_host_and_round_trips() {
    use crate::sandbox_state::LaunchStage;

    let unbound = json!({"harness": "codex-native", "runner_id": null, "runner_online": false, "host_id": null});
    let with = |status: Value| {
        let mut fields = unbound.clone();
        fields["sandbox_status"] = status;
        fields
    };
    assert!(
        configuration(&unbound, None)
            .execution_unavailable_reason()
            .is_some()
    );
    for stage in [
        "provisioning",
        "action_required",
        "cloning",
        "starting",
        "connecting",
    ] {
        let cfg = configuration(&with(json!({"stage": stage})), None);
        assert_eq!(cfg.sandbox_launching, Some(true));
        assert_eq!(cfg.execution_unavailable_reason(), None);
    }
    let waiting = summary(
        &with(json!({"stage": "action_required", "provider": "example"})),
        None,
    );
    assert_eq!(
        waiting
            .configuration
            .as_ref()
            .unwrap()
            .sandbox_launch
            .as_ref()
            .unwrap()
            .stage,
        LaunchStage::ActionRequired
    );
    // Silent read keeps launch; ready/null/bound host ends it.
    assert!(
        configuration(&unbound, Some(&waiting))
            .sandbox_launch
            .is_some()
    );
    assert_eq!(
        configuration(&with(json!({"stage": "ready"})), Some(&waiting)).sandbox_launch,
        None
    );
    let bound = configuration(
        &json!({"harness": "codex-native", "host_id": "sandbox-1", "host_online": true}),
        Some(&waiting),
    );
    assert_eq!(
        (bound.sandbox_launching, bound.sandbox_launch),
        (None, None)
    );

    let saved = waiting.configuration.unwrap();
    assert_eq!(
        SessionConfiguration::from_value(&saved.to_value()).unwrap(),
        saved
    );
}
