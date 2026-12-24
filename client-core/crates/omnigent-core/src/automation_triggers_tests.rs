//! Trigger templates, ported from `web/src/components/scheduled/triggerTemplates.test.ts`.

use serde_json::Value;

use super::*;

const LINK: &str = "https://omni.example.com/c/CONVERSATION_ID";
const MAIN_PROMPTS: &str = include_str!("../../../fixtures/automations/main-trigger-prompts.json");

fn ctx(task: bool, wf: bool) -> TriggerPromptContext {
    TriggerPromptContext {
        placement: WorkerPlacement::SameHost,
        session_link: LINK.into(),
        agent_id: None,
        model: None,
        effort: None,
        permission_mode: None,
        polling_interval_minutes: None,
        task_session: task,
        task_session_title: None,
        message_max_chars: None,
        workflow_ids: wf,
    }
}

fn cfg_ctx() -> TriggerConfigContext {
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
    let mut f = empty_trigger_fields(source);
    (f.scope, f.instructions) = ("abc".into(), "Do the work.".into());
    let w = TriggerWorker {
        placement: WorkerPlacement::SameHost,
        agent_id: None,
        model: String::new(),
        effort: String::new(),
        permission_mode: String::new(),
    };
    TriggerConfig {
        source,
        fields: f,
        task_session: false,
        worker: w,
    }
}

#[test]
fn completeness_reviewers_and_event_switching() {
    let jira = TriggerSource::Jira;
    let (is, in_op) = (
        Some(TriggerScopeOperator::Is),
        Some(TriggerScopeOperator::In),
    );
    for (scope, op, cond, instr, want) in [
        ("ES", None, "", "Do", true),
        (" , ,", None, "label:x", "Do", false),
        ("ES", None, "label: ", "Do", false),
        ("ES", None, "assignee:", "Do", true),
        ("ES", None, "custom_field:B", "Do", false),
        ("ES", None, "", "", false),
        ("ES, OPS", is, "", "Do", false),
        ("ES, OPS", in_op, "", "Do", true),
    ] {
        let mut f = fields();
        (f.scope, f.scope_operator, f.instructions) = (scope.into(), op, instr.into());
        f.conditions = cond
            .split_once(':')
            .map(|(k, v)| row(k, if v.is_empty() { Empty } else { Is }, v))
            .into_iter()
            .collect();
        assert_eq!(
            trigger_fields_complete(jira, &f, MAX_INSTRUCTIONS_CHARS),
            want
        );
    }
    let mut emoji = fields();
    emoji.instructions = "\u{1F642}".repeat(1_000);
    assert!(trigger_fields_complete(jira, &emoji, 2_000));
    emoji.instructions.push('x');
    assert!(!trigger_fields_complete(jira, &emoji, 2_000));

    let mut rev = with_trigger_event(TriggerSource::Github, &fields(), "review");
    rev.scope = "acme/app".into();
    assert_eq!((rev.target.as_deref(), rev.link_back), (Some("me"), false));
    for (r, ok) in [
        ("@octocat", true),
        ("acme/team", true),
        ("", false),
        ("a/b/c", false),
    ] {
        rev.target = Some(r.into());
        assert_eq!(
            trigger_fields_complete(TriggerSource::Github, &rev, MAX_INSTRUCTIONS_CHARS),
            ok
        );
    }
    assert_eq!(
        parse_github_reviewer("acme/team"),
        Some(GithubReviewer::Team("acme".into(), "team".into()))
    );
    assert_eq!(parse_github_reviewer(" ME "), Some(GithubReviewer::Me));

    let mut slack = empty_trigger_fields(TriggerSource::Slack);
    (slack.scope, slack.conditions) = (
        "#eng".into(),
        vec![row("author", Is, "@bot"), row("text", Contains, "error")],
    );
    let dm = with_trigger_event(TriggerSource::Slack, &slack, "dm");
    assert_eq!((dm.scope.as_str(), dm.conditions.len()), ("", 1));
    assert_eq!(
        with_trigger_event(TriggerSource::Slack, &dm, "group_dm").scope_operator,
        in_op
    );
    assert_eq!(strip_scope_prefix("#eng, ##bugs", "#"), "eng, bugs");
    assert_eq!(slack_channels("eng, C0123ABCD"), "#eng, C0123ABCD");
    assert_eq!(
        slack_people("alice, @Alice, U0123ABCD"),
        ["@alice", "U0123ABCD"]
    );
}

