//! Tests for custom agent bundles (mirrors web `agentBundle` / `CreateAgentDialog`).

use super::*;
use crate::testing::{asserts, eqs};
use serde_json::json;

fn draft() -> AgentDraft {
    AgentDraft {
        name: " reviewer ".into(),
        description: "Reviews: PRs".into(),
        instructions: "Be terse.".into(),
        harness: "claude-sdk".into(),
        model: "claude-sonnet-4".into(),
        mcp_servers: vec![
            McpServerDraft::Stdio {
                name: "fs".into(),
                command: "npx".into(),
                args: vec!["-y".into(), "@mcp/fs".into()],
                env: key_value_lines("ROOT=/tmp\n\n"),
            },
            McpServerDraft::Http {
                name: String::new(),
                url: "https://ignored".into(),
                headers: BTreeMap::new(),
            },
        ],
    }
}
fn gunzip_stored(data: &[u8]) -> Vec<u8> {
    assert_eq!(&data[..3], &[0x1f, 0x8b, 8]);
    let (mut pos, mut out) = (10, Vec::new());
    loop {
        let last = data[pos] & 1 == 1;
        let len = usize::from(u16::from_le_bytes([data[pos + 1], data[pos + 2]]));
        assert_eq!(
            !u16::from_le_bytes([data[pos + 3], data[pos + 4]]),
            u16::try_from(len).unwrap()
        );
        out.extend_from_slice(&data[pos + 5..pos + 5 + len]);
        pos += 5 + len;
        if last {
            break;
        }
    }
    assert_eq!(
        u32::from_le_bytes(data[pos..pos + 4].try_into().unwrap()),
        crc32(&out)
    );
    out
}

#[test]
fn draft_validation_yaml_and_bundle_packing() {
    let mut bad = draft();
    bad.model = " ".into();
    let kv = key_value_lines("A=1\nAuthorization: Bearer x\nnope\n=bad");
    let yaml = draft().config_yaml();
    let mut http = draft();
    http.mcp_servers = vec![McpServerDraft::Http {
        name: "docs".into(),
        url: "https://docs.example".into(),
        headers: key_value_lines("Authorization: secret"),
    }];
    let m = ManagedAgent::from_value(
        &json!({"id":"a","name":"x","harness":"claude-sdk","created_at":5}),
    )
    .unwrap();
    let arc = gunzip_stored(&draft().bundle());
    let sz = usize::from_str_radix(std::str::from_utf8(&arc[124..135]).unwrap(), 8).unwrap();
    let second = 512 + sz.next_multiple_of(512);
    let large = vec![b'x'; 70_000];
    asserts! { is_agent_name("my_agent-2"); !is_agent_name("my agent"); !is_agent_name("a/b"); bad.problem().unwrap().contains("Enter a model."); http.config_yaml().contains("    headers:\n"); }
    eqs! {
        (draft().problem(), kv.len(), kv.get("Authorization").map(String::as_str), m.harness_label().as_str(), m.created_at) => (None, 2, Some("Bearer x"), "Claude SDK", Some(5));
        yaml => "spec_version: 1\n\nname: reviewer\ndescription: \"Reviews: PRs\"\n\nexecutor:\n  type: omnigent\n  model: claude-sonnet-4\n  config:\n    harness: claude-sdk\n\ntools:\n  builtins:\n    - web_search\n    - web_fetch\n  fs:\n    type: mcp\n    command: npx\n    args: [-y, \"@mcp/fs\"]\n    env:\n      ROOT: /tmp\n\ninstructions: AGENTS.md\n";
        (crc32(b"123456789"), arc.len() % 512, &arc[..11], &arc[257..262]) => (0xCBF4_3926, 0, &b"config.yaml"[..], &b"ustar"[..]);
        (&arc[512..512 + sz], &arc[second..second + 9], gunzip_stored(&gzip_stored(&large))) => (yaml.as_bytes(), &b"AGENTS.md"[..], large);
    }
}
