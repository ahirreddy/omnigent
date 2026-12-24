//! Session configuration REST tests, ported from `NativeLab`'s `SessionConfigurationTests`.

use std::pin::pin;

use omnigent_protocol::{FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::sessions::SessionSummary;
use super::sessions::test_support::{summary_of, wire};
use super::test_support::{
    Envelope, RouteTransport, connected, envelopes, fixture_lines, json_str, lines_after_connect,
    live, merge, run, still_pending,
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
    let raw = format!(
        r#"{{"harness":"claude-native","agent_id":"claude","labels":{{"omnigent.wrapper":"claude-code-native-ui","omnigent.claude_native.permission_mode":"{mode}"}},"host_id":"demo-host","host_online":true,"runner_online":true}}"#
    );
    json_str(&raw)
}
fn on_pair(get: &Value, patch: &Value) -> Core {
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(get));
    t.on_ok("PATCH", PATH, body_of(patch));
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
    let raw = json_str(r#"{"type":"session.model","model":"new"}"#);
    ServerStreamEvent::from_value(raw).unwrap()
}
fn switch_script() -> Vec<Envelope> {
    let name = format!("{CONFIG}HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl");
    envelopes(&name)
}

#[test]
fn model_and_effort_patches_order_sentinels_effort_only_and_terminal_reselection() {
    let f = "ModelAndEffortPatchAreOrderedAndUseExplicitResetSentinels.jsonl";
    let c = live(script_t(f));
    let mut edit = edit_from(&fields());
    (edit.model, edit.effort) = (None, None);
    let saved = cfg_of(apply(&c, &edit));
    assert!(saved.model_override.is_none() && saved.effort.is_none());
    let want = r#"[{"model_override":"default"},{"reasoning_effort":"default"}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    let lines = c.transport().lines();
    let idx = lines.iter().position(|l| l.starts_with("PATCH")).unwrap();
    assert_eq!(lines[idx + 1], format!("GET {PATH}"));
    let c = on_pair(&fields(), &with(r#"{"reasoning_effort":"low"}"#));
    let mut edit = edit_from(&fields());
    edit.effort = Some("low".into());
    apply(&c, &edit).unwrap();
    let eff = json_str(r#"{"reasoning_effort":"low"}"#);
    assert_eq!(c.transport().last_body(), eff);
    let snap = with(r#"{"llm_model":"launch-default","reported_model":"sample-fast"}"#);
    let c = on_pair(&with(r#"{"llm_model":"launch-default"}"#), &snap);
    let mut edit = edit_from(&snap);
    assert!(!edit.has_changes());
    edit.select_model(Some("sample-balanced".into()));
    let cfg = cfg_of(apply(&c, &edit));
    assert_eq!(cfg.effective_model(), Some("sample-fast"));
    let ov = json_str(r#"{"model_override":"sample-balanced"}"#);
    assert_eq!(c.transport().last_body(), ov);
    let init = with(r#"{"reported_reasoning_effort":{"value":"low"}}"#);
    let c = on_pair(&init, &init);
    let mut edit = edit_from(&init);
    edit.effort_selected = true;
    apply(&c, &edit).unwrap();
    let high = json_str(r#"{"reasoning_effort":"high"}"#);
    assert_eq!(c.transport().last_body(), high);
}

#[test]
fn preconditions_and_uncertain_partial_mismatched_patches_do_not_retry() {
    let pre = format!("{CONFIG}BusyReadOnlyArchivedOfflineAndUnstreamedSessionsNeverPatch.jsonl");
    let sc = envelopes(&pre);
    let checks: [fn(&E) -> bool; 5] = [
        |e| *e == E::Busy,
        |e| *e == E::ReadOnly,
        |e| *e == E::Archived,
        |e| matches!(e, E::Configuration(CE::Unavailable(_))),
        |e| *e == E::Busy,
    ];
    let mut edit = edit_from(&fields());
    edit.model = Some("sample-fast".into());
    for (s, check) in sc.iter().zip(checks) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, s.reply.clone());
        let c = live(t);
        assert!(check(&apply(&c, &edit).unwrap_err()));
        assert_eq!(c.transport().writes(), []);
    }
    let t = RouteTransport::local();
    t.respond(Some("GET"), PATH, None, sc[5].reply.clone());
    assert_eq!(apply(&connected(t), &edit), Err(E::StreamNotReady));
    let stale = format!("{CONFIG}ChangedSelectionAndRemovedCatalogOptionNeverPatch.jsonl");
    for s in envelopes(&stale) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, s.reply);
        let c = live(t);
        assert!(apply(&c, &edit).is_err());
        assert_eq!(c.transport().writes(), []);
    }
    let mut sel = edit_from(&fields());
    sel.select_model(Some("sample-fast".into()));
    let f1 = "UncertainModelPatchIsNeverRetriedOrFollowedByEffortPatch.jsonl";
    let f2 = "PartialSuccessRequiresReviewWhenSecondWriteFails.jsonl";
    for (fix, writes) in [(f1, 1), (f2, 2)] {
        let c = live(script_t(fix));
        assert!(is_uncertain(&apply(&c, &sel)) && c.transport().writes().len() == writes);
    }
    let unack = format!("{CONFIG}UnacknowledgedAndMalformedMutationSnapshotsAreUncertain.jsonl");
    for pair in envelopes(&unack).chunks(2) {
        let t = RouteTransport::local();
        t.respond(Some("GET"), PATH, None, pair[0].reply.clone());
        t.respond(Some("PATCH"), PATH, None, pair[1].reply.clone());
        assert!(is_uncertain(&apply(&live(t), &sel)));
    }
    let t = RouteTransport::local();
    let changed = body_of(&with(r#"{"model_override":"someone-elses"}"#));
    let fast = body_of(&with(r#"{"model_override":"sample-fast"}"#));
    t.queue_ok("GET", PATH, [body_of(&fields()), changed]);
    t.on_ok("PATCH", PATH, fast);
    let c = live(t);
    sel.effort = Some("low".into());
    assert!(apply(&c, &sel).is_err() && c.transport().writes().len() == 1);
    let mut other = wire(&fields(), true);
    other["id"] = json!("conv_b");
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(&fields()));
    t.on_ok("PATCH", PATH, other.to_string());
    let err = apply(&live(t), &sel);
    assert!(
        matches!(err, Err(E::DeliveryUncertain { detail }) if detail.contains("another session"))
    );
}

#[test]
fn harness_switch_and_host_preview_isolation_revalidation_and_errors() {
    let base = summary_of(&fields(), None, true).configuration.unwrap();
    let sw = |c: &Core| run(c.switch_harness("target", &base, "conv_a"));
    let f = "HarnessSwitchRetainsSessionAndChecksTargetAcknowledgement.jsonl";
    let c = live(script_t(f));
    assert_eq!(cfg_of(sw(&c)).harness.as_deref(), Some("claude-native"));
    let target = json_str(r#"{"agent_id":"target"}"#);
    assert_eq!(c.transport().last_body(), target);
    let load_gets = || {
        let t = RouteTransport::local();
        for env in &switch_script()[..3] {
            t.respond(Some("GET"), &env.path, None, env.reply.clone());
        }
        t
    };
    let t = load_gets();
    let sw_p = "/v1/sessions/conv_a/switch-agent";
    t.on_ok("POST", sw_p, body_of(&fields()));
    assert!(is_uncertain(&sw(&live(t))));
    let t = load_gets();
    let off = r#"{"hosts":[{"host_id":"demo-host","name":"Host","status":"offline"}]}"#;
    t.on_ok("GET", "/v1/hosts", off);
    let c = live(t);
    assert!(matches!(sw(&c), Err(E::Configuration(CE::Unavailable(_)))));
    assert_eq!(c.transport().writes(), []);
    let f = "HostPreviewStaysSeparateAndCannotFollowAnotherHarness.jsonl";
    let c = live(script_t(f));
    let cat = run(c.configuration_catalog("conv_a")).unwrap();
    let no_opts = with(r#"{"model_options":[]}"#);
    let mut other = summary_of(&no_opts, None, true).configuration.unwrap();
    let added = cat.configuration_by_adding_model_options(&other);
    assert_eq!(added.models.len(), 1);
    other.harness = Some("claude-native".into());
    assert_eq!(cat.configuration_by_adding_model_options(&other).models, []);
    let t = script_t("HostPreviewFailureDoesNotHideHarnessCatalog.jsonl");
    t.queue("GET", MODEL_OPTIONS, [(401, "{}")]);
    let c = live(t);
    let deg = run(c.configuration_catalog("conv_a")).unwrap();
    assert!(deg.agents.len() == 1 && deg.model_options_error.is_some());
    let unauth = run(c.configuration_catalog("conv_a"));
    assert!(matches!(unauth, Err(E::Unauthorized { .. })));
    let c = live(script_t("ApplyRevalidatesHostPreviewBeforeAnyWrite.jsonl"));
    let mut edit = edit_from(&no_opts);
    edit.model = Some("sample-fast".into());
    assert!(matches!(apply(&c, &edit), Err(E::Configuration(_))));
    assert_eq!(c.transport().writes(), []);
}

#[test]
fn concurrent_mutations_crossing_events_and_overlapping_changed_files() {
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
    let cached = c.cached_summary("conv_a").unwrap().configuration.unwrap();
    assert_eq!(cached.model_override.as_deref(), Some("external-model"));
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(&fields()));
    let gate = t.gate("GET", PATH);
    let c = live(t);
    let mut read = pin!(c.configuration_snapshot("conv_a"));
    assert!(still_pending(read.as_mut()));
    c.record_stream_event("conv_a", &model_ev());
    gate.open();
    assert_eq!(run(read), Err(E::Configuration(CE::ChangedElsewhere)));
    let changes = "/v1/sessions/conv_a/resources/environments/default/changes";
    let t = RouteTransport::local();
    t.on_ok("GET", PATH, body_of(&fields()));
    let items = "/v1/sessions/conv_a/items";
    t.ok(items, r#"{"data":[],"has_more":false}"#);
    let low = body_of(&with(r#"{"reasoning_effort":"low"}"#));
    t.on_ok("PATCH", PATH, low);
    let ch_body = r#"{"entries":[{"path":"src/lib.rs","status":"modified"}]}"#;
    t.ok(changes, ch_body);
    let (save_gate, ch_gate) = (t.gate("PATCH", PATH), t.gate("GET", changes));
    let c = live(t);
    let mut sync = ConversationSync::new("conv_a");
    let req = sync.open_stream();
    run(c.hydrate(&mut sync, &req)).unwrap();
    let mut edit = edit_from(&fields());
    edit.effort = Some("low".into());
    let mut save = pin!(c.apply_configuration(&edit, "conv_a"));
    assert!(still_pending(save.as_mut()));
    let mut refresh = pin!(c.refresh_changed_files(&mut sync, "default"));
    assert!(still_pending(refresh.as_mut()));
    save_gate.open();
    run(save).unwrap();
    ch_gate.open();
    assert!(run(refresh).is_some());
}

#[test]
fn approval_mode_and_smart_routing_enforce_gating_acknowledgements_and_fresh_reads() {
    let mode = |c: &Core, m| run(c.set_approval_mode(m, "conv_a"));
    let route = |c: &Core, s, on| run(c.set_smart_routing(on, s));
    let run_s = merge(claude("default"), &json_str(r#"{"status":"running"}"#));
    let landed = merge(claude("acceptEdits"), &json_str(r#"{"status":"running"}"#));
    let c = on_pair(&run_s, &landed);
    let cfg = cfg_of(mode(&c, "acceptEdits"));
    assert_eq!(cfg.approval_mode.as_deref(), Some("acceptEdits"));
    let bypass = mode(&c, "bypassPermissions");
    assert!(matches!(bypass, Err(E::Configuration(CE::Unavailable(_)))));
    let c = on_pair(&claude("default"), &claude("plan"));
    let msg = "Claude Code stayed in Plan only instead of switching to Auto-approve.";
    let want = Err(E::Configuration(CE::Unavailable(msg.into())));
    assert_eq!(mode(&c, "auto"), want);
    let t = RouteTransport::local();
    let gets = [body_of(&claude("default")), body_of(&claude("acceptEdits"))];
    t.queue_ok("GET", PATH, gets);
    t.on_ok("PATCH", PATH, body_of(&claude("default")));
    let gate = t.gate("PATCH", PATH);
    let c = live(t);
    let mut op = pin!(c.set_approval_mode("acceptEdits", "conv_a"));
    assert!(still_pending(op.as_mut()));
    c.record_stream_event("conv_a", &model_ev());
    gate.open();
    let cfg = cfg_of(run(op));
    assert_eq!(cfg.approval_mode.as_deref(), Some("acceptEdits"));
    let t = RouteTransport::local();
    let on_b = body_of(&with(r#"{"cost_control_mode_override":"on"}"#));
    t.on_ok("PATCH", PATH, on_b);
    let c = live(t);
    let cfg = cfg_of(route(&c, "conv_a", true));
    assert_eq!(cfg.routing_mode.as_deref(), Some("on"));
    assert_eq!(lines_after_connect(&c), [format!("PATCH {PATH}")]);
    assert!(is_uncertain(&route(&c, "conv_a", false)));
    let c = live(RouteTransport::local());
    c.apply_session_rows(vec![wire(&fields(), false)]).unwrap();
    assert_eq!(route(&c, "conv_a", true), Err(E::ReadOnly));
    assert_eq!(route(&c, "conv_b", true), Err(E::StreamNotReady));
    let nf = E::SessionNotFound {
        session_id: "conv_a".into(),
    };
    for (status, want) in [(403, E::ReadOnly), (404, nf)] {
        let t = RouteTransport::local();
        t.on("PATCH", PATH, status, "{}");
        assert_eq!(route(&live(t), "conv_a", true), Err(want));
    }
}
