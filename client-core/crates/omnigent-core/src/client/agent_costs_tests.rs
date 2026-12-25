//! Agent costs pagination and label formatting.

use super::AgentCost;
use crate::client::test_support::prelude::*;
const PATH: &str = "/v1/sessions/conv_a/agent_costs";

#[test]
fn cost_labels_and_paginated_costs_with_404_fallback() {
    for_cases! { (cost_usd, estimated_cost_usd, want) in {
        (Some(0.42), None, Some("$0.42")); (Some(0.004), None, Some("<$0.01"));
        (Some(0.0), None, Some("$0.00")); (None, Some(0.1), Some("~$0.10")); (None, None, None);
    } { assert_eq!(AgentCost { id: "conv_b".into(), cost_usd, estimated_cost_usd }.label().as_deref(), want); }}
    let c = core_queue(
        "GET",
        PATH,
        [
            (
                200,
                r#"{"object":"list","data":[{"id":"conv_a","cost_usd":1.5,"estimated_cost_usd":null}],"has_more":true,"last_id":"conv_a"}"#,
            ),
            (
                200,
                r#"{"object":"list","data":[{"id":"conv_b","cost_usd":null,"estimated_cost_usd":0.2}],"has_more":false,"last_id":"conv_b"}"#,
            ),
            (404, r#"{"detail":"Not Found"}"#),
        ],
    );
    let costs = run(c.agent_costs("conv_a")).unwrap().expect("supported");
    let reqs = c.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| path_of(r) == PATH).collect();
    eqs! {
        (costs.iter().map(|x| x.id.as_str()).collect::<Vec<_>>(), costs[1].estimated_cost_usd, run(c.agent_costs("conv_a")).unwrap()) => (vec!["conv_a", "conv_b"], Some(0.2), None);
        (query_value(reads[0], "limit").as_deref(), query_value(reads[1], "after").as_deref()) => (Some("1000"), Some("conv_a"));
    }
}
