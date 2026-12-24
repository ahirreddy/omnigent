// Tests for custom agent bundles and config patches (mirrors web agentBundle / CreateAgentDialog).
use serde_json::{Value, json};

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

fn cfg(raw: &str, etag: Option<&str>) -> AgentConfig {
    let val: Value = serde_json::from_str(raw).unwrap();
    AgentConfig::from_value(&val, etag.map(str::to_owned)).unwrap()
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
    assert!(is_agent_name("my_agent-2") && !is_agent_name("my agent") && !is_agent_name("a/b"));
    assert_eq!(draft().problem(), None);
    for (name, model, harness, want) in [
        ("bad name", "m", "h", ""),
        ("ok", " ", "h", "Enter a model."),
        ("ok", "m", " ", "Choose a harness."),
    ] {
        let mut d = draft();
        (d.name, d.model, d.harness) = (name.into(), model.into(), harness.into());
        assert!(d.problem().unwrap().contains(want));
    }
    let kv = key_value_lines("A=1\nAuthorization: Bearer x\nnope\n=bad");
    assert_eq!(
        (kv.len(), kv.get("Authorization").map(String::as_str)),
        (2, Some("Bearer x"))
    );

    let yaml = draft().config_yaml();
    let expected_yaml = "spec_version: 1\n\nname: reviewer\ndescription: \"Reviews: PRs\"\n\n\
        executor:\n  type: omnigent\n  model: claude-sonnet-4\n  config:\n    harness: claude-sdk\n\n\
        tools:\n  builtins:\n    - web_search\n    - web_fetch\n  fs:\n    type: mcp\n    \
        command: npx\n    args: [-y, \"@mcp/fs\"]\n    env:\n      ROOT: /tmp\n\n\
        instructions: AGENTS.md\n";
    assert_eq!(yaml, expected_yaml);

    let mut http = draft();
    let s1 = McpServerDraft::Stdio {
        name: "skip".into(),
        command: " ".into(),
        args: vec![],
        env: BTreeMap::new(),
    };
    let s2 = McpServerDraft::Http {
        name: "docs".into(),
        url: "https://docs.example".into(),
        headers: key_value_lines("Authorization: secret"),
    };
    http.mcp_servers = vec![s1, s2];
    let http_yaml = http.config_yaml();
    assert!(!http_yaml.contains("skip") && http_yaml.contains("    headers:\n"));

    let m = ManagedAgent::from_value(
        &json!({"id":"a","name":"x","harness":"claude-sdk","created_at":5}),
    )
    .unwrap();
    assert_eq!(
        (m.harness_label().as_str(), m.created_at, m.builtin),
        ("Claude SDK", Some(5), false)
    );

    assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
    let arc = gunzip_stored(&draft().bundle());
    assert_eq!(
        (arc.len() % 512, &arc[..11], &arc[257..262]),
        (0, &b"config.yaml"[..], &b"ustar"[..])
    );
    let sz = usize::from_str_radix(std::str::from_utf8(&arc[124..135]).unwrap(), 8).unwrap();
    assert_eq!(&arc[512..512 + sz], yaml.as_bytes());
    let second = 512 + sz.next_multiple_of(512);
    assert_eq!(&arc[second..second + 9], b"AGENTS.md");
    let sum: u64 = arc[..512]
        .iter()
        .enumerate()
        .map(|(i, b)| u64::from(if (148..156).contains(&i) { b' ' } else { *b }))
        .sum();
    let stored = u64::from_str_radix(std::str::from_utf8(&arc[148..154]).unwrap(), 8).unwrap();
    assert_eq!(stored, sum);
    let large = vec![b'x'; 70_000];
    assert_eq!(gunzip_stored(&gzip_stored(&large)), large);
    assert_eq!(gunzip_stored(&gzip_stored(&[])), Vec::<u8>::new());
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn config_patch_diffs_credentials_and_validation() {
    let cur = cfg(
        r#"{"id":"a1","name":"reviewer","version":3,"description":"Old","instructions":"Hi","model":"m1","harness":"codex","mcp_servers":{"fs":{"transport":"stdio","command":"npx","args":["-y"],"editable":true}}}"#,
        Some("\"etag\""),
    );
    let mut e = mcp_base();
    (e.description, e.instructions) = ("Old".into(), "Hi".into());
    assert_eq!(config_patch(&cur, &e), Ok(json!({})));
    let mut diff = e.clone();
    (diff.description, diff.instructions, diff.model) = (String::new(), "New".into(), "m2".into());
    diff.removed_mcp_servers = vec!["fs".into()];
    let want = json!({"description": null, "instructions": "New", "model": "m2", "mcp_servers": {"fs": null}});
    assert_eq!(config_patch(&cur, &diff), Ok(want));
    e.harness = " ".into();
    assert!(config_patch(&cur, &e).is_err());

    let mcp = cfg(
        r#"{"id":"a1","model":"m1","harness":"codex","mcp_servers":{"docs":{"transport":"http","url":"https://docs.example/mcp","description":"Docs","configured_header_names":["Authorization"],"editable":true},"locked":{"transport":"sse","url":"https://x","editable":true}}}"#,
        None,
    );
    assert_eq!(mcp.mcp_servers[0].credential_names, ["Authorization"]);
    assert!(!mcp.mcp_servers[1].editable);
    let cred = |n: &str, v: &str, act, ex| CredentialEdit {
        name: n.into(),
        value: v.into(),
        action: act,
        existing: ex,
    };
    let docs = || McpServerEdit {
        name: "docs".into(),
        transport: "http".into(),
        description: "Docs".into(),
        url: "https://docs.example/mcp".into(),
        ..McpServerEdit::default()
    };
    let mut d2 = docs();
    d2.url = "https://docs.example/v2".into();
    d2.credentials = vec![
        cred("Authorization", "", CredentialAction::Remove, true),
        cred("X-Key", "secret", CredentialAction::Replace, false),
        cred("Unsaved", "", CredentialAction::Remove, false),
    ];
    let fs = McpServerEdit {
        name: "fs".into(),
        transport: "stdio".into(),
        command: "npx".into(),
        args: vec!["-y".into(), "server".into()],
        ..McpServerEdit::default()
    };
    let mut edit = mcp_base();
    edit.mcp_servers = vec![d2, fs];
    let want: Value = serde_json::from_str(
        r#"{"mcp_servers":{"docs":{"url":"https://docs.example/v2","headers":{"Authorization":null,"X-Key":"secret"}},"fs":{"transport":"stdio","command":"npx","args":["-y","server"]}}}"#,
    ).unwrap();
    assert_eq!(config_patch(&mcp, &edit), Ok(want));

    for (spec, want_err) in [
        ("name=bad name", "valid MCP server name"),
        ("name=new;url=ftp://x", "HTTP or HTTPS"),
        ("name=locked", "cannot be changed"),
        ("tr=smoke", "choose HTTP or a command"),
        ("url= ", "url is required"),
        ("cred= :v:rep", "enter a credential name"),
        (
            "cred=A:v:keep;cred=A:w:keep",
            "credential names must be unique",
        ),
        ("cred=A:[REDACTED]:rep", "redaction placeholder"),
    ] {
        let mut s = docs();
        for p in spec.split(';') {
            if let Some(v) = p.strip_prefix("name=") {
                s.name = v.into();
            } else if let Some(v) = p.strip_prefix("tr=") {
                s.transport = v.into();
            } else if let Some(v) = p.strip_prefix("url=") {
                s.url = v.into();
            } else if let Some(v) = p.strip_prefix("cred=") {
                let mut it = v.split(':');
                let (n, val, act) = (it.next().unwrap(), it.next().unwrap(), it.next().unwrap());
                let a = if act == "rep" {
                    CredentialAction::Replace
                } else {
                    CredentialAction::Keep
                };
                s.credentials.push(cred(n, val, a, false));
            }
        }
        let mut pe = mcp_base();
        pe.mcp_servers = vec![s];
        let err = config_patch(&mcp, &pe).unwrap_err();
        assert!(err.contains(want_err), "{spec}: {err}");
    }
    let mut dup = mcp_base();
    dup.mcp_servers = vec![docs(), docs()];
    assert_eq!(
        config_patch(&mcp, &dup),
        Err("MCP server names must be unique.".into())
    );
}
