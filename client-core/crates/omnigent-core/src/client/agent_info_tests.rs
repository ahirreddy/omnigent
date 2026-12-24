//! Agent info reads and older-server policy fallback.

use super::test_support::{core_ok, run};

#[test]
fn agent_info_lists_deduped_tools_policies_and_404_fallback() {
    let agent = r#"{"id":"agent_1","name":"Polly","mcp_servers":[{"name":"github"},{"name":"github"},{"name":"linear"}]}"#;
    let pols = r#"{"object":"list","data":[{"name":"block_push","source":"spec"},{"name":"audit","source":"admin"}]}"#;
    let core = core_ok("/v1/agents/agent_1", agent);
    core.transport().ok("/v1/sessions/conv_a/policies", pols);

    let info = run(core.agent_info("conv_a", "agent_1")).unwrap();
    assert_eq!(info.name, "Polly");
    assert_eq!(info.tools, ["github", "linear"]);
    assert_eq!(info.policies, ["block_push", "audit"]);

    core.transport()
        .ok("/v1/agents/agent_1", r#"{"id":"agent_1","name":"Polly"}"#);
    core.transport().on(
        "GET",
        "/v1/sessions/conv_a/policies",
        404,
        r#"{"detail":"Not Found"}"#,
    );
    let info = run(core.agent_info("conv_a", "agent_1")).unwrap();
    assert_eq!((info.tools.len(), info.policies.len()), (0, 0));
}
