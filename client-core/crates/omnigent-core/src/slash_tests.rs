#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::testing::{asserts, chk, eqs, for_cases};
use serde_json::{Value, json};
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
    let raw: Value = serde_json::from_str(r#"{"skills":[{"name":"triage","description":"Triage","display_name":"Triage"},{"name":"bare"}],"warnings":["warn","warn",3]}"#).unwrap();
    let cat = SkillCatalog::from_value(&raw).unwrap();
    let rev = [skill("review")];
    let wf = [skill("workflow"), skill("save-workflow"), skill("triage")];
    let wf_str = |workflows| {
        joined(
            &slash_commands(
                &sess("claude-native"),
                &wf,
                &SlashOptions {
                    workflows,
                    ..NO_OPTS
                },
            )
            .into_iter()
            .filter(|c| c.is_skill)
            .collect::<Vec<_>>(),
        )
    };
    let cmds = slash_commands(
        &sess("openai-agents"),
        &[skill("review"), skill("review-pr")],
        &NO_OPTS,
    );
    let (cmd, args) = match_invocation("  /review-pr https://example.com/pr/1 ", &cmds).unwrap();
    asserts! { SkillCatalog::from_value(&json!({"warnings": []})).is_err(); match_invocation("/reviewer", &cmds).is_none(); }
    eqs! {
        (cat.skills[0].display_name.as_deref(), cat.skills[1].description.as_str(), cat.warnings.len()) => (Some("Triage"), "", 1);
        joined(&slash_commands(&sess("openai-agents"), &rev, &NO_OPTS)) => "/context /mcp /new /side /help /review";
        joined(&slash_commands(&codex(), &rev, &NO_OPTS)) => "/compact /context /effort /model /mcp /permissions /new /side /help $review";
        (wf_str(false).as_str(), wf_str(true).as_str(), cmd.name.as_str(), args.as_str()) => ("/triage", "/workflow /save-workflow /triage", "review-pr", "https://example.com/pr/1");
        slash_action("/review diff", false, &sess("openai-agents"), &rev, &NO_OPTS) => Some(SlashAction::RunSkill { name: "review".into(), arguments: "diff".into() });
        (slash_action("$review", false, &sess("codex-native"), &rev, &NO_OPTS), slash_action("/review", true, &sess("openai-agents"), &rev, &NO_OPTS)) => (Some(SlashAction::SendText), None);
    }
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
    for_cases! { (inp, cfg, want) in {
        ("/compact", &cl, Some(SlashAction::SendText)); ("/compact", &pi, Some(SlashAction::Compact));
        ("/model opus", &cl, set_m(Some("opus"))); ("/model Default", &cl, set_m(None));
        ("/side why?", &cl, Some(SlashAction::SideChat { question: "why?".into() }));
        ("/permissions", &cx, Some(SlashAction::Permissions)); ("/permissions", &cl, None);
    } { assert_eq!(slash_action(inp, false, cfg, &[], &NO_OPTS), want, "{inp}"); }}
    let opts =
        SlashOptions::from_info(
            &crate::client::test_support::fixture_json(
                "sessions/ComposerParity--v1-info-main.json",
            )["response"],
        )
        .unwrap();
    let older = SlashOptions::from_info(&json!({"session_event_types": ["clear"]})).unwrap();
    let g_on = SlashOptions {
        goal: true,
        ..NO_OPTS
    };
    for_cases! { (h, ag, par, native, want) in {
        ("openai-agents", true, false, true, true); ("pi-native", true, false, true, false);
        ("openai-agents", true, true, true, false); ("claude-native", true, false, false, false);
    } {
        let mut c = sess(h);
        (c.agent_id, c.parent_id) = (ag.then(|| "a1".into()), par.then(|| "p".into()));
        assert_eq!(offers_smart_routing(&c, &SlashOptions { smart_routing: true, routes_native_panes: native, ..NO_OPTS }), want);
    }}
    let mut cfg = sess("codex-native");
    (cfg.base_model, cfg.model_override) = (Some("gpt-5".into()), Some("o3".into()));
    let rep = context_report(
        Some(&cfg),
        ContextUsage {
            tokens_used: Some(50_000),
            context_window: Some(200_000),
            items: 12,
        },
    );
    let over = context_report(
        None,
        ContextUsage {
            tokens_used: Some(u64::MAX),
            context_window: Some(1),
            items: 0,
        },
    );
    asserts! {
        opts.server_clears; opts.claude_sdk_clears; opts.rewinds; !opts.goal;
        !SlashOptions::from_info(&serde_json::from_str(r#"{"smart_routing_enabled":true,"smart_routing_sources":{"external":false,"oss":false}}"#).unwrap()).unwrap().routes_native_panes;
        rep.contains("Model: o3 (override)"); rep.contains("50,000 / 200,000 tokens (25.0%)");
        over.contains("(100.0%)"); over.matches('\u{2588}').count() == 20;
        mcp_report(Some(&["github".into()])).contains("github"); mcp_report(None).contains("not loaded");
    }
    chk! { slash_action("/rewind 3", false, &sdk, &[], &opts) => Some(SlashAction::Show { .. }); }
    eqs! {
        (slash_action("/clear", false, &sdk, &[], &opts), slash_action(" /Rewind ", false, &sdk, &[], &opts), slash_action("/rewind", true, &sdk, &[], &opts)) => (Some(SlashAction::Clear), Some(SlashAction::Rewind), None);
        (slash_action("/clear", false, &sdk, &[], &older), slash_action("/GOAL\n ship ", false, &sdk, &[], &g_on), slash_action("/goal", true, &sdk, &[], &g_on)) => (None, Some(SlashAction::SendGoal { message: "/goal ship".into() }), None);
    }
}
