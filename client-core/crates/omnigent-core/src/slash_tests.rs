use serde_json::{Value, json};

use super::*;

fn session(harness: &str) -> SessionConfiguration {
    SessionConfiguration {
        harness: Some(harness.to_owned()),
        ..SessionConfiguration::default()
    }
}

fn skill(name: &str) -> Skill {
    Skill {
        name: name.to_owned(),
        description: format!("{name} desc"),
        display_name: None,
    }
}

const NO_OPTIONS: SlashOptions = SlashOptions {
    server_clears: false,
    smart_routing: false,
    routes_native_panes: false,
    claude_sdk_clears: false,
    rewinds: false,
    goal: false,
    workflows: false,
};

fn act(
    text: &str,
    attachments: bool,
    cfg: &SessionConfiguration,
    skills: &[Skill],
) -> Option<SlashAction> {
    slash_action(text, attachments, cfg, skills, &NO_OPTIONS)
}

fn codex() -> SessionConfiguration {
    SessionConfiguration {
        wrapper: Some("codex-native-ui".to_owned()),
        ..session("codex-native")
    }
}

fn names(commands: &[SlashCommand]) -> Vec<String> {
    commands
        .iter()
        .map(|c| format!("{}{}", c.prefix, c.name))
        .collect()
}

fn main_info() -> SlashOptions {
    let env =
        crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
    SlashOptions::from_info(&env["response"]).expect("decodes")
}

#[test]
fn catalog_and_menu_composition_follow_harness_prefixes_and_flags() {
    let catalog = SkillCatalog::from_value(&json!({
        "skills": [{"name": "triage", "description": "Triage", "display_name": "Triage"}, {"name": "bare"}],
        "warnings": ["warn", "warn", 3]
    }))
    .expect("decodes");
    assert_eq!(
        (
            catalog.skills[0].display_name.as_deref(),
            catalog.skills[1].description.as_str()
        ),
        (Some("Triage"), "")
    );
    assert_eq!(catalog.warnings, vec!["warn".to_owned()]);
    assert!(SkillCatalog::from_value(&json!({"warnings": []})).is_err());

    assert_eq!(
        names(&slash_commands(
            &session("openai-agents"),
            &[skill("review")],
            &NO_OPTIONS
        )),
        ["/context", "/mcp", "/new", "/side", "/help", "/review"]
    );
    assert_eq!(
        names(&slash_commands(&codex(), &[skill("review")], &NO_OPTIONS)),
        [
            "/compact",
            "/context",
            "/effort",
            "/model",
            "/mcp",
            "/permissions",
            "/new",
            "/side",
            "/help",
            "$review"
        ]
    );
    assert_eq!(
        names(&skill_commands(Some("native-codex"), &[skill("triage")])),
        ["$triage"]
    );

    let wf_skills = [skill("workflow"), skill("save-workflow"), skill("triage")];
    let skill_rows = |workflows| {
        let rows: Vec<_> = slash_commands(
            &session("claude-native"),
            &wf_skills,
            &SlashOptions {
                workflows,
                ..NO_OPTIONS
            },
        )
        .into_iter()
        .filter(|c| c.is_skill)
        .collect();
        names(&rows)
    };
    assert_eq!(skill_rows(false), ["/triage"]);
    assert_eq!(skill_rows(true), ["/workflow", "/save-workflow", "/triage"]);
    assert!(is_workflow_skill("save-workflow") && !is_workflow_skill("triage"));
    assert!(
        SlashOptions::from_info(&json!({"features": {"workflows": true}}))
            .unwrap()
            .workflows
    );

    let named = Skill {
        display_name: Some("Review PR".into()),
        ..skill("review-pr")
    };
    assert_eq!(
        slash_commands(&session("openai-agents"), &[named], &NO_OPTIONS)
            .last()
            .map(|c| c.description.as_str()),
        Some("Review PR \u{2014} review-pr desc")
    );
}

