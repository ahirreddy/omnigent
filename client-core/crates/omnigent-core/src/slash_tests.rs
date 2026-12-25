#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use serde_json::{Value, json};

use super::*;

const NO_OPTS: SlashOptions = SlashOptions {
    server_clears: false,
    smart_routing: false,
    routes_native_panes: false,
    claude_sdk_clears: false,
    rewinds: false,
    goal: false,
    workflows: false,
};

fn sess(h: &str) -> SessionConfiguration {
    SessionConfiguration {
        harness: Some(h.into()),
        ..SessionConfiguration::default()
    }
}
fn skill(name: &str) -> Skill {
    Skill {
        name: name.into(),
        description: format!("{name} desc"),
        display_name: None,
    }
}
fn codex() -> SessionConfiguration {
    let mut c = sess("codex-native");
    c.wrapper = Some("codex-native-ui".into());
    c
}
fn joined(cmds: &[SlashCommand]) -> String {
    cmds.iter()
        .map(|c| format!("{}{}", c.prefix, c.name))
        .collect::<Vec<_>>()
        .join(" ")
}

#[test]
fn catalog_menu_and_invocation() {
    let raw: Value = serde_json::from_str(
        r#"{"skills":[{"name":"triage","description":"Triage","display_name":"Triage"},{"name":"bare"}],"warnings":["warn","warn",3]}"#,
    )
    .unwrap();
    let cat = SkillCatalog::from_value(&raw).unwrap();
    assert_eq!(cat.skills[0].display_name.as_deref(), Some("Triage"));
    assert_eq!(
        (cat.skills[1].description.as_str(), cat.warnings.len()),
        ("", 1)
    );
    assert!(SkillCatalog::from_value(&json!({"warnings": []})).is_err());
    let rev = [skill("review")];
    assert_eq!(
        joined(&slash_commands(&sess("openai-agents"), &rev, &NO_OPTS)),
        "/context /mcp /new /side /help /review"
    );
    let cx = joined(&slash_commands(&codex(), &rev, &NO_OPTS));
    assert_eq!(
        cx,
        "/compact /context /effort /model /mcp /permissions /new /side /help $review"
    );
    let wf = [skill("workflow"), skill("save-workflow"), skill("triage")];
    let wf_str = |workflows| {
        let o = SlashOptions {
            workflows,
            ..NO_OPTS
        };
        let rows: Vec<_> = slash_commands(&sess("claude-native"), &wf, &o)
            .into_iter()
            .filter(|c| c.is_skill)
            .collect();
        joined(&rows)
    };
    assert_eq!(
        (wf_str(false).as_str(), wf_str(true).as_str()),
        ("/triage", "/workflow /save-workflow /triage")
    );
    let cmds = slash_commands(
        &sess("openai-agents"),
        &[skill("review"), skill("review-pr")],
        &NO_OPTS,
    );
    let (cmd, args) = match_invocation("  /review-pr https://example.com/pr/1 ", &cmds).unwrap();
    assert_eq!(
        (cmd.name.as_str(), args.as_str()),
        ("review-pr", "https://example.com/pr/1")
    );
    assert!(match_invocation("/reviewer", &cmds).is_none());
    let run = Some(SlashAction::RunSkill {
        name: "review".into(),
        arguments: "diff".into(),
    });
    assert_eq!(
        slash_action(
            "/review diff",
            false,
            &sess("openai-agents"),
            &rev,
            &NO_OPTS
        ),
        run
    );
    assert_eq!(
        slash_action("$review", false, &sess("codex-native"), &rev, &NO_OPTS),
        Some(SlashAction::SendText)
    );
    assert_eq!(
        slash_action("/review", true, &sess("openai-agents"), &rev, &NO_OPTS),
        None
    );
}

