//! Pin order: midpoint/renumbering writes, list ordering, sequence reorders, and HTTP patches.

use super::super::sessions::SessionSummary;
use super::super::test_support::prelude::*;
use super::{PinOrderWrite, PinStamp, compare, pin_order_writes, pin_sequence_writes, pin_stamp};
use crate::session_query::{self, SessionFilter};
const NOW: u64 = 1_791_337_307_018;
fn pins(values: &[Option<f64>]) -> Vec<SessionSummary> {
    values
        .iter()
        .enumerate()
        .map(|(i, v)| {
            let mut s = SessionSummary::new(format!("conv_{i}"), "", "");
            (s.is_pinned, s.pin_stamp) = (true, v.as_ref().map(ToString::to_string));
            s
        })
        .collect()
}
fn id_name(tok: &str) -> String {
    if tok.chars().all(|c| c.is_ascii_digit()) {
        format!("conv_{tok}")
    } else {
        tok.to_owned()
    }
}
fn want(spec: &str) -> Vec<PinOrderWrite> {
    spec.split(',')
        .filter(|p| !p.is_empty())
        .map(|p| {
            let (id, k) = p.split_once('=').unwrap();
            PinOrderWrite {
                session_id: id_name(id),
                key: k.parse().unwrap(),
            }
        })
        .collect()
}
fn order(spec: &str) -> Vec<String> {
    spec.split(',').map(id_name).collect()
}

#[test]
fn pin_order_sequence_and_hostile_keys() {
    let t3 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0)]);
    let mv = |rows: &[SessionSummary], f, t, w| {
        assert_eq!(
            pin_order_writes(rows, &id_name(f), &id_name(t), NOW),
            want(w)
        );
    };
    for_cases! { (f, t, w) in { ("2", "1", "2=1500"); ("2", "0", "2=999"); ("0", "2", "0=3001"); ("0", "0", ""); } { mv(&t3, f, t, w); }}
    let n = 1_791_337_307_018.0;
    mv(&pins(&[Some(1000.0); 3]), "2", "1", "2=1001,1=1002");
    mv(
        &pins(&[Some(1000.0), None, None]),
        "0",
        "1",
        "1=1000,0=1001,2=1002",
    );
    mv(
        &pins(&[Some(n), Some(n + 2f64.powi(-12)), Some(5e12)]),
        "2",
        "1",
        &format!("2={},1={}", n + 1.0, n + 2.0),
    );
    let t4 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    eqs! {
        pin_sequence_writes(&t4, &order("0,3,2,1"), NOW) => want("3=1001,2=1002,1=1003");
        pin_sequence_writes(&t4, &order("3,2,0"), NOW) => want("3=1000,1=1001,2=1002,0=1003");
        pin_sequence_writes(&t4, &order("loose,3,3,0"), NOW) => pin_sequence_writes(&t4, &order("3,0"), NOW);
    }
    let hostile = [
        Some(f64::INFINITY),
        Some(f64::NAN),
        Some(f64::MAX),
        Some(-1e308),
        None,
    ];
    for a in hostile {
        for b in hostile {
            let ws = pin_order_writes(&pins(&[a, b, Some(0.0)]), "conv_2", "conv_1", u64::MAX);
            assert!(ws.iter().all(|w| PinStamp::new(w.key).is_some()));
        }
    }
}

#[test]
fn list_order_stamps_and_http_patches() {
    let mut rows = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    for w in pin_order_writes(&rows, "conv_3", "conv_1", NOW) {
        let row = rows.iter_mut().find(|r| r.id == w.session_id).unwrap();
        row.pin_stamp = PinStamp::new(w.key).map(|s| s.label().to_owned());
    }
    let mut odd = SessionSummary::new("odd", "", "");
    (odd.is_pinned, odd.pin_stamp) = (true, Some("soon".into()));
    let mut loose = SessionSummary::new("loose", "", "");
    loose.updated_at = 100;
    rows.extend([odd, loose]);
    let ids: Vec<_> = session_query::matching(&rows, "", SessionFilter::All)
        .into_iter()
        .map(|r| r.id)
        .collect();
    let seed = |spec: &str| {
        let core = core_local();
        for entry in spec.split(' ') {
            let (id, pin) = entry.split_once('=').unwrap();
            let lbl = if pin.is_empty() {
                "{}".into()
            } else {
                format!(r#"{{"omnigent.pinned":"{pin}"}}"#)
            };
            let r = format!(
                r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"labels":{lbl}}}"#
            );
            core.transport()
                .on_ok("PATCH", &format!("/v1/sessions/{id}"), r.clone());
            cache_row(&core, &r);
        }
        core
    };
    let body = |k: &str| json!({"labels": {"omnigent.pinned": k}});
    let c1 = seed("p0=1000 p1=2000 loose=");
    run(c1.move_pin("p1", "p0", NOW)).unwrap();
    run(c1.move_pin("loose", "p1", NOW)).unwrap();
    let c2 = seed("p0=1000 p1=2000 p2=3000");
    run(c2.set_pin_order(&order("p2,p1,p0"), NOW)).unwrap();
    let lines = lines_after_connect(&c2)
        .join(" ")
        .replace("PATCH /v1/sessions/", "");
    asserts! { compare(&rows[0], &rows[4]).is_lt(); }
    chk! { pin_stamp(f64::NAN) => Err(SessionError::DeliveryUncertain { .. }); }
    eqs! {
        (ids.join(" ").as_str(), pin_stamp(2.5).unwrap().label(), lines.as_str()) => ("conv_0 conv_3 conv_1 conv_2 odd loose", "2.5", "p2 p1 p0");
        (c1.transport().write_bodies(), c2.transport().write_bodies()) => (vec![body("999"), body("1500")], vec![body("1000"), body("1001"), body("1002")]);
    }
}
