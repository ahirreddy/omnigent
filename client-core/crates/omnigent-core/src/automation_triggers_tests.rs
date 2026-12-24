//! Trigger templates, ported from `web/src/components/scheduled/triggerTemplates.test.ts`.

use serde_json::Value;

use super::*;

const LINK: &str = "https://omni.example.com/c/CONVERSATION_ID";

fn context() -> TriggerPromptContext {
    TriggerPromptContext {
        placement: WorkerPlacement::SameHost,
        session_link: LINK.into(),
        agent_id: None,
        model: None,
        effort: None,
        permission_mode: None,
        polling_interval_minutes: None,
        task_session: false,
        task_session_title: None,
        message_max_chars: None,
        workflow_ids: false,
    }
}

fn config_context() -> TriggerConfigContext {
    TriggerConfigContext {
        session_link: LINK.into(),
        polling_interval_minutes: None,
        task_session_title: None,
        message_max_chars: None,
        workflow_ids: false,
    }
}

fn row(field: &str, operator: TriggerOperator, value: &str) -> TriggerCondition {
    TriggerCondition {
        field: field.into(),
        operator,
        value: value.into(),
        name: None,
    }
}

fn fields() -> TriggerFields {
    TriggerFields {
        event: "created".into(),
        scope: "ES".into(),
        scope_operator: None,
        conditions: vec![row("label", Is, "omnigent")],
        target: None,
        instructions: "Investigate the ticket.".into(),
        link_back: true,
        link_back_touched: None,
    }
}

fn config(source: TriggerSource) -> TriggerConfig {
    let mut fields = empty_trigger_fields(source);
    fields.scope = "abc".into();
    fields.instructions = "Do the work.".into();
    TriggerConfig {
        source,
        fields,
        task_session: false,
        worker: TriggerWorker {
            placement: WorkerPlacement::SameHost,
            agent_id: None,
            model: String::new(),
            effort: String::new(),
            permission_mode: String::new(),
        },
    }
}

#[test]
fn completeness_reviewers_and_event_switching() {
    let with = |change: fn(&mut TriggerFields)| {
        let mut f = fields();
        change(&mut f);
        trigger_fields_complete(TriggerSource::Jira, &f, MAX_INSTRUCTIONS_CHARS)
    };
    assert!(with(|f| f.conditions.clear()));
    assert!(!with(|f| f.scope = " , ,".into()));
    assert!(!with(|f| f.conditions[0].value = " ".into()));
    assert!(with(|f| f.conditions = vec![row("assignee", Empty, "")]));
    assert!(!with(
        |f| f.conditions = vec![row("custom_field", Is, "Backend")]
    ));
    assert!(!with(|f| f.instructions.clear()));
    assert!(!with(|f| {
        f.scope = "ES, OPS".into();
        f.scope_operator = Some(TriggerScopeOperator::Is);
    }));
    assert!(with(|f| {
        f.scope = "ES, OPS".into();
        f.scope_operator = Some(TriggerScopeOperator::In);
    }));
    // Budget counts UTF-16 code units, matching JS string length.
    let mut emoji = fields();
    emoji.instructions = "\u{1F642}".repeat(1_000);
    assert!(trigger_fields_complete(TriggerSource::Jira, &emoji, 2_000));
    emoji.instructions.push('x');
    assert!(!trigger_fields_complete(TriggerSource::Jira, &emoji, 2_000));

    let mut review = with_trigger_event(TriggerSource::Github, &fields(), "review");
    review.scope = "acme/app".into();
    assert_eq!(review.target.as_deref(), Some("me"));
    assert!(!review.link_back);
    for (reviewer, valid) in [
        ("@octocat", true),
        ("acme/team", true),
        ("", false),
        ("a/b/c", false),
    ] {
        review.target = Some(reviewer.into());
        assert_eq!(
            trigger_fields_complete(TriggerSource::Github, &review, MAX_INSTRUCTIONS_CHARS),
            valid
        );
    }
    assert_eq!(
        parse_github_reviewer("acme/team"),
        Some(GithubReviewer::Team("acme".into(), "team".into()))
    );
    assert_eq!(parse_github_reviewer(" ME "), Some(GithubReviewer::Me));

    let mut slack = empty_trigger_fields(TriggerSource::Slack);
    slack.scope = "#eng".into();
    slack.conditions = vec![row("author", Is, "@bot"), row("text", Contains, "error")];
    let dm = with_trigger_event(TriggerSource::Slack, &slack, "dm");
    assert_eq!(dm.scope, "");
    assert_eq!(dm.conditions, vec![row("text", Contains, "error")]);
    assert_eq!(
        with_trigger_event(TriggerSource::Slack, &dm, "group_dm").scope_operator,
        Some(TriggerScopeOperator::In)
    );
    assert_eq!(strip_scope_prefix("#eng, ##bugs", "#"), "eng, bugs");
    assert_eq!(slack_channels("eng, C0123ABCD"), "#eng, C0123ABCD");
    assert_eq!(
        slack_people("alice, @Alice, U0123ABCD"),
        ["@alice", "U0123ABCD"]
    );
}