#[test]
fn compiles_jira_github_linear_and_pagerduty_queries() {
    let (a, b) = split_jql_order_by(r#"summary ~ "order by" order by updated"#);
    assert_eq!(
        (a.as_str(), b.as_str()),
        (r#"summary ~ "order by""#, "order by updated")
    );
    assert_eq!(split_jql_order_by("project = SHORDER").1, "");

    let named = |n: &str, op, v| TriggerCondition {
        name: Some(n.into()),
        ..row("custom_field", op, v)
    };
    let mut f = fields();
    f.conditions = vec![
        row("label", IsNot, "wontfix"),
        row("assignee", Is, "me"),
        row("jql", Matches, "priority = Highest ORDER BY created DESC"),
        named("ES Component", Is, "Backend"),
        named("cf[10010]", Empty, ""),
    ];
    let want_jql = r#"project = "ES" AND (labels is EMPTY OR labels != "wontfix") AND assignee = currentUser() AND (priority = Highest) AND "ES Component" = "Backend" AND cf[10010] is EMPTY"#;
    assert_eq!(compile_jira_jql(&f), want_jql);
    (f.scope, f.conditions) = ("ES, OPS".into(), vec![]);
    assert_eq!(compile_jira_jql(&f), r#"project in ("ES", "OPS")"#);
    let (ch, cur) = jira_assignee(Some("unassigned"));
    assert_eq!(
        (ch.as_str(), cur.as_str()),
        ("assignee CHANGED TO EMPTY", "assignee is EMPTY")
    );

    (f.event, f.scope) = ("issue".into(), "acme/app".into());
    f.conditions = vec![
        row("label", Is, "good first issue"),
        row("label", IsNot, "wontfix"),
        row("author", IsNot, "@dependabot"),
        row("qualifiers", Matches, "no:assignee"),
    ];
    assert_eq!(
        compile_github_query(&f),
        r#"repo:acme/app is:issue label:"good first issue" -label:wontfix -author:dependabot no:assignee"#
    );
    (f.event, f.target, f.conditions) = (
        "review".into(),
        Some("me".into()),
        vec![row("reviewer", IsNot, "acme/core")],
    );
    assert_eq!(
        compile_github_query(&f),
        "repo:acme/app is:pr is:open -is:draft user-review-requested:@me -team-review-requested:acme/core"
    );

    f.scope = "ENG".into();
    f.conditions = vec![
        row("label", Is, "Bug"),
        row("status", IsNot, "Done"),
        row("assignee", Empty, ""),
        row("text", NotContains, "flaky"),
    ];
    assert_eq!(
        describe_linear_filter(&f),
        r#"that have label "Bug", don't have status "Done", are unassigned and don't have "flaky" in the title or description"#
    );
    f.scope = "Checkout API".into();
    f.conditions = vec![
        row("urgency", Is, "high"),
        row("assignee", Is, "Me"),
        row("title", Contains, "database"),
    ];
    assert_eq!(
        describe_pagerduty_filter(&f),
        r#"that have urgency "high", are assigned to you and have "database" in the title"#
    );
}

#[test]
fn headers_displays_and_message_budgets() {
    let cc = cfg_ctx();
    let mut rich = config(TriggerSource::Jira);
    rich.fields.conditions = vec![TriggerCondition {
        name: Some("ES Component".into()),
        ..row("custom_field", IsNot, "<-->")
    }];
    (rich.fields.target, rich.fields.event, rich.task_session) =
        (Some("me".into()), "assigned".into(), true);
    rich.worker.placement = WorkerPlacement::Managed;
    let saved = encode_trigger_prompt(&rich, &cc);
    let hdr = saved.lines().next().unwrap_or_default();
    assert!(hdr.contains("\\u003c--\\u003e") && !hdr.contains("<-->"));
    assert_eq!(decode_trigger_prompt(&saved), Some(rich));

    let jira = encode_trigger_prompt(&config(TriggerSource::Jira), &cc);
    let fp = trigger_fingerprint(&config(TriggerSource::Jira), strip_trigger_header(&jira));
    let unsigned = jira.replace(&format!(",\"fingerprint\":\"{fp}\""), "");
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

    let prompt = render_trigger_prompt(TriggerSource::Jira, &fields(), &ctx(false, false));
    let parts = split_trigger_prompt(&prompt);
    assert_eq!(parts.user_prompt, "Investigate the ticket.");
    assert_eq!(
        combine_trigger_prompt(&parts.user_prompt, parts.system_prompt.as_deref()),
        prompt
    );
    assert_eq!(split_trigger_prompt("Summarize.").system_prompt, None);
    assert_eq!(read_trigger_message_max_chars(&prompt), Some(32_000));

    let lin = encode_trigger_prompt(&config(TriggerSource::Linear), &cc);
    let d = trigger_prompt_display(&lin, true);
    assert_eq!(
        (d.text.as_str(), d.instructions_only),
        ("Do the work.", true)
    );
    let stale = trigger_prompt_display(&lin.replace("Do the work.", "Other."), true);
    assert!(!stale.instructions_only && !stale.text.contains("omnigent-trigger"));

    let host = |long| TriggerPollingTarget::Host {
        name: "laptop".into(),
        long_messages: long,
    };
    let sbx = TriggerPollingTarget::ManagedSandbox;
    for (cap, tgt, sv, max, instr, hint) in [
        (32_000, host(true), None, 32_000, 16_000, false),
        (0, host(true), None, 8_000, 2_000, true),
        (32_000, host(false), None, 8_000, 2_000, true),
        (32_000, sbx, None, 8_000, 2_000, true),
        (32_000, host(false), Some(32_000), 32_000, 16_000, false),
    ] {
        let b = trigger_message_budget(cap, &tgt, sv);
        assert_eq!(
            (
                b.message_max_chars,
                b.instructions_max_chars,
                b.upgrade_hint.is_some()
            ),
            (max, instr, hint)
        );
    }
}

#[test]
fn web_parity_matches_fixtures() {
    assert_eq!(cyrb53("a"), "1c2ba782c97901");
    assert_eq!(cyrb53("\u{e9}\u{1F642} mixed\n"), "014c80285df9dd");
    let parsed: Value = serde_json::from_str(MAIN_PROMPTS).unwrap();
    let cases = parsed.as_array().unwrap();
    assert_eq!(cases.len(), 14);
    for c in cases {
        let name = c["name"].as_str().unwrap();
        let cfg = decode_config(c["config"].as_object().unwrap())
            .unwrap_or_else(|e| panic!("{name}: {e:?}"));
        let x = &c["ctx"];
        let num = |k: &str| x[k].as_u64().and_then(|v| u32::try_from(v).ok());
        let cc = TriggerConfigContext {
            session_link: x["sessionLink"].as_str().unwrap_or_default().into(),
            polling_interval_minutes: num("pollingIntervalMinutes"),
            task_session_title: x["taskSessionTitle"].as_str().map(str::to_owned),
            message_max_chars: num("messageMaxChars"),
            workflow_ids: x["workflowIdSupported"].as_bool().unwrap_or(false),
        };
        let enc = c["encoded"].as_str().unwrap();
        let body = render_trigger_config_prompt(&cfg, &cc);
        assert_eq!(body, strip_trigger_header(enc), "{name}");
        assert_eq!(encode_trigger_prompt(&cfg, &cc), enc, "{name}");
        assert_eq!(decode_trigger_prompt(enc), Some(cfg.clone()), "{name}");
        assert!(is_trigger_prompt(enc) && trigger_prompt_source(enc) == Some(cfg.source));
        assert_eq!(
            is_task_session_trigger_prompt(&body),
            c["taskSession"].as_bool().unwrap_or(false)
        );
        let sp = split_trigger_prompt(&body);
        assert_eq!(
            sp.system_prompt.map(|_| sp.user_prompt),
            c["splitUserPrompt"].as_str().map(str::to_owned)
        );
    }
}

#[test]
fn workflow_ids_attach_and_sync_on_worker_calls() {
    let (id, other) = (
        "0123456789abcdef0123456789abcdef",
        "1123456789abcdef0123456789abcdef",
    );
    let run = crate::workflows::saved_workflow_message("/", id, "First", "", false);
    let updated = crate::workflows::saved_workflow_message("/", other, "Next", "", false);
    let render = |instr: &str, wf: bool, task: bool| {
        let mut f = fields();
        f.instructions = instr.into();
        render_trigger_prompt(TriggerSource::Jira, &f, &ctx(task, wf))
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
    let sys = split_trigger_prompt(&saved).system_prompt;
    let changed = combine_trigger_prompt(&updated, sys.as_deref());
    let cleared = combine_trigger_prompt("Review.", sys.as_deref());
    assert_eq!(
        sync_trigger_workflow_id(&changed, true),
        render(&updated, true, false)
    );
    assert_eq!(
        sync_trigger_workflow_id(&saved, false),
        render(&run, false, false)
    );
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

    let dup = format!("{run}{}Read later.", PER_ITEM_HEADINGS.instructions);
    let unsplit = render(&dup, true, false);
    assert!(split_trigger_prompt(&unsplit).system_prompt.is_none());
    assert!(prompt_may_run_saved_workflow(&unsplit) && !prompt_may_run_saved_workflow(&cleared));
    assert_eq!(
        sync_trigger_workflow_id(&unsplit, false),
        render(&dup, false, false)
    );
}
