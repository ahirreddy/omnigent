//! Agent info reads and older-server policy fallback.

use crate::client::test_support::prelude::*;

#[test]
fn agent_info_lists_deduped_tools_policies_and_404_fallback() {
    let c = core_ok(
        "/v1/agents/agent_1",
        r#"{"id":"agent_1","name":"Polly","mcp_servers":[{"name":"github"},{"name":"github"},{"name":"linear"}]}"#,
    );
    c.transport().ok("/v1/sessions/conv_a/policies", r#"{"object":"list","data":[{"name":"block_push","source":"spec"},{"name":"audit","source":"admin"}]}"#);
    let info = run(c.agent_info("conv_a", "agent_1")).unwrap();
    c.transport()
        .ok("/v1/agents/agent_1", r#"{"id":"agent_1","name":"Polly"}"#)
        .on(
            "GET",
            "/v1/sessions/conv_a/policies",
            404,
            r#"{"detail":"Not Found"}"#,
        );
    let fb = run(c.agent_info("conv_a", "agent_1")).unwrap();
    eqs! {
        (info.name.as_str(), info.tools, info.policies) => ("Polly", vec!["github".into(), "linear".into()], vec!["block_push".into(), "audit".into()]);
        (fb.tools.len(), fb.policies.len()) => (0, 0);
    }
}
