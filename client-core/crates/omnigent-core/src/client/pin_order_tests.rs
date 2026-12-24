//! Pin order: midpoint/renumbering writes, list ordering, sequence reorders, and HTTP patches.

use futures::executor::block_on;
use serde_json::json;

use super::super::sessions::SessionSummary;
use super::super::test_support::{
    Reply, RouteTransport, cache_row, connected, lines_after_connect,
};
use super::{PinOrderWrite, PinStamp, compare, pin_order_writes, pin_sequence_writes, pin_stamp};
use crate::SessionError;
use crate::session_query::{self, SessionFilter};

const NOW: u64 = 1_791_337_307_018;

fn pins(values: &[Option<f64>]) -> Vec<SessionSummary> {
    values
        .iter()
        .enumerate()
        .map(|(i, v)| SessionSummary {
            is_pinned: true,
            pin_stamp: v.map(|v| v.to_string()),
            ..SessionSummary::new(format!("conv_{i}"), "", "")
        })
        .collect()
}

fn write(id: &str, key: f64) -> PinOrderWrite {
    PinOrderWrite {
        session_id: id.to_owned(),
        key,
    }
}

fn order(ids: &[&str]) -> Vec<String> {
    ids.iter().map(|id| (*id).to_owned()).collect()
}

#[test]
fn pin_order_writes_places_between_neighbours_and_renumbers_when_crowded() {
    let rows = pins(&[Some(1000.0), Some(2000.0), Some(3000.0)]);
    assert_eq!(
        pin_order_writes(&rows, "conv_2", "conv_1", NOW),
        [write("conv_2", 1500.0)]
    );
    assert_eq!(
        pin_order_writes(&rows, "conv_0", "conv_1", NOW),
        [write("conv_0", 2500.0)]
    );
    assert_eq!(
        pin_order_writes(&rows, "conv_2", "conv_0", NOW),
        [write("conv_2", 999.0)]
    );
    assert_eq!(
        pin_order_writes(&rows, "conv_0", "conv_2", NOW),
        [write("conv_0", 3001.0)]
    );
    assert_eq!(
        pin_order_writes(&rows, "new", "conv_1", NOW),
        [write("new", 1500.0)]
    );
    assert_eq!(pin_order_writes(&rows, "conv_0", "conv_0", NOW), []);

    let equal = pins(&[Some(1000.0), Some(1000.0), Some(1000.0)]);
    assert_eq!(
        pin_order_writes(&equal, "conv_2", "conv_1", NOW),
        [write("conv_2", 1001.0), write("conv_1", 1002.0)]
    );
    let missing = pins(&[Some(1000.0), None, None]);
    assert_eq!(
        pin_order_writes(&missing, "conv_0", "conv_1", NOW),
        [
            write("conv_1", 1000.0),
            write("conv_0", 1001.0),
            write("conv_2", 1002.0)
        ]
    );
    let now = 1_791_337_307_018.0;
    assert_eq!(
        pin_order_writes(
            &pins(&[Some(1e20), Some(1e20), Some(1e20)]),
            "conv_2",
            "conv_1",
            NOW
        ),
        [
            write("conv_0", now - 3.0),
            write("conv_2", now - 2.0),
            write("conv_1", now - 1.0)
        ]
    );
    let crowded = pins(&[
        Some(now),
        Some(now + 2f64.powi(-12)),
        Some(5_000_000_000_000.0),
    ]);
    assert_eq!(
        pin_order_writes(&crowded, "conv_2", "conv_1", NOW),
        [write("conv_2", now + 1.0), write("conv_1", now + 2.0)]
    );
}

#[test]
fn list_orders_pins_by_key_and_validates_stamps() {
    let mut rows = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    for w in pin_order_writes(&rows, "conv_3", "conv_1", NOW) {
        let row = rows.iter_mut().find(|r| r.id == w.session_id).unwrap();
        row.pin_stamp = PinStamp::new(w.key).map(|s| s.label().to_owned());
    }
    rows[2].updated_at = 99;
    rows.push(SessionSummary {
        is_pinned: true,
        pin_stamp: Some("soon".into()),
        ..SessionSummary::new("odd", "", "")
    });
    rows.push(SessionSummary {
        updated_at: 100,
        ..SessionSummary::new("loose", "", "")
    });
    let ids: Vec<_> = session_query::matching(&rows, "", SessionFilter::All)
        .into_iter()
        .map(|r| r.id)
        .collect();
    assert_eq!(
        ids,
        ["conv_0", "conv_3", "conv_1", "conv_2", "odd", "loose"]
    );
    assert!(compare(&rows[0], &rows[4]).is_lt());
    assert_eq!(PinStamp::new(1500.5).unwrap().label(), "1500.5");
    assert_eq!(pin_stamp(2.5).unwrap().label(), "2.5");
    assert_eq!(
        pin_stamp(f64::NAN),
        Err(SessionError::DeliveryUncertain {
            detail: "pin key NaN is not finite".to_owned()
        })
    );
}

