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
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn catalog_menu_and_invocation() {
    let raw: Value = serde_json::from_str(
        r#"{"skills":[{"name":"triage","description":"Triage","display_name":"Triage"},{"name":"bare"}],"warnings":["warn","warn",3]}"#,
    ).unwrap();
    let cat = SkillCatalog::from_value(&raw).unwrap();
    assert_eq!(cat.skills[0].display_name.as_deref(), Some("Triage"));
    assert_eq!(
        (cat.skills[1].description.as_str(), cat.warnings.as_slice()),
        ("", &["warn".to_owned()][..])
    );
    assert!(SkillCatalog::from_value(&json!({"warnings": []})).is_err());

    let rev = [skill("review")];
    let oa = joined(&slash_commands(&sess("openai-agents"), &rev, &NO_OPTS));
    assert_eq!(oa, "/context /mcp /new /side /help /review");
    let cx = joined(&slash_commands(&codex(), &rev, &NO_OPTS));
    assert_eq!(
        cx,
        "/compact /context /effort /model /mcp /permissions /new /side /help $review"
    );
    assert_eq!(
        joined(&skill_commands(Some("native-codex"), &[skill("triage")])),
        "$triage"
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
    assert!(is_workflow_skill("save-workflow") && !is_workflow_skill("triage"));
    assert!(
        SlashOptions::from_info(&json!({"features": {"workflows": true}}))
            .unwrap()
            .workflows
    );

    let mut named = skill("review-pr");
    named.display_name = Some("Review PR".into());
    let last = slash_commands(&sess("openai-agents"), &[named], &NO_OPTS)
        .pop()
        .unwrap();
    assert_eq!(last.description, "Review PR \u{2014} review-pr desc");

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
    assert!(
        match_invocation("/reviewer", &cmds).is_none()
            && match_invocation("/Review", &cmds).is_none()
    );
    assert_eq!(
        match_invocation("/HELP", &cmds).map(|(c, _)| c.name.as_str()),
        Some("help")
    );

    let run = Some(SlashAction::RunSkill {
        name: "review".into(),
        arguments: "diff".into(),
    });
    let txt = Some(SlashAction::SendText);
    for (inp, att, h, want) in [
        ("/review diff", false, "openai-agents", run),
        ("/review", false, "claude-native", txt.clone()),
        ("$review", false, "codex-native", txt),
        ("/review", true, "openai-agents", None),
    ] {
        assert_eq!(
            slash_action(inp, att, &sess(h), &rev, &NO_OPTS),
            want,
            "{inp}"
        );
    }
}

#[test]
fn builtins_clear_rewind_and_goal() {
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
    let eff = Some(SlashAction::SetEffort { effort: None });
    let side = Some(SlashAction::SideChat {
        question: "why?".into(),
    });
    for (inp, cfg, want) in [
        ("/compact", &cl, Some(SlashAction::SendText)),
        ("/compact", &pi, Some(SlashAction::Compact)),
        ("/new", &cl, Some(SlashAction::NewSession)),
        ("/model opus", &cl, set_m(Some("opus"))),
        ("/model Default", &cl, set_m(None)),
        ("/effort default", &cx, eff),
        ("/side why?", &cl, side),
        ("/side why?", &cx, Some(SlashAction::SendText)),
        ("/permissions", &cx, Some(SlashAction::Permissions)),
        ("/permissions", &cl, None),
    ] {
        assert_eq!(slash_action(inp, false, cfg, &[], &NO_OPTS), want, "{inp}");
    }

    let env =
        crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
    let opts = SlashOptions::from_info(&env["response"]).unwrap();
    let go = |s, att| slash_action(s, att, &sdk, &[], &opts);
    assert!(opts.server_clears && opts.claude_sdk_clears && opts.rewinds && !opts.goal);
    assert_eq!(go("/clear", false), Some(SlashAction::Clear));
    assert_eq!(go(" /Rewind ", false), Some(SlashAction::Rewind));
    assert_eq!(go("/rewind", true), None);
    assert!(matches!(
        go("/rewind 3", false),
        Some(SlashAction::Show { .. })
    ));
    let cx_str = joined(&slash_commands(&cx, &[], &opts));
    assert!(cx_str.contains("/clear") && !cx_str.contains("/rewind"));

    let older = SlashOptions::from_info(&json!({"session_event_types": ["clear"]})).unwrap();
    assert_eq!(slash_action("/clear", false, &sdk, &[], &older), None);
    let rw = Some(SlashAction::RunSkill {
        name: "rewind".into(),
        arguments: String::new(),
    });
    assert_eq!(
        slash_action("/rewind", false, &sdk, &[skill("rewind")], &older),
        rw
    );

    let g_on = SlashOptions {
        goal: true,
        ..NO_OPTS
    };
    let g_sk = [skill("goal")];
    assert_eq!(
        slash_action("/goal", false, &sdk, &g_sk, &g_on),
        Some(SlashAction::Goal)
    );
    let send = Some(SlashAction::SendGoal {
        message: "/goal ship".into(),
    });
    assert_eq!(slash_action("/GOAL\n ship ", false, &sdk, &[], &g_on), send);
    assert_eq!(slash_action("/goal", true, &sdk, &[], &g_on), None);
    assert!(joined(&slash_commands(&cx, &g_sk, &g_on)).contains("$goal"));
}

#[test]
fn smart_routing_and_reports() {
    let info = |s: &str| SlashOptions::from_info(&serde_json::from_str(s).unwrap()).unwrap();
    assert!(!info(r#"{"smart_routing_enabled":false}"#).smart_routing);
    assert!(info(r#"{"smart_routing_enabled":true}"#).routes_native_panes);
    let no_ext =
        r#"{"smart_routing_enabled":true,"smart_routing_sources":{"external":false,"oss":false}}"#;
    assert!(!info(no_ext).routes_native_panes);

    for (h, ag, par, native, want) in [
        ("openai-agents", true, false, true, true),
        ("native-codex", true, false, true, true),
        ("openai-agents", false, false, true, false),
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
    let mu = ContextUsage {
        tokens_used: Some(u64::MAX),
        context_window: Some(1),
        items: 0,
    };
    let over = context_report(None, mu);
    assert!(over.contains("(100.0%)") && over.matches('\u{2588}').count() == 20);
    let mcp = mcp_report(Some(&["github".into()]));
    assert_eq!(
        mcp,
        "MCP servers enabled for this session:\n\u{2022} github"
    );
    assert!(mcp_report(None).contains("not loaded yet"));
}