#[test]
fn invocation_matching_and_skill_dispatch() {
    let cmds = slash_commands(
        &session("openai-agents"),
        &[skill("review"), skill("review-pr")],
        &NO_OPTIONS,
    );
    let (cmd, args) =
        match_invocation("  /review-pr https://example.com/pr/1 ", &cmds).expect("match");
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

    let skills = [skill("review")];
    assert_eq!(
        act("/review diff", false, &session("openai-agents"), &skills),
        Some(SlashAction::RunSkill {
            name: "review".into(),
            arguments: "diff".into()
        })
    );
    assert_eq!(
        act("/review", false, &session("claude-native"), &skills),
        Some(SlashAction::SendText)
    );
    assert_eq!(
        act("$review", false, &session("codex-native"), &skills),
        Some(SlashAction::SendText)
    );
    assert_eq!(
        act("/review", true, &session("openai-agents"), &skills),
        None
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn builtin_clear_rewind_and_goal_dispatch() {
    let claude = session("claude-native");
    let sdk = session("claude-sdk");
    let codex = codex();
    assert_eq!(
        act("/compact", false, &claude, &[]),
        Some(SlashAction::SendText)
    );
    assert_eq!(
        act("/compact", false, &session("pi-native"), &[]),
        Some(SlashAction::Compact)
    );
    assert_eq!(
        act("/new", false, &claude, &[]),
        Some(SlashAction::NewSession)
    );
    assert_eq!(
        act("/model opus", false, &claude, &[]),
        Some(SlashAction::SetModel {
            model: Some("opus".into())
        })
    );
    assert_eq!(
        act("/model Default", false, &claude, &[]),
        Some(SlashAction::SetModel { model: None })
    );
    assert_eq!(
        act("/effort default", false, &codex, &[]),
        Some(SlashAction::SetEffort { effort: None })
    );
    assert_eq!(
        act("/side why?", false, &claude, &[]),
        Some(SlashAction::SideChat {
            question: "why?".into()
        })
    );
    assert_eq!(
        act("/side why?", false, &codex, &[]),
        Some(SlashAction::SendText)
    );
    assert_eq!(
        act("/permissions", false, &codex, &[]),
        Some(SlashAction::Permissions)
    );
    assert_eq!(act("/permissions", false, &claude, &[]), None);

    let options = main_info();
    assert!(options.server_clears && options.claude_sdk_clears && options.rewinds && !options.goal);
    assert_eq!(
        slash_action("/clear", false, &sdk, &[], &options),
        Some(SlashAction::Clear)
    );
    assert_eq!(
        slash_action(" /Rewind ", false, &sdk, &[], &options),
        Some(SlashAction::Rewind)
    );
    assert_eq!(slash_action("/rewind", true, &sdk, &[], &options), None);
    assert!(matches!(
        slash_action("/rewind 3", false, &sdk, &[], &options),
        Some(SlashAction::Show { .. })
    ));
    let codex_names = names(&slash_commands(&codex, &[], &options));
    assert!(
        codex_names.contains(&"/clear".to_owned()) && !codex_names.contains(&"/rewind".to_owned())
    );

    let older = SlashOptions::from_info(&json!({"session_event_types": ["clear"]})).unwrap();
    assert_eq!(slash_action("/clear", false, &sdk, &[], &older), None);
    assert_eq!(
        slash_action("/rewind", false, &sdk, &[skill("rewind")], &older),
        Some(SlashAction::RunSkill {
            name: "rewind".into(),
            arguments: String::new()
        })
    );

    let goal_on = SlashOptions {
        goal: true,
        ..NO_OPTIONS
    };
    assert_eq!(
        slash_action("/goal", false, &sdk, &[skill("goal")], &goal_on),
        Some(SlashAction::Goal)
    );
    assert_eq!(
        slash_action("/GOAL\n ship ", false, &sdk, &[], &goal_on),
        Some(SlashAction::SendGoal {
            message: "/goal ship".into()
        })
    );
    assert_eq!(slash_action("/goal", true, &sdk, &[], &goal_on), None);
    assert!(
        names(&slash_commands(&codex, &[skill("goal")], &goal_on)).contains(&"$goal".to_owned())
    );
}

#[test]
fn smart_routing_and_usage_reports() {
    let info = |body: Value| SlashOptions::from_info(&body).expect("decodes");
    assert!(!info(json!({"smart_routing_enabled": false})).smart_routing);
    assert!(info(json!({"smart_routing_enabled": true})).routes_native_panes);
    assert!(!info(json!({"smart_routing_enabled": true, "smart_routing_sources": {"external": false, "oss": false}})).routes_native_panes);

    let routes = SlashOptions {
        smart_routing: true,
        routes_native_panes: true,
        ..NO_OPTIONS
    };
    let agent = |h: &str| SessionConfiguration {
        agent_id: Some("a1".into()),
        ..session(h)
    };
    assert!(offers_smart_routing(&agent("openai-agents"), &routes));
    assert!(offers_smart_routing(&agent("native-codex"), &routes));
    assert!(!offers_smart_routing(&session("openai-agents"), &routes));
    assert!(!offers_smart_routing(&agent("pi-native"), &routes));
    assert!(!offers_smart_routing(
        &SessionConfiguration {
            parent_id: Some("p".into()),
            ..agent("openai-agents")
        },
        &routes
    ));
    assert!(!offers_smart_routing(
        &agent("claude-native"),
        &SlashOptions {
            routes_native_panes: false,
            ..routes
        }
    ));

    let cfg = SessionConfiguration {
        base_model: Some("gpt-5".into()),
        model_override: Some("o3".into()),
        ..session("codex-native")
    };
    let report = context_report(
        Some(&cfg),
        ContextUsage {
            tokens_used: Some(50_000),
            context_window: Some(200_000),
            items: 12,
        },
    );
    assert!(
        report.contains("Model: o3 (override)")
            && report.contains("50,000 / 200,000 tokens (25.0%)")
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
    assert_eq!(
        mcp_report(Some(&["github".to_owned()])),
        "MCP servers enabled for this session:\n\u{2022} github"
    );
    assert!(mcp_report(None).contains("not loaded yet"));
}
