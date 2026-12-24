//! Row-op diff/apply property tests and malformed-op error checks.

use proptest::prelude::*;

use super::{assistant, user};
use crate::reducer::{ChangeSet, Row, RowOp, RowOpError, apply_row_ops, diff_rows};

fn rows(spec: &[(u8, bool)]) -> Vec<Row> {
    let mut seen = std::collections::BTreeSet::new();
    spec.iter()
        .filter(|(id, _)| seen.insert(*id))
        .map(|(id, edited)| {
            let mut row = assistant(&format!("row-{id}"), "text");
            if *edited {
                row.text.push_str(" (edited)");
            }
            row
        })
        .collect()
}

proptest! {
    #[test]
    fn diff_then_apply_reproduces_any_reordering(
        old in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
        new in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
    ) {
        let old = rows(&old);
        let new = rows(&new);
        let ops = diff_rows(&old, &new);
        let mut patched = old;
        apply_row_ops(&mut patched, &ops).expect("ops apply");
        prop_assert_eq!(patched, new);
    }
}

#[test]
fn moves_malformed_ops_and_changeset_extend_semantics() {
    let first = user("a", "A");
    let second = assistant("b", "B");
    assert_eq!(
        diff_rows(
            &[first.clone(), second.clone()],
            &[first.clone(), second.clone()]
        ),
        []
    );
    assert_eq!(
        diff_rows(&[first.clone(), second.clone()], &[second.clone(), first]),
        [
            RowOp::Remove { id: "b".to_owned() },
            RowOp::Insert {
                index: 0,
                row: second
            },
        ]
    );

    let mut list = vec![user("a", "A")];
    assert!(matches!(
        apply_row_ops(
            &mut list,
            &[RowOp::Update {
                index: 0,
                row: user("b", "B")
            }]
        ),
        Err(RowOpError::IdMismatch { .. })
    ));
    assert!(matches!(
        apply_row_ops(
            &mut list,
            &[RowOp::Remove {
                id: "zz".to_owned()
            }]
        ),
        Err(RowOpError::MissingRow { .. })
    ));
    assert!(matches!(
        apply_row_ops(
            &mut list,
            &[RowOp::Insert {
                index: 5,
                row: user("c", "C")
            }]
        ),
        Err(RowOpError::OutOfBounds { .. })
    ));
    assert_eq!(list, [user("a", "A")]);

    let mut earlier = ChangeSet {
        decisions: Some(Vec::new()),
        ..ChangeSet::default()
    };
    earlier.extend(ChangeSet::default());
    let mut empty = ChangeSet::default();
    empty.extend(earlier);
    assert_eq!(empty.decisions, Some(Vec::new()));
}
