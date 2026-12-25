//! A workflow's steps laid out as a graph (`web/src/lib/workflowGraphLayout.ts`).

use std::collections::{BTreeMap, BTreeSet};

use crate::macros::{build, methods, pub_structs};
use crate::session_journal::PlanStep;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct StepNode { pub id: String, pub number: u32, pub row: u32, pub half_column: u32 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct StepEdge { pub from: String, pub to: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct StepsLayout { pub nodes: Vec<StepNode>, pub edges: Vec<StepEdge>, pub rows: u32, pub columns: u32 }
}

fn row_of<'a>(
    id: &'a str,
    by_id: &BTreeMap<&'a str, &'a PlanStep>,
    rows: &mut BTreeMap<&'a str, u32>,
    visiting: &mut BTreeSet<&'a str>,
) -> u32 {
    if let Some(&row) = rows.get(id) {
        return row;
    }
    if !visiting.insert(id) {
        return 0;
    }
    let mut row = 0;
    if let Some(step) = by_id.get(id) {
        for dep in &step.depends_on {
            if let Some((key, _)) = by_id.get_key_value(dep.as_str()) {
                row = row.max(row_of(key, by_id, rows, visiting).saturating_add(1));
            }
        }
    }
    visiting.remove(id);
    rows.insert(id, row);
    row
}

/// Lays `steps` out: steps that can run at once share a row, rows keep the workflow's order and are centered, and an edge another path already implies is left out.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "layout_workflow_steps"))]
pub fn layout_steps(steps: &[PlanStep]) -> StepsLayout {
    let by_id: BTreeMap<&str, &PlanStep> = steps.iter().map(|s| (s.id.as_str(), s)).collect();
    let (mut rows, mut visiting, mut members) = (
        BTreeMap::new(),
        BTreeSet::new(),
        BTreeMap::<u32, Vec<&PlanStep>>::new(),
    );
    for s in steps {
        row_of(&s.id, &by_id, &mut rows, &mut visiting);
    }
    for s in steps {
        members
            .entry(rows.get(s.id.as_str()).copied().unwrap_or(0))
            .or_default()
            .push(s);
    }
    let widest = members.values().map(Vec::len).max().unwrap_or(0);
    let mut nodes = Vec::new();
    for (&row, row_steps) in &members {
        let offset = widest.saturating_sub(row_steps.len());
        for (slot, s) in row_steps.iter().enumerate() {
            let number = steps
                .iter()
                .position(|c| c.id == s.id)
                .map_or(0, |i| i.saturating_add(1));
            nodes.push(build! { StepNode { id: s.id.clone(), number: u32::try_from(number).unwrap_or(u32::MAX), row, half_column: u32::try_from(offset.saturating_add(slot.saturating_mul(2))).unwrap_or(u32::MAX) } });
        }
    }
    nodes.sort_by_key(|n| n.number);
    build! { StepsLayout { nodes, edges: reduced_edges(steps, &by_id), rows: u32::try_from(members.len()).unwrap_or(u32::MAX), columns: u32::try_from(widest).unwrap_or(u32::MAX) } }
}

methods! {
    fn reduced_edges(steps: &[PlanStep], by_id: &BTreeMap<&str, &PlanStep>) -> Vec<StepEdge> {
        let mut deps: BTreeMap<&str, BTreeSet<&str>> = steps.iter().map(|s| (s.id.as_str(), s.depends_on.iter().map(String::as_str).filter(|id| by_id.contains_key(id) && *id != s.id).collect())).collect();
        let snap = deps.clone();
        for (&id, direct) in &mut deps {
            for &dep in snap.get(id).into_iter().flatten() {
                let (mut pending, mut visited) = (direct.iter().copied().filter(|o| *o != dep).collect::<Vec<_>>(), BTreeSet::from([id]));
                while let Some(cur) = pending.pop() {
                    if cur == dep { direct.remove(dep); break; }
                    if visited.insert(cur) && let Some(next) = snap.get(cur) { pending.extend(next.iter().copied()); }
                }
            }
        }
        let mut edges = Vec::new();
        for s in steps {
            let Some(kept) = deps.get(s.id.as_str()) else { continue; };
            let mut drawn = BTreeSet::new();
            for dep in &s.depends_on {
                if kept.contains(dep.as_str()) && drawn.insert(dep.as_str()) { edges.push(StepEdge { from: dep.clone(), to: s.id.clone() }); }
            }
        }
        edges
    }
}
