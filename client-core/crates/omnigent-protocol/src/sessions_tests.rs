//! Session list/snapshot wire decoding, sparse `Field` semantics, cursor progression,
//! session families, fixture sweeps, and recorded snapshots.

use serde_json::json;

use super::*;
use crate::page::PageCursorError;
use crate::test_support::{all_fixtures, fixture, fixture_lines, response};

fn snapshot(value: Value) -> SessionSnapshot {
    let text = value.to_string();
    SessionSnapshot::from_value(value).unwrap_or_else(|error| panic!("{text}: {error}"))
}

#[test]
fn permissions_pending_inputs_unknown_status_and_strict_decode_errors() {
    let exchanges = fixture_lines(
        "sessions/LocalServerSessionClient--PermissionCapabilitiesAndProviderFailureMetadata.jsonl",
    );
    let session = snapshot(response(&exchanges[0]));
    let perms = session.permissions();
    assert!(!perms.is_read_only() && perms.can_rename() && perms.can_pin() && !perms.can_archive());
    assert_eq!(
        (&session.status, session.failure_message()),
        (&SessionStatus::Failed, Some("Sign in again"))
    );
    assert!(SessionPermissions { level: None }.is_read_only());
    assert!(SessionPermissions { level: Some(4) }.can_archive());

    let waiting = snapshot(response(&fixture(
        "sessions/LocalServerSessionClient--ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json",
    )));
    assert_eq!(
        (
            waiting.status,
            waiting.pending_elicitations[0].elicitation_id.as_str()
        ),
        (SessionStatus::Waiting, "pending_1")
    );
    let with_input = snapshot(json!({"id": "s", "status": "running", "created_at": 1,
        "pending_inputs": [{"pending_id": "p1", "content": [{"type": "input_text", "text": "hi"}]}]}));
    assert_eq!(
        content::visible_text(&with_input.pending_inputs[0].content),
        "hi"
    );

    // List rows omit snapshot-only fields; unknown statuses stay verbatim.
    let row = SessionListItem::from_value(json!({
        "id": "conv_a", "status": "paused", "created_at": 1, "model_override": null, "pending_elicitations": []
    }))
    .unwrap();
    assert_eq!(
        row.status,
        SessionStatus::Unknown {
            value: "paused".to_owned()
        }
    );
    let encoded = serde_json::to_value(&row).unwrap();
    assert!(
        encoded.get("model_override").is_none() && encoded.get("pending_elicitations").is_none()
    );

    for bad in [
        json!({"status": "idle", "created_at": 1}),
        json!({"id": "", "status": "idle", "created_at": 1}),
        json!({"id": "s", "status": "idle", "created_at": "1"}),
        json!({"id": "s", "status": "idle", "created_at": 1, "permission_level": "4"}),
    ] {
        assert!(
            SessionListItem::from_value(bad.clone()).is_err()
                && SessionSnapshot::from_value(bad).is_err()
        );
    }
    assert!(SessionSnapshot::from_value(json!({"id": "s", "status": "idle", "created_at": 1, "pending_elicitations": [{"elicitation_id": "", "params": {}}]})).is_err());

    for (body, expected) in [
        (
            json!({"data": [], "has_more": true}),
            Err(PageCursorError::MissingCursor),
        ),
        (
            json!({"data": [], "has_more": true, "last_id": "same"}),
            Err(PageCursorError::RepeatedCursor {
                cursor: "same".to_owned(),
            }),
        ),
        (
            json!({"data": [], "has_more": false, "last_id": "same"}),
            Ok(None),
        ),
    ] {
        assert_eq!(
            SessionList::from_value(body)
                .unwrap()
                .next_cursor(Some("same")),
            expected
        );
    }
}

#[test]
fn sparse_field_absent_preserves_and_explicit_null_clears_configuration() {
    let vector = fixture(
        "sessions/SessionConfiguration--PartialListProjectionPreservesConfigurationButExplicitNullClearsIt.json",
    );
    let detailed = snapshot(vector["base_wire"].clone());
    let mut model = detailed.model_override.value().cloned();
    let mut effort = detailed.reasoning_effort.value().cloned();
    let mut options = detailed.model_options.value().cloned();
    let mut host_online = detailed.host_online.value().copied();
    let mut harness = detailed.harness.value().cloned();

    let case = |fields: &Value| {
        let mut wire = json!({"id": "conv_a", "status": "idle", "created_at": 1});
        wire.as_object_mut()
            .unwrap()
            .extend(fields.as_object().unwrap().clone());
        snapshot(wire)
    };
    let cases = vector["cases"].as_array().unwrap();

    let absent = case(&cases[0]["fields"]);
    assert!(absent.model_override.is_absent() && absent.model_options.is_absent());
    absent.model_override.apply_to(&mut model);
    absent.model_options.apply_to(&mut options);
    assert_eq!(model.as_deref(), Some("sample-balanced"));

    let cleared = case(&cases[1]["fields"]);
    assert_eq!(
        (&cleared.model_override, &cleared.model_options),
        (&Field::Null, &Field::Present(vec![]))
    );
    cleared.model_override.apply_to(&mut model);
    cleared.reasoning_effort.apply_to(&mut effort);
    cleared.model_options.apply_to(&mut options);
    cleared.host_online.apply_to(&mut host_online);
    cleared.harness.apply_to(&mut harness);
    assert_eq!(
        (model, effort, options, host_online, harness.as_deref()),
        (None, None, Some(vec![]), Some(false), Some("codex-native"))
    );
}