#[test]
fn compiles_jira_and_github_queries() {
    assert_eq!(
        split_jql_order_by(r#"summary ~ "order by" order by updated"#),
        (
            r#"summary ~ "order by""#.to_owned(),
            "order by updated".to_owned()
        )
    );
    assert_eq!(
        split_jql_order_by("project = SHORDER"),
        ("project = SHORDER".to_owned(), String::new())
    );

    let jql = compile_jira_jql(&TriggerFields {
        scope: "ES".into(),
        conditions: vec![
            row("label", IsNot, "wontfix"),
            row("assignee", Is, "me"),
            row("jql", Matches, "priority = Highest ORDER BY created DESC"),
            TriggerCondition {
                name: Some("ES Component".into()),
                ..row("custom_field", Is, "Backend")
            },
            TriggerCondition {
                name: Some("cf[10010]".into()),
                ..row("custom_field", Empty, "")
            },
        ],
        ..fields()
    });
    assert_eq!(
        jql,
        r#"project = "ES" AND (labels is EMPTY OR labels != "wontfix") AND assignee = currentUser() AND (priority = Highest) AND "ES Component" = "Backend" AND cf[10010] is EMPTY"#
    );
    assert_eq!(
        compile_jira_jql(&TriggerFields {
            scope: "ES, OPS".into(),
            conditions: vec![],
            ..fields()
        }),
        r#"project in ("ES", "OPS")"#
    );
    assert_eq!(
        jira_assignee(Some("unassigned")),
        (
            "assignee CHANGED TO EMPTY".to_owned(),
            "assignee is EMPTY".to_owned()
        )
    );

    let issue = compile_github_query(&TriggerFields {
        event: "issue".into(),
        scope: "acme/app".into(),
        conditions: vec![
            row("label", Is, "good first issue"),
            row("label", IsNot, "wontfix"),
            row("author", IsNot, "@dependabot"),
            row("qualifiers", Matches, "no:assignee"),
        ],
        ..fields()
    });
    assert_eq!(
        issue,
        r#"repo:acme/app is:issue label:"good first issue" -label:wontfix -author:dependabot no:assignee"#
    );
    let review = compile_github_query(&TriggerFields {
        event: "review".into(),
        scope: "acme/app".into(),
        target: Some("me".into()),
        conditions: vec![row("reviewer", IsNot, "acme/core")],
        ..fields()
    });
    assert_eq!(
        review,
        "repo:acme/app is:pr is:open -is:draft user-review-requested:@me -team-review-requested:acme/core"
    );
}

#[test]
fn describes_linear_and_pagerduty_filters() {
    assert_eq!(
        describe_linear_filter(&TriggerFields {
            scope: "ENG".into(),
            conditions: vec![
                row("label", Is, "Bug"),
                row("status", IsNot, "Done"),
                row("assignee", Empty, ""),
                row("text", NotContains, "flaky"),
            ],
            ..fields()
        }),
        r#"that have label "Bug", don't have status "Done", are unassigned and don't have "flaky" in the title or description"#
    );
    assert_eq!(
        describe_pagerduty_filter(&TriggerFields {
            scope: "Checkout API".into(),
            conditions: vec![
                row("urgency", Is, "high"),
                row("assignee", Is, "Me"),
                row("title", Contains, "database"),
            ],
            ..fields()
        }),
        r#"that have urgency "high", are assigned to you and have "database" in the title"#
    );
}

#[test]
fn headers_round_trip_escape_comments_and_reject_tampering() {
    for source in TriggerSource::ALL {
        let cfg = config(source);
        let saved = encode_trigger_prompt(&cfg, &config_context());
        assert_eq!(decode_trigger_prompt(&saved), Some(cfg.clone()));
        assert!(is_trigger_prompt(&saved) && trigger_prompt_source(&saved) == Some(source));
        assert_eq!(
            strip_trigger_header(&saved),
            render_trigger_config_prompt(&cfg, &config_context())
        );
    }
    let mut rich = config(TriggerSource::Jira);
    rich.fields.conditions = vec![TriggerCondition {
        name: Some("ES Component".into()),
        ..row("custom_field", IsNot, "<-->")
    }];
    rich.fields.target = Some("me".into());
    rich.fields.event = "assigned".into();
    rich.task_session = true;
    rich.worker.placement = WorkerPlacement::Managed;
    let saved = encode_trigger_prompt(&rich, &config_context());
    let header = saved.lines().next().unwrap_or_default();
    assert!(header.contains("\\u003c--\\u003e") && !header.contains("<-->"));
    assert_eq!(decode_trigger_prompt(&saved), Some(rich));

    let jira = encode_trigger_prompt(&config(TriggerSource::Jira), &config_context());
    let unsigned = jira.replace(
        &format!(
            ",\"fingerprint\":\"{}\"",
            trigger_fingerprint(&config(TriggerSource::Jira), strip_trigger_header(&jira))
        ),
        "",
    );
    for edited in [
        strip_trigger_header(&jira).to_owned(),
        jira.replace("omnigent-trigger v1", "omnigent-trigger v2"),
        jira.replace("\"scope\":\"abc\"", "\"scope\":\"xyz\""),
        jira.replace("Do the work.", "Do nothing."),
        unsigned.clone(),
    ] {
        assert_eq!(decode_trigger_prompt(&edited), None);
    }
    assert!(
        has_trigger_header(&unsigned) && !has_trigger_header("<!-- omnigent-trigger v1 -->\nBody")
    );
}

#[test]
fn splits_displays_and_computes_message_budgets() {
    let prompt = render_trigger_prompt(TriggerSource::Jira, &fields(), &context());
    let parts = split_trigger_prompt(&prompt);
    assert_eq!(parts.user_prompt, "Investigate the ticket.");
    assert_eq!(
        combine_trigger_prompt(&parts.user_prompt, parts.system_prompt.as_deref()),
        prompt
    );
    assert_eq!(split_trigger_prompt("Summarize.").system_prompt, None);
    assert_eq!(read_trigger_message_max_chars(&prompt), Some(32_000));

    let saved = encode_trigger_prompt(&config(TriggerSource::Linear), &config_context());
    assert_eq!(
        trigger_prompt_display(&saved, true),
        TriggerPromptDisplay {
            text: "Do the work.".into(),
            instructions_only: true
        }
    );
    let stale = trigger_prompt_display(&saved.replace("Do the work.", "Other."), true);
    assert!(!stale.instructions_only && !stale.text.contains("omnigent-trigger"));

    let host = |long| TriggerPollingTarget::Host {
        name: "laptop".into(),
        long_messages: long,
    };
    let full = trigger_message_budget(32_000, &host(true), None);
    assert_eq!(
        (full.message_max_chars, full.instructions_max_chars),
        (32_000, 16_000)
    );
    assert_eq!(full.upgrade_hint, None);
    let old = trigger_message_budget(0, &host(true), None);
    assert_eq!(
        (old.message_max_chars, old.instructions_max_chars),
        (8_000, 2_000)
    );
    assert!(old.upgrade_hint.is_some());
    assert!(
        trigger_message_budget(32_000, &host(false), None)
            .upgrade_hint
            .is_some()
    );
    assert!(
        trigger_message_budget(32_000, &TriggerPollingTarget::ManagedSandbox, None)
            .upgrade_hint
            .is_some()
    );
    assert_eq!(
        trigger_message_budget(32_000, &host(false), Some(32_000)).upgrade_hint,
        None
    );
}

/// Prompts and headers rendered by main's own `triggerTemplates.ts`.
const MAIN_PROMPTS: &str = include_str!("../../../fixtures/automations/main-trigger-prompts.json");

#[test]
fn renders_and_encodes_byte_for_byte_as_the_web() {
    assert_eq!(cyrb53("a"), "1c2ba782c97901");
    assert_eq!(cyrb53("\u{e9}\u{1F642} mixed\n"), "014c80285df9dd");

    let cases: Value = serde_json::from_str(MAIN_PROMPTS).unwrap_or_default();
    let cases = cases.as_array().cloned().unwrap_or_default();
    assert_eq!(cases.len(), 14);
    for case in &cases {
        let name = case["name"].as_str().unwrap_or_default();
        let config = case["config"]
            .as_object()
            .and_then(|raw| decode_config(raw).ok());
        let Some(config) = config else {
            panic!("{name}: config did not decode")
        };
        let ctx = &case["ctx"];
        let num = |k: &str| ctx[k].as_u64().and_then(|v| u32::try_from(v).ok());
        let context = TriggerConfigContext {
            session_link: ctx["sessionLink"].as_str().unwrap_or_default().to_owned(),
            polling_interval_minutes: num("pollingIntervalMinutes"),
            task_session_title: ctx["taskSessionTitle"].as_str().map(str::to_owned),
            message_max_chars: num("messageMaxChars"),
            workflow_ids: ctx["workflowIdSupported"].as_bool().unwrap_or(false),
        };
        let encoded = case["encoded"].as_str().unwrap_or_default();
        let body = render_trigger_config_prompt(&config, &context);
        assert_eq!(body, strip_trigger_header(encoded), "{name}: body");
        assert_eq!(
            encode_trigger_prompt(&config, &context),
            encoded,
            "{name}: header"
        );
        assert_eq!(
            decode_trigger_prompt(encoded),
            Some(config),
            "{name}: decode"
        );
        assert_eq!(
            is_task_session_trigger_prompt(&body),
            case["taskSession"].as_bool().unwrap_or_default(),
            "{name}"
        );
        let split = split_trigger_prompt(&body);
        assert_eq!(
            split.system_prompt.map(|_| split.user_prompt),
            case["splitUserPrompt"].as_str().map(str::to_owned),
            "{name}: split"
        );
    }
}

#[test]
fn workflow_ids_attach_and_sync_on_worker_calls() {
    let id = "0123456789abcdef0123456789abcdef";
    let other = "1123456789abcdef0123456789abcdef";
    let run = crate::workflows::saved_workflow_message("/", id, "First", "", false);
    let updated = crate::workflows::saved_workflow_message("/", other, "Next", "", false);
    let render = |instructions: &str, workflow_ids: bool, task_session: bool| {
        render_trigger_prompt(
            TriggerSource::Jira,
            &TriggerFields {
                instructions: instructions.into(),
                ..fields()
            },
            &TriggerPromptContext {
                task_session,
                workflow_ids,
                ..context()
            },
        )
    };
    let saved = render(&run, true, false);
    assert!(saved.contains(&format!(", workflow_id \"{id}\"")));
    for omitted in [
        render(&run, false, false),
        render("Review.", true, false),
        render(&run, true, true),
    ] {
        assert!(!omitted.contains("workflow_id"));
    }

    let parts = split_trigger_prompt(&saved);
    let changed = combine_trigger_prompt(&updated, parts.system_prompt.as_deref());
    assert_eq!(
        sync_trigger_workflow_id(&changed, true),
        render(&updated, true, false)
    );
    assert_eq!(
        sync_trigger_workflow_id(&saved, false),
        render(&run, false, false)
    );
    let cleared = combine_trigger_prompt("Review.", parts.system_prompt.as_deref());
    assert_eq!(
        sync_trigger_workflow_id(&cleared, true),
        render("Review.", true, false)
    );
    let mixed = saved.replacen(
        "For each other",
        "Use sys_session_create again. For each other",
        1,
    );
    assert_eq!(sync_trigger_workflow_id(&mixed, false), mixed);

    let duplicate = format!("{run}{}Read later.", PER_ITEM_HEADINGS.instructions);
    let unsplit = render(&duplicate, true, false);
    assert!(split_trigger_prompt(&unsplit).system_prompt.is_none());
    assert!(prompt_may_run_saved_workflow(&unsplit) && !prompt_may_run_saved_workflow(&cleared));
    assert_eq!(
        sync_trigger_workflow_id(&unsplit, false),
        render(&duplicate, false, false)
    );
}
