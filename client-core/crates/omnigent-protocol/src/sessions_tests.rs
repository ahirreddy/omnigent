//! Session list/snapshot wire decoding, sparse `Field` semantics, cursor progression,
//! session families, fixture sweeps, and recorded snapshots.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::Field;
use crate::page::PageCursorError;
use crate::test_support::{
    all_fixtures, asserts, chk, eqs, fixture, fixture_lines, parse_json, response,
};
const LSC: &str = "sessions/LocalServerSessionClient--";
const FAM: &str = "sessions/SessionFamilies--";
fn snapshot(value: Value) -> SessionSnapshot {
    let text = value.to_string();
    SessionSnapshot::from_value(value).unwrap_or_else(|e| panic!("{text}: {e}"))
}
fn snap_fix(path: &str) -> SessionSnapshot {
    snapshot(response(&fixture(path)))
}

#[test]
fn permissions_pending_inputs_unknown_status_and_strict_decode_errors() {
    let snap = snapshot(response(
        &fixture_lines(&format!(
            "{LSC}PermissionCapabilitiesAndProviderFailureMetadata.jsonl"
        ))[0],
    ));
    let perms = snap.permissions();
    let waiting = snap_fix(&format!(
        "{LSC}ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json"
    ));
    let with_in = snapshot(parse_json(
        r#"{"id":"s","status":"running","created_at":1,"pending_inputs":[{"pending_id":"p1","content":[{"type":"input_text","text":"hi"}]}]}"#,
    ));
    let row = SessionListItem::from_value(parse_json(r#"{"id":"conv_a","status":"paused","created_at":1,"model_override":null,"pending_elicitations":[]}"#)).unwrap();
    let enc = serde_json::to_value(&row).unwrap();
    for bad in [
        r#"{"status":"idle","created_at":1}"#,
        r#"{"id":"","status":"idle","created_at":1}"#,
        r#"{"id":"s","status":"idle","created_at":"1"}"#,
        r#"{"id":"s","status":"idle","created_at":1,"permission_level":"4"}"#,
    ] {
        let value = parse_json(bad);
        assert!(
            SessionListItem::from_value(value.clone()).is_err()
                && SessionSnapshot::from_value(value).is_err()
        );
    }
    let cur = |raw| {
        SessionList::from_value(parse_json(raw))
            .unwrap()
            .next_cursor(Some("same"))
            .map(|c| c.map(str::to_owned))
    };
    asserts! {
        !perms.is_read_only(); perms.can_rename(); perms.can_pin(); !perms.can_archive();
        SessionPermissions { level: None }.is_read_only(); SessionPermissions { level: Some(4) }.can_archive();
        enc.get("model_override").is_none(); enc.get("pending_elicitations").is_none();
        SessionSnapshot::from_value(parse_json(r#"{"id":"s","status":"idle","created_at":1,"pending_elicitations":[{"elicitation_id":"","params":{}}]}"#)).is_err();
    }
    chk! { row.status => SessionStatus::Unknown { value } if value == "paused"; }
    eqs! {
        (&snap.status, snap.failure_message(), &waiting.status, waiting.pending_elicitations[0].elicitation_id.as_str()) => (&SessionStatus::Failed, Some("Sign in again"), &SessionStatus::Waiting, "pending_1");
        content::visible_text(&with_in.pending_inputs[0].content) => "hi";
        (cur(r#"{"data":[],"has_more":true}"#), cur(r#"{"data":[],"has_more":true,"last_id":"same"}"#), cur(r#"{"data":[],"has_more":false,"last_id":"same"}"#)) => (Err(PageCursorError::MissingCursor), Err(PageCursorError::RepeatedCursor { cursor: "same".into() }), Ok(None));
    }
}

#[test]
fn sparse_field_absent_preserves_and_explicit_null_clears_configuration() {
    let vec = fixture(
        "sessions/SessionConfiguration--PartialListProjectionPreservesConfigurationButExplicitNullClearsIt.json",
    );
    let base = snapshot(vec["base_wire"].clone());
    let (mut model, mut effort, mut options, mut online, mut harness) = (
        base.model_override.value().cloned(),
        base.reasoning_effort.value().cloned(),
        base.model_options.value().cloned(),
        base.host_online.value().copied(),
        base.harness.value().cloned(),
    );
    let case = |index: usize| {
        let mut wire = parse_json(r#"{"id":"conv_a","status":"idle","created_at":1}"#);
        wire.as_object_mut()
            .unwrap()
            .extend(vec["cases"][index]["fields"].as_object().unwrap().clone());
        snapshot(wire)
    };
    let absent = case(0);
    asserts! { absent.model_override.is_absent(); absent.model_options.is_absent(); }
    absent.model_override.apply_to(&mut model);
    absent.model_options.apply_to(&mut options);
    let kept = model.clone();
    let cleared = case(1);
    let (clr_m, clr_o) = (
        cleared.model_override.clone(),
        cleared.model_options.clone(),
    );
    cleared.model_override.apply_to(&mut model);
    cleared.reasoning_effort.apply_to(&mut effort);
    cleared.model_options.apply_to(&mut options);
    cleared.host_online.apply_to(&mut online);
    cleared.harness.apply_to(&mut harness);
    asserts! { model.is_none(); effort.is_none(); }
    eqs! {
        (kept.as_deref(), clr_m, clr_o) => (Some("sample-balanced"), Field::Null, Field::Present(Vec::new()));
        (options, online, harness.as_deref()) => (Some(Vec::new()), Some(false), Some("codex-native"));
    }
}

#[test]
fn session_families_and_page_boundary_selection() {
    let pages = fixture_lines(&format!(
        "{FAM}ExpandedPagesAppendMembersAfterTheirBoundary.jsonl"
    ));
    let (first, second) = (
        SessionList::from_value(response(&pages[0])).unwrap(),
        SessionList::from_value(response(&pages[1])).unwrap(),
    );
    let fam = first.data[1].family.value().unwrap();
    let frames = fixture_lines(&format!("{FAM}UpdatesRowsReportFamilyOrNull.jsonl"));
    let r0 = SessionListItem::from_value(frames[0]["message"]["items"][0].clone()).unwrap();
    let r1 = SessionListItem::from_value(frames[1]["message"]["items"][0].clone()).unwrap();
    let snap = snap_fix(&format!("{FAM}SnapshotCarriesFamily.json"));
    let legacy = SessionList::from_value(parse_json(r#"{"data":[{"id":"a","status":"idle","created_at":1},{"id":"b","status":"idle","created_at":1}],"has_more":true,"last_id":"a","page_boundary":null}"#)).unwrap();
    asserts! {
        first.data[0].family.is_absent(); fam.pinned; !fam.nests("conv_lead"); fam.nests("conv_peer");
        r0.family.value().is_some(); SessionSnapshot::from_value(parse_json(r#"{"id":"s","status":"idle","created_at":1,"family":{"pinned":true}}"#)).is_err();
    }
    eqs! {
        (first.selected_rows(|r| &r.id), second.selected_rows(|r| &r.id), second.next_cursor(Some("conv_lead")), legacy.selected_rows(|r| &r.id)) => (2, 2, Ok(None), 1);
        (r1.family, snap.family.value()) => (Field::Null, r0.family.value());
    }
}

#[test]
fn every_session_payload_in_every_fixture_decodes() {
    fn ptr<'a>(value: &'a Value, pointer: &str) -> &'a str {
        value
            .pointer(pointer)
            .and_then(Value::as_str)
            .unwrap_or_default()
    }
    let (mut rows, mut snapshots) = (0, 0);
    let skip = [
        "MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess",
        "UnacknowledgedAndMalformedMutationSnapshotsAreUncertain",
    ];
    for (path, values) in all_fixtures() {
        if skip.iter().any(|s| path.contains(s)) || path.starts_with("manifest/") {
            continue;
        }
        for value in values {
            let (req, method, status, body) = (
                ptr(&value, "/request/path"),
                ptr(&value, "/request/method"),
                value
                    .get("status")
                    .and_then(Value::as_u64)
                    .unwrap_or_default(),
                value.get("response").cloned().unwrap_or_default(),
            );
            if (200..300).contains(&status) && body.is_object() {
                let segs: Vec<&str> = req.trim_start_matches('/').split('/').collect();
                if req.ends_with("/v1/sessions") && method == "GET" {
                    rows += SessionList::from_value(body).unwrap().data.len();
                } else if matches!(segs.as_slice(), [.., "v1", "sessions", _])
                    && matches!(method, "GET" | "PATCH")
                {
                    SessionSnapshot::from_value(body).unwrap();
                    snapshots += 1;
                }
            }
            if let Some(Value::Object(msg)) = value.get("message")
                && matches!(
                    msg.get("type").and_then(Value::as_str),
                    Some("snapshot" | "changed")
                )
            {
                for item in msg.get("items").and_then(Value::as_array).unwrap() {
                    SessionListItem::from_value(item.clone()).unwrap();
                    rows += 1;
                }
            }
        }
    }
    assert!(
        rows > 50 && snapshots > 30,
        "{rows} rows, {snapshots} snapshots"
    );
}

#[test]
fn recorded_sessions_snapshot() {
    insta::assert_json_snapshot!(
        "recorded-sessions-list",
        SessionList::from_value(response(&fixture("sessions/recorded-sessions-list.json")))
            .unwrap()
    );
    insta::assert_json_snapshot!(
        "recorded-session-get-no-items",
        snap_fix("sessions/recorded-session-get-no-items.json")
    );
    insta::assert_json_snapshot!(
        "recorded-session-snapshot-after-turn",
        snap_fix("items/recorded-session-snapshot-after-turn.json")
    );
    let ws: Vec<_> = fixture_lines("sessions/recorded-updates-ws.jsonl")
        .into_iter()
        .filter(|f| f["direction"] == "recv")
        .flat_map(|f| {
            f["message"]["items"]
                .as_array()
                .cloned()
                .unwrap_or_default()
        })
        .map(|r| SessionListItem::from_value(r).unwrap())
        .collect();
    insta::assert_json_snapshot!("recorded-updates-ws-rows", ws);
}
