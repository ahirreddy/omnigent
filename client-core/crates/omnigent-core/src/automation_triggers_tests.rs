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
    let worker = TriggerWorker {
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
        worker,
    }
}

#[test]
fn completeness_queries_and_slack_helpers() {
    let jira = TriggerSource::Jira;
    let is = Some(TriggerScopeOperator::Is);
    let in_op = Some(TriggerScopeOperator::In);
    for (scope, op, cond, want) in [
        ("ES", None, "", true),
        (" , ,", None, "label:x", false),
        ("ES", None, "assignee:", true),
        ("ES, OPS", is, "", false),
        ("ES, OPS", in_op, "", true),
    ] {
        let mut f = fields();
        (f.scope, f.scope_operator) = (scope.into(), op);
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
    let mut rev = with_trigger_event(TriggerSource::Github, &fields(), "review");
    rev.scope = "acme/app".into();
    assert_eq!((rev.target.as_deref(), rev.link_back), (Some("me"), false));
    assert_eq!(
        parse_github_reviewer("acme/team"),
        Some(GithubReviewer::Team("acme".into(), "team".into()))
    );
    let mut slack = empty_trigger_fields(TriggerSource::Slack);
    slack.scope = "#eng".into();
    slack.conditions = vec![row("author", Is, "@bot"), row("text", Contains, "err")];
    let dm = with_trigger_event(TriggerSource::Slack, &slack, "dm");
    assert_eq!((dm.scope.as_str(), dm.conditions.len()), ("", 1));
    assert_eq!(
        slack_people("alice, @Alice, U0123ABCD"),
        ["@alice", "U0123ABCD"]
    );
    let (a, b) = split_jql_order_by(r#"summary ~ "order by" order by updated"#);
    assert_eq!(
        (a.as_str(), b.as_str()),
        (r#"summary ~ "order by""#, "order by updated")
    );
    let mut f = fields();
    f.conditions = vec![
        row("label", IsNot, "wontfix"),
        row("assignee", Is, "me"),
        TriggerCondition {
            name: Some("cf[10010]".into()),
            ..row("custom_field", Empty, "")
        },
    ];
    let want_jql = r#"project = "ES" AND (labels is EMPTY OR labels != "wontfix") AND assignee = currentUser() AND cf[10010] is EMPTY"#;
    assert_eq!(compile_jira_jql(&f), want_jql);
    (f.event, f.scope, f.target) = ("review".into(), "acme/app".into(), Some("me".into()));
    f.conditions = vec![row("reviewer", IsNot, "acme/core")];
    let want_gh = "repo:acme/app is:pr is:open -is:draft user-review-requested:@me -team-review-requested:acme/core";
    assert_eq!(compile_github_query(&f), want_gh);
    f.conditions = vec![row("label", Is, "Bug"), row("assignee", Empty, "")];
    assert_eq!(
        describe_linear_filter(&f),
        r#"that have label "Bug" and are unassigned"#
    );
    f.conditions = vec![row("urgency", Is, "high"), row("title", Contains, "db")];
    assert_eq!(
        describe_pagerduty_filter(&f),
        r#"that have urgency "high" and have "db" in the title"#
    );
}

#[test]
fn headers_budgets_and_workflow_sync() {
    let cc = cfg_ctx();
    let mut rich = config(TriggerSource::Jira);
    let cf = TriggerCondition {
        name: Some("ES".into()),
        ..row("custom_field", IsNot, "<-->")
    };
    rich.fields.conditions = vec![cf];
    (rich.fields.target, rich.task_session) = (Some("me".into()), true);
    let saved = encode_trigger_prompt(&rich, &cc);
    assert!(
        saved
            .lines()
            .next()
            .unwrap_or_default()
            .contains("\\u003c--\\u003e")
    );
    assert_eq!(decode_trigger_prompt(&saved), Some(rich));
    let jira = encode_trigger_prompt(&config(TriggerSource::Jira), &cc);
    assert_eq!(
        decode_trigger_prompt(&jira.replace("Do the work.", "Other.")),
        None
    );
    let fp = trigger_fingerprint(&config(TriggerSource::Jira), strip_trigger_header(&jira));
    let unsigned = jira.replace(&format!(",\"fingerprint\":\"{fp}\""), "");
    assert_eq!(decode_trigger_prompt(&unsigned), None);
    assert!(has_trigger_header(&unsigned));
    let lin = encode_trigger_prompt(&config(TriggerSource::Linear), &cc);
    let d = trigger_prompt_display(&lin, true);
    assert_eq!(
        (d.text.as_str(), d.instructions_only),
        ("Do the work.", true)
    );
    let host = |long| TriggerPollingTarget::Host {
        name: "h".into(),
        long_messages: long,
    };
    for (tgt, sv, max, hint) in [
        (host(true), None, 32_000, false),
        (host(false), None, 8_000, true),
        (host(false), Some(32_000), 32_000, false),
    ] {
        let b = trigger_message_budget(32_000, &tgt, sv);
        assert_eq!((b.message_max_chars, b.upgrade_hint.is_some()), (max, hint));
    }
    let (id, other) = (
        "0123456789abcdef0123456789abcdef",
        "1123456789abcdef0123456789abcdef",
    );
    let run = crate::workflows::saved_workflow_message("/", id, "First", "", false);
    let upd = crate::workflows::saved_workflow_message("/", other, "Next", "", false);
    let render = |instr: &str, wf: bool, task: bool| {
        let mut f = fields();
        f.instructions = instr.into();
        render_trigger_prompt(TriggerSource::Jira, &f, &ctx(task, wf))
    };
    let with_wf = render(&run, true, false);
    assert!(with_wf.contains(&format!(", workflow_id \"{id}\"")));
    assert!(!render(&run, true, true).contains("workflow_id"));
    let sys = split_trigger_prompt(&with_wf).system_prompt;
    let changed = combine_trigger_prompt(&upd, sys.as_deref());
    assert_eq!(
        sync_trigger_workflow_id(&changed, true),
        render(&upd, true, false)
    );
    assert_eq!(
        sync_trigger_workflow_id(&with_wf, false),
        render(&run, false, false)
    );
    let dup = format!("{run}{}Read later.", PER_ITEM_HEADINGS.instructions);
    let unsplit = render(&dup, true, false);
    assert!(prompt_may_run_saved_workflow(&unsplit));
    assert_eq!(
        sync_trigger_workflow_id(&unsplit, false),
        render(&dup, false, false)
    );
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
        let is_task = c["taskSession"].as_bool().unwrap_or(false);
        assert_eq!(is_task_session_trigger_prompt(&body), is_task);
        let sp = split_trigger_prompt(&body);
        let want_sp = c["splitUserPrompt"].as_str().map(str::to_owned);
        assert_eq!(sp.system_prompt.map(|_| sp.user_prompt), want_sp);
    }
}
