// Tests for custom agent bundles and config patches (mirrors web agentBundle / CreateAgentDialog).
use serde_json::json;

use super::*;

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
        let inv = u16::from_le_bytes([data[pos + 3], data[pos + 4]]);
        assert_eq!(!inv, u16::try_from(len).unwrap());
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

fn mcp_config() -> AgentConfig {
    AgentConfig::from_value(
        &json!({
            "id": "a1", "model": "m1", "harness": "codex",
            "mcp_servers": {
                "docs": {"transport": "http", "url": "https://docs.example/mcp",
                         "description": "Docs", "configured_header_names": ["Authorization"], "editable": true},
                "locked": {"transport": "sse", "url": "https://x", "editable": true}
            }
        }),
        None,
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
fn draft_validation_yaml_generation_and_agent_decoding() {
    assert!(is_agent_name("my_agent-2") && !is_agent_name("my agent") && !is_agent_name("a/b"));
    assert_eq!(draft().problem(), None);
    assert!(
        AgentDraft {
            name: "bad name".into(),
            ..draft()
        }
        .problem()
        .is_some()
    );
    assert_eq!(
        AgentDraft {
            model: " ".into(),
            ..draft()
        }
        .problem()
        .as_deref(),
        Some("Enter a model.")
    );
    assert_eq!(
        AgentDraft {
            harness: " ".into(),
            ..draft()
        }
        .problem()
        .as_deref(),
        Some("Choose a harness.")
    );

    let kv = key_value_lines("A=1\nAuthorization: Bearer x\nnope\n=bad");
    assert_eq!(
        (kv.len(), kv.get("Authorization").map(String::as_str)),
        (2, Some("Bearer x"))
    );

    assert_eq!(
        draft().config_yaml(),
        "spec_version: 1\n\nname: reviewer\ndescription: \"Reviews: PRs\"\n\nexecutor:\n  \
         type: omnigent\n  model: claude-sonnet-4\n  config:\n    harness: claude-sdk\n\n\
         tools:\n  builtins:\n    - web_search\n    - web_fetch\n  fs:\n    type: mcp\n    \
         command: npx\n    args: [-y, \"@mcp/fs\"]\n    env:\n      ROOT: /tmp\n\n\
         instructions: AGENTS.md\n"
    );
    let http_yaml = AgentDraft {
        mcp_servers: vec![
            McpServerDraft::Stdio {
                name: "skip".into(),
                command: " ".into(),
                args: Vec::new(),
                env: BTreeMap::new(),
            },
            McpServerDraft::Http {
                name: "docs".into(),
                url: "https://docs.example".into(),
                headers: key_value_lines("Authorization: secret"),
            },
        ],
        ..draft()
    }
    .config_yaml();
    assert!(!http_yaml.contains("skip") && http_yaml.contains("    headers:\n"));

    let managed = ManagedAgent::from_value(
        &json!({"id": "a", "name": "x", "harness": "claude-sdk", "created_at": 5}),
    )
    .unwrap();
    assert_eq!(managed.harness_label(), "Claude SDK");
    assert_eq!(managed.created_at, Some(5));
    assert!(!managed.builtin);
}

#[test]
fn bundle_packs_valid_tar_gz_and_handles_multi_block_deflate() {
    assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
    let archive = gunzip_stored(&draft().bundle());
    assert_eq!(archive.len() % 512, 0);
    assert_eq!(&archive[..11], b"config.yaml");
    assert_eq!(&archive[257..262], b"ustar");
    let size = usize::from_str_radix(std::str::from_utf8(&archive[124..135]).unwrap(), 8).unwrap();
    assert_eq!(&archive[512..512 + size], draft().config_yaml().as_bytes());
    let second = 512 + size.next_multiple_of(512);
    assert_eq!(&archive[second..second + 9], b"AGENTS.md");
    let checksum: u64 = archive[..512]
        .iter()
        .enumerate()
        .map(|(i, b)| {
            if (148..156).contains(&i) {
                u64::from(b' ')
            } else {
                u64::from(*b)
            }
        })
        .sum();
    let stored = u64::from_str_radix(std::str::from_utf8(&archive[148..154]).unwrap(), 8).unwrap();
    assert_eq!(stored, checksum);

    let large = vec![b'x'; 70_000];
    assert_eq!(gunzip_stored(&gzip_stored(&large)), large);
    assert_eq!(gunzip_stored(&gzip_stored(&[])), Vec::<u8>::new());
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn config_patch_emits_minimal_diffs_and_mcp_credential_updates() {
    let current = AgentConfig::from_value(
        &json!({
            "id": "a1", "name": "reviewer", "version": 3, "description": "Old", "instructions": "Hi",
            "model": "m1", "harness": "codex",
            "mcp_servers": {"fs": {"transport": "stdio", "command": "npx", "args": ["-y"], "editable": true}}
        }),
        Some("\"etag\"".into()),
    )
    .unwrap();
    let unchanged = AgentConfigEdit {
        description: "Old".into(),
        instructions: "Hi".into(),
        model: "m1".into(),
        harness: "codex".into(),
        removed_mcp_servers: Vec::new(),
        mcp_servers: Vec::new(),
    };
    assert_eq!(config_patch(&current, &unchanged), Ok(json!({})));
    assert_eq!(
        config_patch(
            &current,
            &AgentConfigEdit {
                description: String::new(),
                instructions: "New".into(),
                model: "m2".into(),
                removed_mcp_servers: vec!["fs".into()],
                ..unchanged.clone()
            }
        ),
        Ok(
            json!({"description": null, "instructions": "New", "model": "m2", "mcp_servers": {"fs": null}})
        )
    );
    assert!(
        config_patch(
            &current,
            &AgentConfigEdit {
                harness: " ".into(),
                ..unchanged
            }
        )
        .is_err()
    );

    let mcp = mcp_config();
    assert_eq!(mcp.mcp_servers[0].credential_names, ["Authorization"]);
    assert!(!mcp.mcp_servers[1].editable);
    let edit = AgentConfigEdit {
        mcp_servers: vec![
            McpServerEdit {
                name: "docs".into(),
                transport: "http".into(),
                description: "Docs".into(),
                url: "https://docs.example/v2".into(),
                credentials: vec![
                    CredentialEdit {
                        name: "Authorization".into(),
                        action: CredentialAction::Remove,
                        existing: true,
                        ..CredentialEdit::default()
                    },
                    CredentialEdit {
                        name: "X-Key".into(),
                        value: "secret".into(),
                        action: CredentialAction::Replace,
                        existing: false,
                    },
                    CredentialEdit {
                        name: "Unsaved".into(),
                        action: CredentialAction::Remove,
                        existing: false,
                        ..CredentialEdit::default()
                    },
                ],
                ..McpServerEdit::default()
            },
            McpServerEdit {
                name: "fs".into(),
                transport: "stdio".into(),
                command: "npx".into(),
                args: vec!["-y".into(), "server".into()],
                ..McpServerEdit::default()
            },
        ],
        ..mcp_base()
    };
    assert_eq!(
        config_patch(&mcp, &edit),
        Ok(json!({"mcp_servers": {
            "docs": {"url": "https://docs.example/v2", "headers": {"Authorization": null, "X-Key": "secret"}},
            "fs": {"transport": "stdio", "command": "npx", "args": ["-y", "server"]}
        }}))
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn config_patch_refuses_invalid_servers_and_credentials() {
    let current = mcp_config();
    let docs = || McpServerEdit {
        name: "docs".into(),
        transport: "http".into(),
        description: "Docs".into(),
        url: "https://docs.example/mcp".into(),
        ..McpServerEdit::default()
    };
    let cred = |name: &str, value: &str, action| CredentialEdit {
        name: name.into(),
        value: value.into(),
        action,
        existing: false,
    };
    for (server, expected) in [
        (
            McpServerEdit {
                name: "bad name".into(),
                ..docs()
            },
            "valid MCP server name",
        ),
        (
            McpServerEdit {
                name: "new".into(),
                url: "ftp://x".into(),
                ..docs()
            },
            "HTTP or HTTPS",
        ),
        (
            McpServerEdit {
                name: "locked".into(),
                ..docs()
            },
            "cannot be changed",
        ),
        (
            McpServerEdit {
                transport: "smoke".into(),
                ..docs()
            },
            "choose HTTP or a command",
        ),
        (
            McpServerEdit {
                url: " ".into(),
                ..docs()
            },
            "url is required",
        ),
        (
            McpServerEdit {
                credentials: vec![cred(" ", "v", CredentialAction::Replace)],
                ..docs()
            },
            "enter a credential name",
        ),
        (
            McpServerEdit {
                credentials: vec![
                    cred("A", "v", CredentialAction::Keep),
                    cred("A", "w", CredentialAction::Keep),
                ],
                ..docs()
            },
            "credential names must be unique",
        ),
        (
            McpServerEdit {
                credentials: vec![cred("A", "[REDACTED]", CredentialAction::Replace)],
                ..docs()
            },
            "redaction placeholder",
        ),
    ] {
        let err = config_patch(
            &current,
            &AgentConfigEdit {
                mcp_servers: vec![server],
                ..mcp_base()
            },
        )
        .unwrap_err();
        assert!(err.contains(expected), "{err}");
    }
    assert_eq!(
        config_patch(
            &current,
            &AgentConfigEdit {
                mcp_servers: vec![docs(), docs()],
                ..mcp_base()
            }
        ),
        Err("MCP server names must be unique.".to_owned())
    );
}
