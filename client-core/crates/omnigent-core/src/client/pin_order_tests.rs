//! Pin order: midpoint/renumbering writes, list ordering, sequence reorders, and HTTP patches.

use super::super::sessions::SessionSummary;
use super::super::test_support::{
    RouteTransport, cache_row, connected, json_str, lines_after_connect, run,
};
use super::{PinOrderWrite, PinStamp, compare, pin_order_writes, pin_sequence_writes, pin_stamp};
use crate::SessionError;
use crate::session_query::{self, SessionFilter};

const NOW: u64 = 1_791_337_307_018;

fn pins(values: &[Option<f64>]) -> Vec<SessionSummary> {
    let mk = |(i, v): (usize, &Option<f64>)| {
        let mut s = SessionSummary::new(format!("conv_{i}"), "", "");
        (s.is_pinned, s.pin_stamp) = (true, v.as_ref().map(ToString::to_string));
        s
    };
    values.iter().enumerate().map(mk).collect()
}

fn id_name(tok: &str) -> String {
    if tok.chars().all(|c| c.is_ascii_digit()) {
        format!("conv_{tok}")
    } else {
        tok.to_owned()
    }
}

fn want(spec: &str) -> Vec<PinOrderWrite> {
    if spec.is_empty() {
        return Vec::new();
    }
    spec.split(',')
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
fn pin_order_and_sequence_writes_place_and_renumber() {
    let t3 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0)]);
    let mv = |rows: &[SessionSummary], f, t, w| {
        let got = pin_order_writes(rows, &id_name(f), &id_name(t), NOW);
        assert_eq!(got, want(w));
    };
    for (f, t, w) in [
        ("2", "1", "2=1500"),
        ("0", "1", "0=2500"),
        ("2", "0", "2=999"),
        ("0", "2", "0=3001"),
        ("new", "1", "new=1500"),
        ("0", "0", ""),
    ] {
        mv(&t3, f, t, w);
    }
    let n = 1_791_337_307_018.0;
    mv(&pins(&[Some(1000.0); 3]), "2", "1", "2=1001,1=1002");
    let miss = pins(&[Some(1000.0), None, None]);
    mv(&miss, "0", "1", "1=1000,0=1001,2=1002");
    let big = format!("0={},2={},1={}", n - 3.0, n - 2.0, n - 1.0);
    mv(&pins(&[Some(1e20); 3]), "2", "1", &big);
    let tight = pins(&[Some(n), Some(n + 2f64.powi(-12)), Some(5e12)]);
    mv(&tight, "2", "1", &format!("2={},1={}", n + 1.0, n + 2.0));

    let sq = |rows: &[SessionSummary], s, w| {
        assert_eq!(pin_sequence_writes(rows, &order(s), NOW), want(w));
    };
    for (s, w) in [
        ("2,0,1", "2=999"),
        ("1,2,0", "0=3001"),
        ("0,2,1", "2=1500"),
        ("0,1,2", ""),
    ] {
        sq(&t3, s, w);
    }
    let t4 = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    sq(&t4, "0,3,2,1", "3=1001,2=1002,1=1003");
    // Hidden `conv_1` keeps its slot; strangers and duplicates are ignored.
    sq(&t4, "3,2,0", "3=1000,1=1001,2=1002,0=1003");
    let a = pin_sequence_writes(&t4, &order("loose,3,3,0"), NOW);
    assert_eq!(a, pin_sequence_writes(&t4, &order("3,0"), NOW));
}

#[test]
fn list_order_stamps_and_http_patches() {
    let mut rows = pins(&[Some(1000.0), Some(2000.0), Some(3000.0), Some(4000.0)]);
    for w in pin_order_writes(&rows, "conv_3", "conv_1", NOW) {
        let row = rows.iter_mut().find(|r| r.id == w.session_id).unwrap();
        row.pin_stamp = PinStamp::new(w.key).map(|s| s.label().to_owned());
    }
    rows[2].updated_at = 99;
    let mut odd = SessionSummary::new("odd", "", "");
    (odd.is_pinned, odd.pin_stamp) = (true, Some("soon".into()));
    let mut loose = SessionSummary::new("loose", "", "");
    loose.updated_at = 100;
    rows.extend([odd, loose]);
    let matched = session_query::matching(&rows, "", SessionFilter::All);
    let ids: Vec<_> = matched.iter().map(|r| r.id.as_str()).collect();
    assert_eq!(ids.join(" "), "conv_0 conv_3 conv_1 conv_2 odd loose");
    assert!(compare(&rows[0], &rows[4]).is_lt());
    assert_eq!(PinStamp::new(1500.5).unwrap().label(), "1500.5");
    assert_eq!(pin_stamp(2.5).unwrap().label(), "2.5");
    let detail = "pin key NaN is not finite".to_owned();
    let bad = SessionError::DeliveryUncertain { detail };
    assert_eq!(pin_stamp(f64::NAN), Err(bad));
    let seed = |spec: &str| {
        let core = connected(RouteTransport::local());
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
    let body = |k: &str| json_str(&format!(r#"{{"labels":{{"omnigent.pinned":"{k}"}}}}"#));
    let lines = |c| {
        lines_after_connect(c)
            .join(" ")
            .replace("PATCH /v1/sessions/", "")
    };
    let core = seed("p0=1000 p1=2000 loose=");
    run(core.move_pin("p1", "p0", NOW)).unwrap();
    run(core.move_pin("loose", "p1", NOW)).unwrap();
    assert_eq!(lines(&core), "p1 loose");
    assert_eq!(core.transport().write_bodies(), [body("999"), body("1500")]);
    let core = seed("p0=1000 p1=2000 p2=3000");
    run(core.set_pin_order(&order("p2,p1,p0"), NOW)).unwrap();
    assert_eq!(lines(&core), "p2 p1 p0");
    let bodies = core.transport().write_bodies();
    assert_eq!(bodies, ["1000", "1001", "1002"].map(body));
}

#[test]
fn hostile_server_keys_produce_finite_writes() {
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
    let pairs = [
        ("conv_0", "conv_1"),
        ("conv_2", "conv_0"),
        ("conv_2", "conv_1"),
        ("loose", "conv_0"),
    ];
    for a in hostile {
        for b in hostile {
            for c in hostile {
                let rows = pins(&[a, b, c]);
                for (f, t) in pairs {
                    let ws = pin_order_writes(&rows, f, t, u64::MAX);
                    assert!(ws.iter().all(|w| PinStamp::new(w.key).is_some()));
                }
            }
        }
    }
}
