//! Session configuration REST tests, ported from `NativeLab`'s `SessionConfigurationTests`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::pin::pin;

use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::sessions::SessionSummary;
use super::sessions::test_support::{summary_of, wire};
use super::test_support::{
    RouteTransport, connected, envelopes, fixture_lines, json_str, lines_after_connect, live,
    merge, run, still_pending,
};
use super::{ClientCore, SessionError as E};
use crate::config::session::{ConfigurationEdit, ConfigurationError as CE, SessionConfiguration};
use crate::reconcile::ConversationSync;

type Core = ClientCore<RouteTransport>;

const CONFIG: &str = "sessions/SessionConfiguration--";
const PATH: &str = "/v1/sessions/conv_a";
const MODEL_OPTIONS: &str = "/v1/hosts/demo-host/harnesses/codex-native/model-options";
const BASE: &str = r#"{"harness":"codex-native","agent_id":"clone","labels":{"omnigent.wrapper":"codex-native-ui"},"model_override":"sample-balanced","reasoning_effort":"high","host_id":"demo-host","host_online":true,"runner_online":true,"model_options":[{"id":"sample-balanced","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"low"}]},{"id":"sample-fast","supportedReasoningEfforts":[{"reasoningEffort":"low"}]}]}"#;

fn fields() -> Value {
    json_str(BASE)
}
fn with(extra: &str) -> Value {
    merge(fields(), &json_str(extra))
}
fn edit_from(v: &Value) -> ConfigurationEdit {
    ConfigurationEdit::new(summary_of(v, None, true).configuration.unwrap())
}
fn body_of(v: &Value) -> String {
    wire(v, true).to_string()
}
fn claude(mode: &str) -> Value {
    json_str(&format!(
        r#"{{"harness":"claude-native","agent_id":"claude","labels":{{"omnigent.wrapper":"claude-code-native-ui","omnigent.claude_native.permission_mode":"{mode}"}},"host_id":"demo-host","host_online":true,"runner_online":true}}"#
    ))
}
fn on_pair(get: &Value, patch: &Value) -> Core {
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(get))
        .on_ok("PATCH", PATH, body_of(patch));
    live(t)
}
fn script_t(name: &str) -> RouteTransport {
    let t = RouteTransport::local();
    t.script(&format!("{CONFIG}{name}"));
    t
}
fn apply(c: &Core, e: &ConfigurationEdit) -> Result<SessionSummary, E> {
    run(c.apply_configuration(e, "conv_a"))
}
fn cfg_of(r: Result<SessionSummary, E>) -> SessionConfiguration {
    r.unwrap().configuration.unwrap()
}
const fn is_uncertain<T>(r: &Result<T, E>) -> bool {
    matches!(r, Err(E::DeliveryUncertain { .. }))
}
fn model_ev() -> ServerStreamEvent {
    ServerStreamEvent::from_value(json_str(r#"{"type":"session.model","model":"new"}"#)).unwrap()
}

#[test]
fn model_effort_preconditions_and_uncertain_patches() {
    let c = live(script_t(
        "ModelAndEffortPatchAreOrderedAndUseExplicitResetSentinels.jsonl",
    ));
    let mut edit = edit_from(&fields());
    (edit.model, edit.effort) = (None, None);
    let saved = cfg_of(apply(&c, &edit));
    assert!(saved.model_override.is_none() && saved.effort.is_none());
    let want = r#"[{"model_override":"default"},{"reasoning_effort":"default"}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));

    let sc = envelopes(&format!(
        "{CONFIG}BusyReadOnlyArchivedOfflineAndUnstreamedSessionsNeverPatch.jsonl"
    ));
    let mut edit = edit_from(&fields());
    edit.model = Some("sample-fast".into());
    for (s, check) in sc.iter().zip([
        |e: &E| *e == E::Busy,
        |e: &E| *e == E::ReadOnly,
        |e: &E| *e == E::Archived,
        |e: &E| matches!(e, E::Configuration(CE::Unavailable(_))),
        |e: &E| *e == E::Busy,
    ]) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, s.reply.clone());
        let c = live(t);
        assert!(check(&apply(&c, &edit).unwrap_err()) && c.transport().writes().is_empty());
    }
    let t = RouteTransport::local();
    t.respond(Some("GET"), PATH, None, sc[5].reply.clone());
    assert_eq!(apply(&connected(t), &edit), Err(E::StreamNotReady));

    for s in envelopes(&format!(
        "{CONFIG}ChangedSelectionAndRemovedCatalogOptionNeverPatch.jsonl"
    )) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, s.reply);
        let c = live(t);
        assert!(apply(&c, &edit).is_err() && c.transport().writes().is_empty());
    }
    let mut sel = edit_from(&fields());
    sel.select_model(Some("sample-fast".into()));
    for (fix, writes) in [
        (
            "UncertainModelPatchIsNeverRetriedOrFollowedByEffortPatch.jsonl",
            1,
        ),
        ("PartialSuccessRequiresReviewWhenSecondWriteFails.jsonl", 2),
    ] {
        let c = live(script_t(fix));
        assert!(is_uncertain(&apply(&c, &sel)) && c.transport().writes().len() == writes);
    }
    for pair in envelopes(&format!(
        "{CONFIG}UnacknowledgedAndMalformedMutationSnapshotsAreUncertain.jsonl"
    ))
    .chunks(2)
    {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, pair[0].reply.clone());
        t.respond(Some("PATCH"), PATH, None, pair[1].reply.clone());
        assert!(is_uncertain(&apply(&live(t), &sel)));
    }
}

