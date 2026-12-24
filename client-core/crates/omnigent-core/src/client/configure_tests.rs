//! Session configuration REST tests, ported from `NativeLab`'s `SessionConfigurationTests`.

use std::pin::pin;

use futures::executor::block_on;
use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::SessionError;
use super::sessions::test_support::{summary_of, wire};
use super::test_support::{
    Envelope, Reply, RouteTransport, connected, envelopes, fixture_lines, lines_after_connect,
    live, still_pending,
};
use crate::config::session::{ConfigurationEdit, ConfigurationError};
use crate::reconcile::ConversationSync;

const CONFIG: &str = "sessions/SessionConfiguration--";
const PATH: &str = "/v1/sessions/conv_a";
const MODEL_OPTIONS: &str = "/v1/hosts/demo-host/harnesses/codex-native/model-options";

fn fields() -> Value {
    json!({
        "harness": "codex-native", "agent_id": "clone",
        "labels": {"omnigent.wrapper": "codex-native-ui"},
        "model_override": "sample-balanced", "reasoning_effort": "high", "host_id": "demo-host",
        "host_online": true, "runner_online": true,
        "model_options": [
            {"id": "sample-balanced", "isDefault": true,
             "supportedReasoningEfforts": [{"reasoningEffort": "high"}, {"reasoningEffort": "low"}]},
            {"id": "sample-fast", "supportedReasoningEfforts": [{"reasoningEffort": "low"}]},
        ],
    })
}

fn merged(overrides: &Value) -> Value {
    let mut base = fields();
    for (key, value) in overrides.as_object().unwrap() {
        base[key] = value.clone();
    }
    base
}

fn edit_from(value: &Value) -> ConfigurationEdit {
    ConfigurationEdit::new(summary_of(value, None, true).configuration.unwrap())
}

fn patched(value: &Value) -> Reply {
    Reply::json(200, wire(value, true).to_string())
}

fn stub_session(transport: &RouteTransport, value: &Value) {
    transport.respond(Some("GET"), PATH, None, patched(value));
}

fn claude_fields(mode: &str) -> Value {
    json!({
        "harness": "claude-native", "agent_id": "claude",
        "labels": {"omnigent.wrapper": "claude-code-native-ui", "omnigent.claude_native.permission_mode": mode},
        "host_id": "demo-host", "host_online": true, "runner_online": true,
    })
}

fn switch_script() -> Vec<Envelope> {
    envelopes(&format!(
        "{CONFIG}HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl"
    ))
}

#[test]
fn model_and_effort_patches_order_sentinels_effort_only_and_terminal_reselection() {
    // Ordered model + effort reset uses "default" sentinels separated by a re-read GET.
    let transport = RouteTransport::local();
    transport.script(&format!(
        "{CONFIG}ModelAndEffortPatchAreOrderedAndUseExplicitResetSentinels.jsonl"
    ));
    let core = live(transport);
    let mut edit = edit_from(&fields());
    edit.model = None;
    edit.effort = None;
    let saved = block_on(core.apply_configuration(&edit, "conv_a"))
        .unwrap()
        .configuration
        .unwrap();
    assert_eq!((saved.model_override, saved.effort), (None, None));
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"model_override": "default"}),
            json!({"reasoning_effort": "default"})
        ]
    );
    let lines = core.transport().lines();
    let first_patch = lines.iter().position(|l| l.starts_with("PATCH")).unwrap();
    assert_eq!(lines[first_patch + 1], format!("GET {PATH}"));

    // Effort-only edit skips model patch.
    let transport = RouteTransport::local();
    stub_session(&transport, &fields());
    transport.respond(
        Some("PATCH"),
        PATH,
        None,
        patched(&merged(&json!({"reasoning_effort": "low"}))),
    );
    let core = live(transport);
    let mut edit = edit_from(&fields());
    edit.effort = Some("low".into());
    block_on(core.apply_configuration(&edit, "conv_a")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"reasoning_effort": "low"})]
    );

    // Reselecting saved model/effort after a live terminal switch still patches the runner.
    let snapshot = merged(&json!({"llm_model": "launch-default", "reported_model": "sample-fast"}));
    let transport = RouteTransport::local();
    stub_session(&transport, &merged(&json!({"llm_model": "launch-default"})));
    transport.respond(Some("PATCH"), PATH, None, patched(&snapshot));
    let core = live(transport);
    let mut edit = edit_from(&snapshot);
    assert!(!edit.has_changes());
    edit.select_model(Some("sample-balanced".into()));
    let saved = block_on(core.apply_configuration(&edit, "conv_a")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"model_override": "sample-balanced"})]
    );
    assert_eq!(
        saved.configuration.unwrap().effective_model(),
        Some("sample-fast")
    );

    let initial = merged(&json!({"reported_reasoning_effort": {"value": "low"}}));
    let transport = RouteTransport::local();
    stub_session(&transport, &initial);
    transport.respond(Some("PATCH"), PATH, None, patched(&initial));
    let core = live(transport);
    let mut edit = edit_from(&initial);
    edit.effort_selected = true;
    block_on(core.apply_configuration(&edit, "conv_a")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"reasoning_effort": "high"})]
    );
}

