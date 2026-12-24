//! Agent costs pagination and label formatting.

use futures::executor::block_on;

use super::AgentCost;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value};

const PATH: &str = "/v1/sessions/conv_a/agent_costs";

#[test]
fn cost_label_formats_actual_sub_cent_and_estimated_amounts() {
    let label = |cost_usd, estimated_cost_usd| {
        AgentCost {
            id: "conv_b".into(),
            cost_usd,
            estimated_cost_usd,
        }
        .label()
    };
    assert_eq!(label(Some(0.42), None).as_deref(), Some("$0.42"));
    assert_eq!(label(Some(0.004), None).as_deref(), Some("<$0.01"));
    assert_eq!(label(Some(0.0), None).as_deref(), Some("$0.00"));
    assert_eq!(label(None, Some(0.1)).as_deref(), Some("~$0.10"));
    assert_eq!(label(None, None), None);
}

#[test]
fn agent_costs_paginate_and_return_none_on_404() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        PATH,
        vec![
            Reply::json(200, r#"{"object":"list","data":[{"id":"conv_a","cost_usd":1.5,"estimated_cost_usd":null}],"has_more":true,"last_id":"conv_a"}"#),
            Reply::json(200, r#"{"object":"list","data":[{"id":"conv_b","cost_usd":null,"estimated_cost_usd":0.2}],"has_more":false,"last_id":"conv_b"}"#),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
        ],
    );
    let costs = block_on(core.agent_costs("conv_a"))
        .unwrap()
        .expect("supported");
    assert_eq!(
        costs.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
        ["conv_a", "conv_b"]
    );
    assert_eq!(costs[1].estimated_cost_usd, Some(0.2));
    let reads: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == PATH)
        .collect();
    assert_eq!(
        (
            query_value(&reads[0], "limit").as_deref(),
            query_value(&reads[1], "after").as_deref()
        ),
        (Some("1000"), Some("conv_a"))
    );
    assert_eq!(block_on(core.agent_costs("conv_a")).unwrap(), None);
}