#[test]
fn harness_switch_host_preview_and_concurrent_events() {
    let base = summary_of(&fields(), None, true).configuration.unwrap();
    let sw = |c: &Core| run(c.switch_harness("target", &base, "conv_a"));
    let c = live(script_t(
        "HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl",
    ));
    assert_eq!(cfg_of(sw(&c)).harness.as_deref(), Some("claude-native"));
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"agent_id":"target"}"#)
    );

    let c = live(script_t(
        "HostPreviewStaysSeparateAndCannotFollowAnotherHarness.jsonl",
    ));
    let cat = run(c.configuration_catalog("conv_a")).unwrap();
    let no_opts = with(r#"{"model_options":[]}"#);
    let mut other = summary_of(&no_opts, None, true).configuration.unwrap();
    assert_eq!(
        cat.configuration_by_adding_model_options(&other)
            .models
            .len(),
        1
    );
    other.harness = Some("claude-native".into());
    assert_eq!(cat.configuration_by_adding_model_options(&other).models, []);

    let t = script_t("HostPreviewFailureDoesNotHideHarnessCatalog.jsonl");
    t.queue("GET", MODEL_OPTIONS, [(401, "{}")]);
    let c = live(t);
    let deg = run(c.configuration_catalog("conv_a")).unwrap();
    assert!(deg.agents.len() == 1 && deg.model_options_error.is_some());
    assert!(matches!(
        run(c.configuration_catalog("conv_a")),
        Err(E::Unauthorized { .. })
    ));

    let c = live(script_t("ApplyRevalidatesHostPreviewBeforeAnyWrite.jsonl"));
    let mut edit = edit_from(&no_opts);
    edit.model = Some("sample-fast".into());
    assert!(
        matches!(apply(&c, &edit), Err(E::Configuration(_))) && c.transport().writes().is_empty()
    );

    let t = script_t("ConcurrentConfigurationMutationIsRejectedBeforeSecondWrite.jsonl");
    let gate = t.gate("PATCH", PATH);
    let c = live(t);
    let mut edit = edit_from(&with(r#"{"reasoning_effort":null}"#));
    edit.select_model(Some("sample-fast".into()));
    let mut first = pin!(c.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(first.as_mut()) && apply(&c, &edit) == Err(E::Busy));
    gate.open();
    run(first).unwrap();

    let f = "ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse.jsonl";
    let t = script_t(f);
    let gate = t.gate("PATCH", PATH);
    let c = live(t);
    let sse = "sse/SessionConfiguration--ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse--event.jsonl";
    let ev = ServerStreamEvent::from_value(fixture_lines(sse)[0]["data"].clone()).unwrap();
    let mut edit = edit_from(&fields());
    edit.select_model(Some("sample-fast".into()));
    let mut op = pin!(c.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(op.as_mut()));
    c.record_stream_event("conv_a", &ev);
    gate.open();
    assert!(is_uncertain(&run(op)));
    assert_eq!(
        c.cached_summary("conv_a")
            .unwrap()
            .configuration
            .unwrap()
            .model_override
            .as_deref(),
        Some("external-model")
    );
}

#[test]
fn approval_mode_smart_routing_and_overlapping_reads() {
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(&fields()))
        .ok(
            "/v1/sessions/conv_a/items",
            r#"{"data":[],"has_more":false}"#,
        )
        .on_ok(
            "PATCH",
            PATH,
            body_of(&with(r#"{"reasoning_effort":"low"}"#)),
        )
        .ok(
            "/v1/sessions/conv_a/resources/environments/default/changes",
            r#"{"entries":[{"path":"src/lib.rs","status":"modified"}]}"#,
        );
    let (save_gate, ch_gate) = (
        t.gate("PATCH", PATH),
        t.gate(
            "GET",
            "/v1/sessions/conv_a/resources/environments/default/changes",
        ),
    );
    let c = live(t);
    let mut sync = ConversationSync::new("conv_a");
    let req = sync.open_stream();
    run(c.hydrate(&mut sync, &req)).unwrap();
    let mut edit = edit_from(&fields());
    edit.effort = Some("low".into());
    let mut save = pin!(c.apply_configuration(&edit, "conv_a"));
    let mut refresh = pin!(c.refresh_changed_files(&mut sync, "default"));
    assert!(still_pending(save.as_mut()) && still_pending(refresh.as_mut()));
    save_gate.open();
    run(save).unwrap();
    ch_gate.open();
    assert!(run(refresh).is_some());

    let mode = |c: &Core, m| run(c.set_approval_mode(m, "conv_a"));
    let route = |c: &Core, s, on| run(c.set_smart_routing(on, s));
    let c = on_pair(
        &merge(claude("default"), &json_str(r#"{"status":"running"}"#)),
        &merge(claude("acceptEdits"), &json_str(r#"{"status":"running"}"#)),
    );
    assert_eq!(
        cfg_of(mode(&c, "acceptEdits")).approval_mode.as_deref(),
        Some("acceptEdits")
    );
    assert!(matches!(
        mode(&c, "bypassPermissions"),
        Err(E::Configuration(CE::Unavailable(_)))
    ));
    assert!(matches!(
        mode(&on_pair(&claude("default"), &claude("plan")), "auto"),
        Err(E::Configuration(CE::Unavailable(_)))
    ));

    let t = RouteTransport::local();
    t.queue_ok(
        "GET",
        PATH,
        [body_of(&claude("default")), body_of(&claude("acceptEdits"))],
    );
    t.on_ok("PATCH", PATH, body_of(&claude("default")));
    let gate = t.gate("PATCH", PATH);
    let c = live(t);
    let mut op = pin!(c.set_approval_mode("acceptEdits", "conv_a"));
    assert!(still_pending(op.as_mut()));
    c.record_stream_event("conv_a", &model_ev());
    gate.open();
    assert_eq!(
        cfg_of(run(op)).approval_mode.as_deref(),
        Some("acceptEdits")
    );

    let t = RouteTransport::local();
    t.on_ok(
        "PATCH",
        PATH,
        body_of(&with(r#"{"cost_control_mode_override":"on"}"#)),
    );
    let c = live(t);
    assert_eq!(
        cfg_of(route(&c, "conv_a", true)).routing_mode.as_deref(),
        Some("on")
    );
    assert_eq!(lines_after_connect(&c), [format!("PATCH {PATH}")]);
    assert!(is_uncertain(&route(&c, "conv_a", false)));
    let mut other = wire(&fields(), true);
    other["id"] = json!("conv_b");
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(&fields()))
        .on_ok("PATCH", PATH, other.to_string());
    assert!(is_uncertain(&apply(&live(t), &edit)));
}