#[test]
fn preconditions_stop_patches_for_invalid_states_or_stale_catalog() {
    let scenarios = envelopes(&format!(
        "{CONFIG}BusyReadOnlyArchivedOfflineAndUnstreamedSessionsNeverPatch.jsonl"
    ));
    let checks: [fn(&SessionError) -> bool; 5] = [
        |e| *e == SessionError::Busy,
        |e| *e == SessionError::ReadOnly,
        |e| *e == SessionError::Archived,
        |e| {
            matches!(
                e,
                SessionError::Configuration(ConfigurationError::Unavailable(_))
            )
        },
        |e| *e == SessionError::Busy,
    ];
    for (scenario, check) in scenarios.iter().zip(checks) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, scenario.reply.clone());
        let core = live(t);
        let mut edit = edit_from(&fields());
        edit.model = Some("sample-fast".into());
        assert!(check(
            &block_on(core.apply_configuration(&edit, "conv_a")).unwrap_err()
        ));
        assert_eq!(core.transport().write_bodies(), Vec::<Value>::new());
    }
    let t = RouteTransport::local();
    t.respond(Some("GET"), PATH, None, scenarios[5].reply.clone());
    let core = connected(t);
    let mut edit = edit_from(&fields());
    edit.model = Some("sample-fast".into());
    assert_eq!(
        block_on(core.apply_configuration(&edit, "conv_a")),
        Err(SessionError::StreamNotReady)
    );

    for scenario in envelopes(&format!(
        "{CONFIG}ChangedSelectionAndRemovedCatalogOptionNeverPatch.jsonl"
    )) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, scenario.reply.clone());
        let core = live(t);
        assert!(block_on(core.apply_configuration(&edit, "conv_a")).is_err());
        assert_eq!(core.transport().write_bodies(), Vec::<Value>::new());
    }
}