#[test]
fn session_families_and_page_boundary_selection() {
    let pages = fixture_lines(
        "sessions/SessionFamilies--ExpandedPagesAppendMembersAfterTheirBoundary.jsonl",
    );
    let first = SessionList::from_value(response(&pages[0])).unwrap();
    assert!(first.data[0].family.is_absent());
    let family = first.data[1].family.value().unwrap();
    assert!(family.pinned && !family.nests("conv_lead") && family.nests("conv_peer"));
    assert_eq!(first.selected_rows(|row| &row.id), 2);
    let second = SessionList::from_value(response(&pages[1])).unwrap();
    assert_eq!(
        (
            second.selected_rows(|row| &row.id),
            second.next_cursor(Some("conv_lead"))
        ),
        (2, Ok(None))
    );

    let frames = fixture_lines("sessions/SessionFamilies--UpdatesRowsReportFamilyOrNull.jsonl");
    let row0 = SessionListItem::from_value(frames[0]["message"]["items"][0].clone()).unwrap();
    let row1 = SessionListItem::from_value(frames[1]["message"]["items"][0].clone()).unwrap();
    assert!(row0.family.value().is_some() && row1.family == Field::Null);
    let snap = snapshot(response(&fixture(
        "sessions/SessionFamilies--SnapshotCarriesFamily.json",
    )));
    assert_eq!(snap.family.value(), row0.family.value());
    assert!(
        SessionSnapshot::from_value(
            json!({"id": "s", "status": "idle", "created_at": 1, "family": {"pinned": true}})
        )
        .is_err()
    );

    let legacy = SessionList::from_value(json!({
        "data": [{"id": "a", "status": "idle", "created_at": 1}, {"id": "b", "status": "idle", "created_at": 1}],
        "has_more": true, "last_id": "a", "page_boundary": null
    }))
    .unwrap();
    assert_eq!(legacy.selected_rows(|row| &row.id), 1);
}

#[test]
fn every_session_payload_in_every_fixture_decodes() {
    let mut rows = 0;
    let mut snapshots = 0;
    let skip = [
        "MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess",
        "UnacknowledgedAndMalformedMutationSnapshotsAreUncertain",
    ];
    for (path, values) in all_fixtures() {
        if skip.iter().any(|s| path.contains(s)) || path.starts_with("manifest/") {
            continue;
        }
        for value in values {
            let req_path = value
                .pointer("/request/path")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let method = value
                .pointer("/request/method")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let status = value.get("status").and_then(Value::as_u64).unwrap_or(0);
            let body = value.get("response").cloned().unwrap_or(Value::Null);
            if (200..300).contains(&status) && body.is_object() {
                let segs: Vec<&str> = req_path.trim_start_matches('/').split('/').collect();
                if req_path.ends_with("/v1/sessions") && method == "GET" {
                    rows += SessionList::from_value(body)
                        .unwrap_or_else(|e| panic!("{path}: {e}"))
                        .data
                        .len();
                } else if matches!(segs.as_slice(), [.., "v1", "sessions", _])
                    && matches!(method, "GET" | "PATCH")
                {
                    SessionSnapshot::from_value(body).unwrap_or_else(|e| panic!("{path}: {e}"));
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
                    SessionListItem::from_value(item.clone())
                        .unwrap_or_else(|e| panic!("{path}: {e}"));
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
    let list = SessionList::from_value(response(&fixture("sessions/recorded-sessions-list.json")))
        .unwrap();
    insta::assert_json_snapshot!("recorded-sessions-list", list);
    let session = snapshot(response(&fixture(
        "sessions/recorded-session-get-no-items.json",
    )));
    insta::assert_json_snapshot!("recorded-session-get-no-items", session);
    let after_turn = snapshot(response(&fixture(
        "items/recorded-session-snapshot-after-turn.json",
    )));
    insta::assert_json_snapshot!("recorded-session-snapshot-after-turn", after_turn);
    let rows: Vec<SessionListItem> = fixture_lines("sessions/recorded-updates-ws.jsonl")
        .into_iter()
        .filter(|frame| frame["direction"] == "recv")
        .filter_map(|frame| frame["message"]["items"].as_array().cloned())
        .flatten()
        .map(|row| SessionListItem::from_value(row).unwrap())
        .collect();
    insta::assert_json_snapshot!("recorded-updates-ws-rows", rows);
}
