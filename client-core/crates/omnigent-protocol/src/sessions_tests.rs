//! Session list/snapshot wire decoding, sparse `Field` semantics, cursor progression,
//! session families, fixture sweeps, and recorded snapshots.

use super::*;
use crate::Field;
use crate::page::PageCursorError;
use crate::test_support::{all_fixtures, fixture, fixture_lines, parse_json, response};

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
    let fixture_path = format!("{LSC}PermissionCapabilitiesAndProviderFailureMetadata.jsonl");
    let snap = snapshot(response(&fixture_lines(&fixture_path)[0]));
    let perms = snap.permissions();
    assert!(!perms.is_read_only() && perms.can_rename() && perms.can_pin() && !perms.can_archive());
    assert!(
        snap.status == SessionStatus::Failed && snap.failure_message() == Some("Sign in again")
    );
    assert!(SessionPermissions { level: None }.is_read_only());
    assert!(SessionPermissions { level: Some(4) }.can_archive());
    let waiting_path = format!(
        "{LSC}ConversationPageLoadsMetadataAndLatestHistoryWithIncreasingRevisions--session.json"
    );
    let waiting = snap_fix(&waiting_path);
    assert_eq!(waiting.status, SessionStatus::Waiting);
    assert_eq!(waiting.pending_elicitations[0].elicitation_id, "pending_1");
    let raw_in = r#"{"id":"s","status":"running","created_at":1,"pending_inputs":[{"pending_id":"p1","content":[{"type":"input_text","text":"hi"}]}]}"#;
    let with_in = snapshot(parse_json(raw_in));
    assert_eq!(
        content::visible_text(&with_in.pending_inputs[0].content),
        "hi"
    );
    let raw_row = r#"{"id":"conv_a","status":"paused","created_at":1,"model_override":null,"pending_elicitations":[]}"#;
    let row = SessionListItem::from_value(parse_json(raw_row)).unwrap();
    let enc = serde_json::to_value(&row).unwrap();
    assert!(matches!(row.status, SessionStatus::Unknown { value } if value == "paused"));
    assert!(enc.get("model_override").is_none() && enc.get("pending_elicitations").is_none());
    for bad in [
        r#"{"status":"idle","created_at":1}"#,
        r#"{"id":"","status":"idle","created_at":1}"#,
        r#"{"id":"s","status":"idle","created_at":"1"}"#,
        r#"{"id":"s","status":"idle","created_at":1,"permission_level":"4"}"#,
    ] {
        let value = parse_json(bad);
        assert!(SessionListItem::from_value(value.clone()).is_err());
        assert!(SessionSnapshot::from_value(value).is_err());
    }
    let bad_el = r#"{"id":"s","status":"idle","created_at":1,"pending_elicitations":[{"elicitation_id":"","params":{}}]}"#;
    assert!(SessionSnapshot::from_value(parse_json(bad_el)).is_err());
    let cur = |raw| {
        SessionList::from_value(parse_json(raw))
            .unwrap()
            .next_cursor(Some("same"))
            .map(|cursor| cursor.map(str::to_owned))
    };
    let rep = PageCursorError::RepeatedCursor {
        cursor: "same".into(),
    };
    assert_eq!(
        cur(r#"{"data":[],"has_more":true}"#),
        Err(PageCursorError::MissingCursor)
    );
    assert_eq!(
        cur(r#"{"data":[],"has_more":true,"last_id":"same"}"#),
        Err(rep)
    );
    assert_eq!(
        cur(r#"{"data":[],"has_more":false,"last_id":"same"}"#),
        Ok(None)
    );
}

#[test]
fn sparse_field_absent_preserves_and_explicit_null_clears_configuration() {
    let path = "sessions/SessionConfiguration--PartialListProjectionPreservesConfigurationButExplicitNullClearsIt.json";
    let vec = fixture(path);
    let base = snapshot(vec["base_wire"].clone());
    let mut model = base.model_override.value().cloned();
    let mut effort = base.reasoning_effort.value().cloned();
    let mut options = base.model_options.value().cloned();
    let mut online = base.host_online.value().copied();
    let mut harness = base.harness.value().cloned();
    let case = |index: usize| {
        let mut wire = parse_json(r#"{"id":"conv_a","status":"idle","created_at":1}"#);
        let extra = vec["cases"][index]["fields"].as_object().unwrap().clone();
        wire.as_object_mut().unwrap().extend(extra);
        snapshot(wire)
    };
    let absent = case(0);
    assert!(absent.model_override.is_absent() && absent.model_options.is_absent());
    absent.model_override.apply_to(&mut model);
    absent.model_options.apply_to(&mut options);
    assert_eq!(model.as_deref(), Some("sample-balanced"));
    let cleared = case(1);
    assert_eq!(cleared.model_override, Field::Null);
    assert_eq!(cleared.model_options, Field::Present(Vec::new()));
    cleared.model_override.apply_to(&mut model);
    cleared.reasoning_effort.apply_to(&mut effort);
    cleared.model_options.apply_to(&mut options);
    cleared.host_online.apply_to(&mut online);
    cleared.harness.apply_to(&mut harness);
    assert!(model.is_none() && effort.is_none() && options == Some(Vec::new()));
    assert!(online == Some(false) && harness.as_deref() == Some("codex-native"));
}

#[test]
fn session_families_and_page_boundary_selection() {
    let fp = format!("{FAM}ExpandedPagesAppendMembersAfterTheirBoundary.jsonl");
    let pages = fixture_lines(&fp);
    let first = SessionList::from_value(response(&pages[0])).unwrap();
    let fam = first.data[1].family.value().unwrap();
    assert!(first.data[0].family.is_absent() && fam.pinned);
    assert!(!fam.nests("conv_lead") && fam.nests("conv_peer"));
    let second = SessionList::from_value(response(&pages[1])).unwrap();
    assert!(first.selected_rows(|r| &r.id) == 2 && second.selected_rows(|r| &r.id) == 2);
    assert_eq!(second.next_cursor(Some("conv_lead")), Ok(None));
    let frames = fixture_lines(&format!("{FAM}UpdatesRowsReportFamilyOrNull.jsonl"));
    let r0 = SessionListItem::from_value(frames[0]["message"]["items"][0].clone()).unwrap();
    let r1 = SessionListItem::from_value(frames[1]["message"]["items"][0].clone()).unwrap();
    let snap = snap_fix(&format!("{FAM}SnapshotCarriesFamily.json"));
    assert!(r0.family.value().is_some() && r1.family == Field::Null);
    assert_eq!(snap.family.value(), r0.family.value());
    let bad = parse_json(r#"{"id":"s","status":"idle","created_at":1,"family":{"pinned":true}}"#);
    assert!(SessionSnapshot::from_value(bad).is_err());
    let raw = r#"{"data":[{"id":"a","status":"idle","created_at":1},{"id":"b","status":"idle","created_at":1}],"has_more":true,"last_id":"a","page_boundary":null}"#;
    let legacy = SessionList::from_value(parse_json(raw)).unwrap();
    assert_eq!(legacy.selected_rows(|r| &r.id), 1);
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
            let (req, method) = (ptr(&value, "/request/path"), ptr(&value, "/request/method"));
            let status = value
                .get("status")
                .and_then(Value::as_u64)
                .unwrap_or_default();
            let body = value.get("response").cloned().unwrap_or_default();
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
    let raw = response(&fixture("sessions/recorded-sessions-list.json"));
    let list = SessionList::from_value(raw).unwrap();
    insta::assert_json_snapshot!("recorded-sessions-list", list);
    let no_items = snap_fix("sessions/recorded-session-get-no-items.json");
    insta::assert_json_snapshot!("recorded-session-get-no-items", no_items);
    let after = snap_fix("items/recorded-session-snapshot-after-turn.json");
    insta::assert_json_snapshot!("recorded-session-snapshot-after-turn", after);
    let mut ws = Vec::new();
    for f in fixture_lines("sessions/recorded-updates-ws.jsonl") {
        if f["direction"] == "recv"
            && let Some(items) = f["message"]["items"].as_array()
        {
            for r in items {
                ws.push(SessionListItem::from_value(r.clone()).unwrap());
            }
        }
    }
    insta::assert_json_snapshot!("recorded-updates-ws-rows", ws);
}