#[test]
fn builtins_clear_rewind_goal_and_reports() {
    let (cl, sdk, cx, pi) = (
        sess("claude-native"),
        sess("claude-sdk"),
        codex(),
        sess("pi-native"),
    );
    let set_m = |m: Option<&str>| {
        Some(SlashAction::SetModel {
            model: m.map(str::to_owned),
        })
    };
    for (inp, cfg, want) in [
        ("/compact", &cl, Some(SlashAction::SendText)),
        ("/compact", &pi, Some(SlashAction::Compact)),
        ("/model opus", &cl, set_m(Some("opus"))),
        ("/model Default", &cl, set_m(None)),
        (
            "/side why?",
            &cl,
            Some(SlashAction::SideChat {
                question: "why?".into(),
            }),
        ),
        ("/permissions", &cx, Some(SlashAction::Permissions)),
        ("/permissions", &cl, None),
    ] {
        assert_eq!(slash_action(inp, false, cfg, &[], &NO_OPTS), want, "{inp}");
    }
    let env =
        crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
    let opts = SlashOptions::from_info(&env["response"]).unwrap();
    assert!(opts.server_clears && opts.claude_sdk_clears && opts.rewinds && !opts.goal);
    assert_eq!(
        slash_action("/clear", false, &sdk, &[], &opts),
        Some(SlashAction::Clear)
    );
    assert_eq!(
        slash_action(" /Rewind ", false, &sdk, &[], &opts),
        Some(SlashAction::Rewind)
    );
    assert_eq!(slash_action("/rewind", true, &sdk, &[], &opts), None);
    assert!(matches!(
        slash_action("/rewind 3", false, &sdk, &[], &opts),
        Some(SlashAction::Show { .. })
    ));
    let older = SlashOptions::from_info(&json!({"session_event_types": ["clear"]})).unwrap();
    assert_eq!(slash_action("/clear", false, &sdk, &[], &older), None);
    let g_on = SlashOptions {
        goal: true,
        ..NO_OPTS
    };
    let send = Some(SlashAction::SendGoal {
        message: "/goal ship".into(),
    });
    assert_eq!(slash_action("/GOAL\n ship ", false, &sdk, &[], &g_on), send);
    assert_eq!(slash_action("/goal", true, &sdk, &[], &g_on), None);
    let no_ext =
        r#"{"smart_routing_enabled":true,"smart_routing_sources":{"external":false,"oss":false}}"#;
    assert!(
        !SlashOptions::from_info(&serde_json::from_str(no_ext).unwrap())
            .unwrap()
            .routes_native_panes
    );
    for (h, ag, par, native, want) in [
        ("openai-agents", true, false, true, true),
        ("pi-native", true, false, true, false),
        ("openai-agents", true, true, true, false),
        ("claude-native", true, false, false, false),
    ] {
        let mut c = sess(h);
        (c.agent_id, c.parent_id) = (ag.then(|| "a1".into()), par.then(|| "p".into()));
        let o = SlashOptions {
            smart_routing: true,
            routes_native_panes: native,
            ..NO_OPTS
        };
        assert_eq!(offers_smart_routing(&c, &o), want);
    }
    let mut cfg = sess("codex-native");
    (cfg.base_model, cfg.model_override) = (Some("gpt-5".into()), Some("o3".into()));
    let u = ContextUsage {
        tokens_used: Some(50_000),
        context_window: Some(200_000),
        items: 12,
    };
    let rep = context_report(Some(&cfg), u);
    assert!(
        rep.contains("Model: o3 (override)") && rep.contains("50,000 / 200,000 tokens (25.0%)")
    );
    let over = context_report(
        None,
        ContextUsage {
            tokens_used: Some(u64::MAX),
            context_window: Some(1),
            items: 0,
        },
    );
    assert!(over.contains("(100.0%)") && over.matches('\u{2588}').count() == 20);
    assert!(
        mcp_report(Some(&["github".into()])).contains("github")
            && mcp_report(None).contains("not loaded")
    );
}