#[test]
fn uncertain_partial_unacknowledged_and_mismatched_session_patches_do_not_retry() {
    for (fixture, expected_writes) in [
        (
            "UncertainModelPatchIsNeverRetriedOrFollowedByEffortPatch.jsonl",
            1,
        ),
        ("PartialSuccessRequiresReviewWhenSecondWriteFails.jsonl", 2),
    ] {
        let t = RouteTransport::local();
        t.script(&format!("{CONFIG}{fixture}"));
        let core = live(t);
        let mut edit = edit_from(&fields());
        edit.select_model(Some("sample-fast".into()));
        assert!(matches!(
            block_on(core.apply_configuration(&edit, "conv_a")),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert_eq!(core.transport().write_bodies().len(), expected_writes);
    }

    for pair in envelopes(&format!(
        "{CONFIG}UnacknowledgedAndMalformedMutationSnapshotsAreUncertain.jsonl"
    ))
    .chunks(2)
    {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, pair[0].reply.clone());
        t.respond(Some("PATCH"), PATH, None, pair[1].reply.clone());
        let core = live(t);
        let mut edit = edit_from(&fields());
        edit.select_model(Some("sample-fast".into()));
        assert!(matches!(
            block_on(core.apply_configuration(&edit, "conv_a")),
            Err(SessionError::DeliveryUncertain { .. })
        ));
    }

    // Intervening change between model and effort patches aborts the second patch.
    let t = RouteTransport::local();
    t.enqueue(
        "GET",
        PATH,
        vec![
            patched(&fields()),
            patched(&merged(&json!({"model_override": "someone-elses"}))),
        ],
    );
    t.respond(
        Some("PATCH"),
        PATH,
        None,
        patched(&merged(&json!({"model_override": "sample-fast"}))),
    );
    let core = live(t);
    let mut edit = edit_from(&fields());
    edit.select_model(Some("sample-fast".into()));
    edit.effort = Some("low".into());
    assert!(block_on(core.apply_configuration(&edit, "conv_a")).is_err());
    assert_eq!(core.transport().write_bodies().len(), 1);

    // Acknowledgement naming another session is uncertain; un-dropped reset is uncertain.
    let mut other = wire(&fields(), true);
    other["id"] = json!("conv_b");
    let t = RouteTransport::local();
    stub_session(&t, &fields());
    t.respond(
        Some("PATCH"),
        PATH,
        None,
        Reply::json(200, other.to_string()),
    );
    let core = live(t);
    assert!(matches!(
        block_on(core.apply_configuration(&edit, "conv_a")),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("another session")
    ));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn harness_switch_and_host_preview_isolation_revalidation_and_errors() {
    let baseline = summary_of(&fields(), None, true).configuration.unwrap();
    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl"
    ));
    let core = live(t);
    let saved = block_on(core.switch_harness("target", &baseline, "conv_a")).unwrap();
    assert_eq!(
        saved.configuration.unwrap().harness.as_deref(),
        Some("claude-native")
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"agent_id": "target"})]
    );

    // Unchanged agent acknowledgement is uncertain; offline host blocks before POST.
    let t = RouteTransport::local();
    for env in &switch_script()[..3] {
        t.respond(Some("GET"), &env.path, None, env.reply.clone());
    }
    t.respond(
        Some("POST"),
        "/v1/sessions/conv_a/switch-agent",
        None,
        patched(&fields()),
    );
    assert!(matches!(
        block_on(live(t).switch_harness("target", &baseline, "conv_a")),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    let t = RouteTransport::local();
    for env in &switch_script()[..3] {
        t.respond(Some("GET"), &env.path, None, env.reply.clone());
    }
    t.respond(
        Some("GET"),
        "/v1/hosts",
        None,
        Reply::json(
            200,
            r#"{"hosts":[{"host_id":"demo-host","name":"Host","status":"offline"}]}"#,
        ),
    );
    let core = live(t);
    assert!(matches!(
        block_on(core.switch_harness("target", &baseline, "conv_a")),
        Err(SessionError::Configuration(
            ConfigurationError::Unavailable(_)
        ))
    ));
    assert_eq!(core.transport().write_bodies(), Vec::<Value>::new());

    // Host preview stays scoped to its harness, degrades gracefully on failure, surfaces 401, and revalidates before apply.
    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}HostPreviewStaysSeparateAndCannotFollowAnotherHarness.jsonl"
    ));
    let catalog = block_on(live(t).configuration_catalog("conv_a")).unwrap();
    let mut other_harness = summary_of(&merged(&json!({"model_options": []})), None, true)
        .configuration
        .unwrap();
    assert_eq!(
        catalog
            .configuration_by_adding_model_options(&other_harness)
            .models
            .len(),
        1
    );
    other_harness.harness = Some("claude-native".into());
    assert_eq!(
        catalog
            .configuration_by_adding_model_options(&other_harness)
            .models,
        []
    );

    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}HostPreviewFailureDoesNotHideHarnessCatalog.jsonl"
    ));
    t.enqueue("GET", MODEL_OPTIONS, vec![Reply::json(401, "{}")]);
    let core = live(t);
    let degraded = block_on(core.configuration_catalog("conv_a")).unwrap();
    assert!(degraded.agents.len() == 1 && degraded.model_options_error.is_some());
    assert!(matches!(
        block_on(core.configuration_catalog("conv_a")),
        Err(SessionError::Unauthorized { .. })
    ));

    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}ApplyRevalidatesHostPreviewBeforeAnyWrite.jsonl"
    ));
    let core = live(t);
    let mut edit = edit_from(&merged(&json!({"model_options": []})));
    edit.model = Some("sample-fast".into());
    assert!(matches!(
        block_on(core.apply_configuration(&edit, "conv_a")),
        Err(SessionError::Configuration(_))
    ));
    assert_eq!(core.transport().write_bodies(), Vec::<Value>::new());
}

