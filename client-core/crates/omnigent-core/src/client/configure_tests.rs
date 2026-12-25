//! Session configuration REST tests, ported from `NativeLab`'s `SessionConfigurationTests`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::sessions::SessionSummary;
use super::sessions::test_support::{summary_of, wire};
use super::test_support::{
    RouteTransport, connected, envelopes, fixture_lines, json_str, lines_after_connect, live,
    merge, run, still_pending,
};
use super::{ClientCore, SessionError as E};
use crate::config::session::{ConfigurationEdit, ConfigurationError as CE, SessionConfiguration};
use crate::reconcile::ConversationSync;
use crate::testing::{asserts, chk, eqs};
use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};
use std::pin::pin;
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
    let tu = RouteTransport::local();
    tu.respond(Some("GET"), PATH, None, sc[5].reply.clone());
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
    asserts! { saved.model_override.is_none(); saved.effort.is_none(); }
    eqs! {
        Value::Array(c.transport().write_bodies()) => json_str(r#"[{"model_override":"default"},{"reasoning_effort":"default"}]"#);
        apply(&connected(tu), &edit) => Err(E::StreamNotReady);
    }
}

#[test]
fn harness_switch_host_preview_and_concurrent_events() {
    let base = summary_of(&fields(), None, true).configuration.unwrap();
    let c1 = live(script_t(
        "HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl",
    ));
    let sw_h = cfg_of(run(c1.switch_harness("target", &base, "conv_a"))).harness;
    let c2 = live(script_t(
        "HostPreviewStaysSeparateAndCannotFollowAnotherHarness.jsonl",
    ));
    let cat = run(c2.configuration_catalog("conv_a")).unwrap();
    let no_opts = with(r#"{"model_options":[]}"#);
    let mut other = summary_of(&no_opts, None, true).configuration.unwrap();
    let opt_len = cat
        .configuration_by_adding_model_options(&other)
        .models
        .len();
    other.harness = Some("claude-native".into());
    let t3 = script_t("HostPreviewFailureDoesNotHideHarnessCatalog.jsonl");
    t3.queue("GET", MODEL_OPTIONS, [(401, "{}")]);
    let c3 = live(t3);
    let (deg, cat401) = (
        run(c3.configuration_catalog("conv_a")).unwrap(),
        run(c3.configuration_catalog("conv_a")),
    );
    let c4 = live(script_t("ApplyRevalidatesHostPreviewBeforeAnyWrite.jsonl"));
    let mut e4 = edit_from(&no_opts);
    e4.model = Some("sample-fast".into());
    let r4 = apply(&c4, &e4);
    let t5 = script_t("ConcurrentConfigurationMutationIsRejectedBeforeSecondWrite.jsonl");
    let g5 = t5.gate("PATCH", PATH);
    let c5 = live(t5);
    let mut e5 = edit_from(&with(r#"{"reasoning_effort":null}"#));
    e5.select_model(Some("sample-fast".into()));
    let mut first = pin!(c5.apply_configuration(&e5, "conv_a"));
    asserts! { still_pending(first.as_mut()); apply(&c5, &e5) == Err(E::Busy); }
    g5.open();
    run(first).unwrap();
    let t6 = script_t("ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse.jsonl");
    let g6 = t6.gate("PATCH", PATH);
    let c6 = live(t6);
    let ev = ServerStreamEvent::from_value(fixture_lines("sse/SessionConfiguration--ChangedEventDuringMutationUsesFreshAcknowledgementNotStaleResponse--event.jsonl")[0]["data"].clone()).unwrap();
    let mut e6 = edit_from(&fields());
    e6.select_model(Some("sample-fast".into()));
    let mut op = pin!(c6.apply_configuration(&e6, "conv_a"));
    assert!(still_pending(op.as_mut()));
    c6.record_stream_event("conv_a", &ev);
    g6.open();
    asserts! {
        cat.configuration_by_adding_model_options(&other).models.is_empty();
        deg.agents.len() == 1; deg.model_options_error.is_some(); c4.transport().writes().is_empty(); is_uncertain(&run(op));
    }
    chk! { cat401 => Err(E::Unauthorized { .. }); r4 => Err(E::Configuration(_)); }
    eqs! {
        (sw_h.as_deref(), c1.transport().last_body(), opt_len) => (Some("claude-native"), json_str(r#"{"agent_id":"target"}"#), 1);
        c6.cached_summary("conv_a").unwrap().configuration.unwrap().model_override.as_deref() => Some("external-model");
    }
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
    let (mut save, mut refresh) = (
        pin!(c.apply_configuration(&edit, "conv_a")),
        pin!(c.refresh_changed_files(&mut sync, "default")),
    );
    asserts! { still_pending(save.as_mut()); still_pending(refresh.as_mut()); }
    save_gate.open();
    run(save).unwrap();
    ch_gate.open();
    let mode = |c: &Core, m| run(c.set_approval_mode(m, "conv_a"));
    let cm = on_pair(
        &merge(claude("default"), &json_str(r#"{"status":"running"}"#)),
        &merge(claude("acceptEdits"), &json_str(r#"{"status":"running"}"#)),
    );
    let tr = RouteTransport::local();
    tr.queue_ok(
        "GET",
        PATH,
        [body_of(&claude("default")), body_of(&claude("acceptEdits"))],
    );
    tr.on_ok("PATCH", PATH, body_of(&claude("default")));
    let gate = tr.gate("PATCH", PATH);
    let cr = live(tr);
    let mut op = pin!(cr.set_approval_mode("acceptEdits", "conv_a"));
    assert!(still_pending(op.as_mut()));
    cr.record_stream_event("conv_a", &model_ev());
    gate.open();
    let ts = RouteTransport::local();
    ts.on_ok(
        "PATCH",
        PATH,
        body_of(&with(r#"{"cost_control_mode_override":"on"}"#)),
    );
    let cs = live(ts);
    let rt_on = cfg_of(run(cs.set_smart_routing(true, "conv_a"))).routing_mode;
    let lines = lines_after_connect(&cs);
    let mut other = wire(&fields(), true);
    other["id"] = json!("conv_b");
    let to = RouteTransport::local();
    to.on_ok("GET", PATH, body_of(&fields()))
        .on_ok("PATCH", PATH, other.to_string());
    asserts! { run(refresh).is_some(); is_uncertain(&run(cs.set_smart_routing(false, "conv_a"))); is_uncertain(&apply(&live(to), &edit)); }
    chk! {
        mode(&cm, "bypassPermissions") => Err(E::Configuration(CE::Unavailable(_)));
        mode(&on_pair(&claude("default"), &claude("plan")), "auto") => Err(E::Configuration(CE::Unavailable(_)));
    }
    eqs! {
        (cfg_of(mode(&cm, "acceptEdits")).approval_mode.as_deref(), cfg_of(run(op)).approval_mode.as_deref()) => (Some("acceptEdits"), Some("acceptEdits"));
        (rt_on.as_deref(), lines) => (Some("on"), vec![format!("PATCH {PATH}")]);
    }
}
