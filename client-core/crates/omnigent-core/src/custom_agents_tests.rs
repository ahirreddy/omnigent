//! Tests for custom agent bundles and config patches (mirrors web `agentBundle` / `CreateAgentDialog`).

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::{Value, json};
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
fn cfg(raw: &str, etag: Option<&str>) -> AgentConfig {
    AgentConfig::from_value(
        &serde_json::from_str::<Value>(raw).unwrap(),
        etag.map(str::to_owned),
    )
    .unwrap()
}
fn mcp_base() -> AgentConfigEdit {
    AgentConfigEdit {
        model: "m1".into(),
        harness: "codex".into(),
        ..AgentConfigEdit::default()
    }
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

#[test]
fn config_patch_diffs_credentials_and_validation() {
    let cur = cfg(
        r#"{"id":"a1","name":"reviewer","version":3,"description":"Old","instructions":"Hi","model":"m1","harness":"codex","mcp_servers":{"fs":{"transport":"stdio","command":"npx","args":["-y"],"editable":true}}}"#,
        Some("\"etag\""),
    );
    let mut e = mcp_base();
    (e.description, e.instructions) = ("Old".into(), "Hi".into());
    let mut diff = e.clone();
    (
        diff.description,
        diff.instructions,
        diff.model,
        diff.removed_mcp_servers,
    ) = (String::new(), "New".into(), "m2".into(), vec!["fs".into()]);
    let mcp = cfg(
        r#"{"id":"a1","model":"m1","harness":"codex","mcp_servers":{"docs":{"transport":"http","url":"https://docs.example/mcp","description":"Docs","configured_header_names":["Authorization"],"editable":true},"locked":{"transport":"sse","url":"https://x","editable":true}}}"#,
        None,
    );
    let cred = |n: &str, v: &str, action, existing| CredentialEdit {
        name: n.into(),
        value: v.into(),
        action,
        existing,
    };
    let docs = || McpServerEdit {
        name: "docs".into(),
        transport: "http".into(),
        description: "Docs".into(),
        url: "https://docs.example/mcp".into(),
        ..McpServerEdit::default()
    };
    let mut d2 = docs();
    (d2.url, d2.credentials) = (
        "https://docs.example/v2".into(),
        vec![
            cred("Authorization", "", CredentialAction::Remove, true),
            cred("X-Key", "secret", CredentialAction::Replace, false),
        ],
    );
    let fs = McpServerEdit {
        name: "fs".into(),
        transport: "stdio".into(),
        command: "npx".into(),
        args: vec!["-y".into(), "server".into()],
        ..McpServerEdit::default()
    };
    let mut edit = mcp_base();
    edit.mcp_servers = vec![d2, fs];
    for_cases! { (mut s, want_err) in {
        (McpServerEdit { name: "bad name".into(), ..docs() }, "valid MCP server name");
        (McpServerEdit { name: "new".into(), url: "ftp://x".into(), ..docs() }, "HTTP or HTTPS");
        (McpServerEdit { name: "locked".into(), ..docs() }, "cannot be changed");
        (McpServerEdit { credentials: vec![cred("A", "[REDACTED]", CredentialAction::Replace, false)], ..docs() }, "redaction placeholder");
    } {
        if s.name.is_empty() { s.name = "docs".into(); }
        assert!(config_patch(&mcp, &AgentConfigEdit { mcp_servers: vec![s], ..mcp_base() }).unwrap_err().contains(want_err));
    }}
    assert!(!mcp.mcp_servers[1].editable);
    eqs! {
        (config_patch(&cur, &e), config_patch(&cur, &diff)) => (Ok(json!({})), Ok(json!({"description": null, "instructions": "New", "model": "m2", "mcp_servers": {"fs": null}})));
        (mcp.mcp_servers[0].credential_names.clone(), config_patch(&mcp, &edit)) => (vec!["Authorization".to_owned()], Ok(serde_json::from_str::<Value>(r#"{"mcp_servers":{"docs":{"url":"https://docs.example/v2","headers":{"Authorization":null,"X-Key":"secret"}},"fs":{"transport":"stdio","command":"npx","args":["-y","server"]}}}"#).unwrap()));
        config_patch(&mcp, &AgentConfigEdit { mcp_servers: vec![docs(), docs()], ..mcp_base() }) => Err("MCP server names must be unique.".into());
    }
}