#[test]
fn concurrent_mutations_and_crossing_events_reject_stale_reads_and_acknowledgements() {
    // Concurrent apply rejects second caller as Busy.
    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}ConcurrentConfigurationMutationIsRejectedBeforeSecondWrite.jsonl"
    ));
    let gate = t.gate("PATCH", PATH);
    let core = live(t);
    let mut edit = edit_from(&merged(&json!({"reasoning_effort": null})));
    edit.select_model(Some("sample-fast".into()));
    let mut first = pin!(core.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(first.as_mut()));
    assert_eq!(
        block_on(core.apply_configuration(&edit, "conv_a")),
        Err(SessionError::Busy)
    );
    gate.open();
    block_on(first).unwrap();

    // Stream event crossing an in-flight PATCH discards stale response and keeps fresh event model.
    let t = RouteTransport::local();
    t.script(&format!(
        "{CONFIG}ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse.jsonl"
    ));
    let gate = t.gate("PATCH", PATH);
    let core = live(t);
    let line = &fixture_lines(
        "sse/SessionConfiguration--ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse--event.jsonl",
    )[0];
    let event = ServerStreamEvent::from_value(line["data"].clone()).unwrap();
    let mut edit = edit_from(&fields());
    edit.select_model(Some("sample-fast".into()));
    let mut op = pin!(core.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(op.as_mut()));
    core.record_stream_event("conv_a", &event);
    gate.open();
    assert!(matches!(
        block_on(op),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(
        core.cached_summary("conv_a")
            .unwrap()
            .configuration
            .unwrap()
            .model_override
            .as_deref(),
        Some("external-model")
    );
}

#[test]
fn crossing_events_reject_stale_snapshots_and_preserve_overlapping_changed_files() {
    // Stream event crossing snapshot read rejects stale snapshot.
    let model_event =
        ServerStreamEvent::from_value(json!({"type": "session.model", "model": "new"})).unwrap();
    let t = RouteTransport::local();
    stub_session(&t, &fields());
    let gate = t.gate("GET", PATH);
    let core = live(t);
    let mut read = pin!(core.configuration_snapshot("conv_a"));
    assert!(still_pending(read.as_mut()));
    core.record_stream_event("conv_a", &model_event);
    gate.open();
    assert_eq!(
        block_on(read),
        Err(SessionError::Configuration(
            ConfigurationError::ChangedElsewhere
        ))
    );

    // Overlapping changed-files refresh keeps its result when a settings save lands mid-flight.
    let t = RouteTransport::local();
    stub_session(&t, &fields());
    t.ok(
        "/v1/sessions/conv_a/items",
        r#"{"data":[],"has_more":false}"#,
    );
    t.respond(
        Some("PATCH"),
        PATH,
        None,
        patched(&merged(&json!({"reasoning_effort": "low"}))),
    );
    t.ok(
        "/v1/sessions/conv_a/resources/environments/default/changes",
        r#"{"entries":[{"path":"src/lib.rs","status":"modified"}]}"#,
    );
    let save_gate = t.gate("PATCH", PATH);
    let changes_gate = t.gate(
        "GET",
        "/v1/sessions/conv_a/resources/environments/default/changes",
    );
    let core = live(t);
    let mut sync = ConversationSync::new("conv_a");
    let req = sync.open_stream();
    block_on(core.hydrate(&mut sync, &req)).unwrap();
    let mut edit = edit_from(&fields());
    edit.effort = Some("low".into());
    let mut save = pin!(core.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(save.as_mut()));
    let refreshed = {
        let mut refresh = pin!(core.refresh_changed_files(&mut sync, "default"));
        assert!(still_pending(refresh.as_mut()));
        save_gate.open();
        block_on(save).unwrap();
        changes_gate.open();
        block_on(refresh)
    };
    assert!(refreshed.is_some());
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn approval_mode_and_smart_routing_enforce_gating_acknowledgements_and_fresh_reads() {
    // Approval mode patches while running, refuses launch-only modes, reports different landing, and re-reads on crossing event.
    let t = RouteTransport::local();
    let mut running = claude_fields("default");
    running["status"] = json!("running");
    let mut landed = claude_fields("acceptEdits");
    landed["status"] = json!("running");
    stub_session(&t, &running);
    t.respond(Some("PATCH"), PATH, None, patched(&landed));
    let core = live(t);
    assert_eq!(
        block_on(core.set_approval_mode("acceptEdits", "conv_a"))
            .unwrap()
            .configuration
            .unwrap()
            .approval_mode
            .as_deref(),
        Some("acceptEdits")
    );
    assert!(matches!(
        block_on(core.set_approval_mode("bypassPermissions", "conv_a")),
        Err(SessionError::Configuration(
            ConfigurationError::Unavailable(_)
        ))
    ));

    let t = RouteTransport::local();
    stub_session(&t, &claude_fields("default"));
    t.respond(Some("PATCH"), PATH, None, patched(&claude_fields("plan")));
    assert_eq!(
        block_on(live(t).set_approval_mode("auto", "conv_a")).unwrap_err(),
        SessionError::Configuration(ConfigurationError::Unavailable(
            "Claude Code stayed in Plan only instead of switching to Auto-approve.".into()
        ))
    );

    let t = RouteTransport::local();
    t.enqueue(
        "GET",
        PATH,
        vec![
            patched(&claude_fields("default")),
            patched(&claude_fields("acceptEdits")),
        ],
    );
    t.respond(
        Some("PATCH"),
        PATH,
        None,
        patched(&claude_fields("default")),
    );
    let gate = t.gate("PATCH", PATH);
    let core = live(t);
    let mut op = pin!(core.set_approval_mode("acceptEdits", "conv_a"));
    assert!(still_pending(op.as_mut()));
    let event =
        ServerStreamEvent::from_value(json!({"type": "session.model", "model": "new"})).unwrap();
    core.record_stream_event("conv_a", &event);
    gate.open();
    assert_eq!(
        block_on(op)
            .unwrap()
            .configuration
            .unwrap()
            .approval_mode
            .as_deref(),
        Some("acceptEdits")
    );

    // Smart routing patches directly, checks acknowledgement, gates on cached read-only / closed stream, and maps 403/404.
    let routed = merged(&json!({"cost_control_mode_override": "on"}));
    let t = RouteTransport::local();
    t.respond(Some("PATCH"), PATH, None, patched(&routed));
    let core = live(t);
    assert_eq!(
        block_on(core.set_smart_routing(true, "conv_a"))
            .unwrap()
            .configuration
            .unwrap()
            .routing_mode
            .as_deref(),
        Some("on")
    );
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"]);
    assert!(matches!(
        block_on(core.set_smart_routing(false, "conv_a")),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    let core = live(RouteTransport::local());
    core.apply_session_rows(vec![wire(&fields(), false)])
        .unwrap();
    assert_eq!(
        block_on(core.set_smart_routing(true, "conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(
        block_on(core.set_smart_routing(true, "conv_b")),
        Err(SessionError::StreamNotReady)
    );
    for (status, expected) in [
        (403, SessionError::ReadOnly),
        (
            404,
            SessionError::SessionNotFound {
                session_id: "conv_a".into(),
            },
        ),
    ] {
        let t = RouteTransport::local();
        t.respond(Some("PATCH"), PATH, None, Reply::json(status, "{}"));
        assert_eq!(
            block_on(live(t).set_smart_routing(true, "conv_a")),
            Err(expected)
        );
    }
}
