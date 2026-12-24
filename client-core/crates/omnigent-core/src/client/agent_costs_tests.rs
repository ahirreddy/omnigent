//! Agent costs pagination and label formatting.

use super::AgentCost;
use crate::client::test_support::{RouteTransport, connected, path_of, query_value, run};

const PATH: &str = "/v1/sessions/conv_a/agent_costs";

#[test]
fn cost_labels_and_paginated_costs_with_404_fallback() {
    let cases = [
        (Some(0.42), None, Some("$0.42")),
        (Some(0.004), None, Some("<$0.01")),
        (Some(0.0), None, Some("$0.00")),
        (None, Some(0.1), Some("~$0.10")),
        (None, None, None),
    ];
    for (cost_usd, estimated_cost_usd, expected) in cases {
        let cost = AgentCost {
            id: "conv_b".into(),
            cost_usd,
            estimated_cost_usd,
        };
        assert_eq!(cost.label().as_deref(), expected);
    }

    let p1 = r#"{"object":"list","data":[{"id":"conv_a","cost_usd":1.5,"estimated_cost_usd":null}],"has_more":true,"last_id":"conv_a"}"#;
    let p2 = r#"{"object":"list","data":[{"id":"conv_b","cost_usd":null,"estimated_cost_usd":0.2}],"has_more":false,"last_id":"conv_b"}"#;
    let nf = r#"{"detail":"Not Found"}"#;
    let core = connected(RouteTransport::local());
    core.transport()
        .queue("GET", PATH, [(200, p1), (200, p2), (404, nf)]);

    let costs = run(core.agent_costs("conv_a")).unwrap().expect("supported");
    let ids: Vec<_> = costs.iter().map(|c| c.id.as_str()).collect();
    assert_eq!(ids, ["conv_a", "conv_b"]);
    assert_eq!(costs[1].estimated_cost_usd, Some(0.2));
    let reqs = core.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| path_of(r) == PATH).collect();
    assert_eq!(query_value(reads[0], "limit").as_deref(), Some("1000"));
    assert_eq!(query_value(reads[1], "after").as_deref(), Some("conv_a"));
    assert_eq!(run(core.agent_costs("conv_a")).unwrap(), None);
}