#[test]
fn pin_sequence_writes_minimal_changes_subset_slots_and_renumbering() {
    let three = pins(&[Some(1000.0), Some(2000.0), Some(3000.0)]);
    assert_eq!(
        pin_sequence_writes(&three, &order(&["conv_2", "conv_0", "conv_1"]), NOW),
        [write("conv_2", 999.0)]
    );
    assert_eq!(
        pin_sequence_writes(&three, &order(&["conv_1", "conv_2", "conv_0"]), NOW),
        [write("conv_0", 3001.0)]
    );
    assert_eq!(
        pin_sequence_writes(&three, &order(&["conv_0", "conv_2", "conv_1"]), NOW),
        [write("conv_2", 1500.0)]
    );
    assert_eq!(
        pin_sequence_writes(&three, &order(&["conv_0", "conv_1", "conv_2"]), NOW),
        []
    );

    let four = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    assert_eq!(
        pin_sequence_writes(
            &four,
            &order(&["conv_0", "conv_3", "conv_2", "conv_1"]),
            NOW
        ),
        [
            write("conv_3", 1001.0),
            write("conv_2", 1002.0),
            write("conv_1", 1003.0)
        ]
    );
    // Hidden `conv_1` keeps its slot; strangers and duplicates are ignored.
    assert_eq!(
        pin_sequence_writes(&four, &order(&["conv_3", "conv_2", "conv_0"]), NOW),
        [
            write("conv_3", 1000.0),
            write("conv_1", 1001.0),
            write("conv_2", 1002.0),
            write("conv_0", 1003.0)
        ]
    );
    assert_eq!(
        pin_sequence_writes(&four, &order(&["loose", "conv_3", "conv_3", "conv_0"]), NOW),
        pin_sequence_writes(&four, &order(&["conv_3", "conv_0"]), NOW)
    );
}

#[test]
fn move_pin_and_set_pin_order_patch_changed_keys() {
    let seed = |entries: &[(&str, &str)]| {
        let transport = RouteTransport::local();
        let rows: Vec<_> = entries.iter().map(|(id, labels)| {
            let row = format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"labels":{labels}}}"#);
            transport.respond(Some("PATCH"), &format!("/v1/sessions/{id}"), None, Reply::json(200, row.clone()));
            row
        }).collect();
        let core = connected(transport);
        for row in &rows {
            cache_row(&core, row);
        }
        core
    };

    let core = seed(&[
        ("p0", r#"{"omnigent.pinned":"1000"}"#),
        ("p1", r#"{"omnigent.pinned":"2000"}"#),
        ("loose", "{}"),
    ]);
    block_on(core.move_pin("p1", "p0", NOW)).unwrap();
    block_on(core.move_pin("loose", "p1", NOW)).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        ["PATCH /v1/sessions/p1", "PATCH /v1/sessions/loose"]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"labels": {"omnigent.pinned": "999"}}),
            json!({"labels": {"omnigent.pinned": "1500"}})
        ]
    );

    let core = seed(&[
        ("p0", r#"{"omnigent.pinned":"1000"}"#),
        ("p1", r#"{"omnigent.pinned":"2000"}"#),
        ("p2", r#"{"omnigent.pinned":"3000"}"#),
    ]);
    block_on(core.set_pin_order(&order(&["p2", "p1", "p0"]), NOW)).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        [
            "PATCH /v1/sessions/p2",
            "PATCH /v1/sessions/p1",
            "PATCH /v1/sessions/p0"
        ]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"labels": {"omnigent.pinned": "1000"}}),
            json!({"labels": {"omnigent.pinned": "1001"}}),
            json!({"labels": {"omnigent.pinned": "1002"}})
        ]
    );
}

#[test]
fn every_write_is_finite_for_hostile_server_keys() {
    let hostile = [
        Some(f64::INFINITY),
        Some(f64::NEG_INFINITY),
        Some(f64::NAN),
        Some(f64::MAX),
        Some(f64::MIN),
        Some(-1e308),
        Some(0.0),
        None,
    ];
    for first in hostile {
        for second in hostile {
            for third in hostile {
                let rows = pins(&[first, second, third]);
                for (from, to) in [
                    ("conv_0", "conv_1"),
                    ("conv_2", "conv_0"),
                    ("conv_2", "conv_1"),
                    ("loose", "conv_0"),
                ] {
                    assert!(
                        pin_order_writes(&rows, from, to, u64::MAX)
                            .iter()
                            .all(|w| PinStamp::new(w.key).is_some())
                    );
                }
            }
        }
    }
}
