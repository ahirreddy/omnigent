//! Trigger templates, ported from `web/src/components/scheduled/triggerTemplates.test.ts`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::Value;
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
    TriggerConfig {
        source,
        fields: f,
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
fn completeness_queries_and_slack_helpers() {
    let (is, in_op) = (
        Some(TriggerScopeOperator::Is),
        Some(TriggerScopeOperator::In),
    );
    for_cases! { (scope, op, cond, want) in {
        ("ES", None, "", true); (" , ,", None, "label:x", false);
        ("ES", None, "assignee:", true); ("ES, OPS", is, "", false); ("ES, OPS", in_op, "", true);
    } {
        let mut f = fields();
        (f.scope, f.scope_operator) = (scope.into(), op);
        f.conditions = cond.split_once(':').map(|(k, v)| row(k, if v.is_empty() { Empty } else { Is }, v)).into_iter().collect();
        assert_eq!(trigger_fields_complete(TriggerSource::Jira, &f, MAX_INSTRUCTIONS_CHARS), want);
    }}
    let mut rev = with_trigger_event(TriggerSource::Github, &fields(), "review");
    rev.scope = "acme/app".into();
    let mut slack = empty_trigger_fields(TriggerSource::Slack);
    (slack.scope, slack.conditions) = (
        "#eng".into(),
        vec![row("author", Is, "@bot"), row("text", Contains, "err")],
    );
    let dm = with_trigger_event(TriggerSource::Slack, &slack, "dm");
    let (a, b) = split_jql_order_by(r#"summary ~ "order by" order by updated"#);
    let mut f = fields();
    f.conditions = vec![
        row("label", IsNot, "wontfix"),
        row("assignee", Is, "me"),
        TriggerCondition {
            name: Some("cf[10010]".into()),
            ..row("custom_field", Empty, "")
        },
    ];
    let jql = compile_jira_jql(&f);
    (f.event, f.scope, f.target, f.conditions) = (
        "review".into(),
        "acme/app".into(),
        Some("me".into()),
        vec![row("reviewer", IsNot, "acme/core")],
    );
    let gh = compile_github_query(&f);
    f.conditions = vec![row("label", Is, "Bug"), row("assignee", Empty, "")];
    let lin = describe_linear_filter(&f);
    f.conditions = vec![row("urgency", Is, "high"), row("title", Contains, "db")];
    assert!(!rev.link_back);
    eqs! {
        (rev.target.as_deref(), parse_github_reviewer("acme/team")) => (Some("me"), Some(GithubReviewer::Team("acme".into(), "team".into())));
        (dm.scope.as_str(), dm.conditions.len(), slack_people("alice, @Alice, U0123ABCD")) => ("", 1, vec!["@alice".to_owned(), "U0123ABCD".to_owned()]);
        (a.as_str(), b.as_str()) => (r#"summary ~ "order by""#, "order by updated");
        jql => r#"project = "ES" AND (labels is EMPTY OR labels != "wontfix") AND assignee = currentUser() AND cf[10010] is EMPTY"#;
        gh => "repo:acme/app is:pr is:open -is:draft user-review-requested:@me -team-review-requested:acme/core";
        (lin.as_str(), describe_pagerduty_filter(&f).as_str()) => (r#"that have label "Bug" and are unassigned"#, r#"that have urgency "high" and have "db" in the title"#);
    }
}

#[test]
fn headers_budgets_and_workflow_sync() {
    let cc = cfg_ctx();
    let mut rich = config(TriggerSource::Jira);
    rich.fields.conditions = vec![TriggerCondition {
        name: Some("ES".into()),
        ..row("custom_field", IsNot, "<-->")
    }];
    (rich.fields.target, rich.task_session) = (Some("me".into()), true);
    let saved = encode_trigger_prompt(&rich, &cc);
    let jira = encode_trigger_prompt(&config(TriggerSource::Jira), &cc);
    let fp = trigger_fingerprint(&config(TriggerSource::Jira), strip_trigger_header(&jira));
    let unsigned = jira.replace(&format!(",\"fingerprint\":\"{fp}\""), "");
    let d = trigger_prompt_display(
        &encode_trigger_prompt(&config(TriggerSource::Linear), &cc),
        true,
    );
    let host = |long| TriggerPollingTarget::Host {
        name: "h".into(),
        long_messages: long,
    };
    for_cases! { (tgt, sv, max, hint) in {
        (host(true), None, 32_000, false); (host(false), None, 8_000, true); (host(false), Some(32_000), 32_000, false);
    } { let b = trigger_message_budget(32_000, &tgt, sv); assert_eq!((b.message_max_chars, b.upgrade_hint.is_some()), (max, hint)); }}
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
    let changed = combine_trigger_prompt(
        &upd,
        split_trigger_prompt(&with_wf).system_prompt.as_deref(),
    );
    let dup = format!("{run}{}Read later.", PER_ITEM_HEADINGS.instructions);
    let unsplit = render(&dup, true, false);
    asserts! {
        saved.lines().next().unwrap_or_default().contains("\\u003c--\\u003e");
        has_trigger_header(&unsigned); d.instructions_only;
        with_wf.contains(&format!(", workflow_id \"{id}\"")); !render(&run, true, true).contains("workflow_id");
        prompt_may_run_saved_workflow(&unsplit);
    }
    eqs! {
        (decode_trigger_prompt(&saved), decode_trigger_prompt(&jira.replace("Do the work.", "Other.")), decode_trigger_prompt(&unsigned)) => (Some(rich), None, None);
        d.text => "Do the work.";
        (sync_trigger_workflow_id(&changed, true), sync_trigger_workflow_id(&with_wf, false), sync_trigger_workflow_id(&unsplit, false)) => (render(&upd, true, false), render(&run, false, false), render(&dup, false, false));
    }
}

#[test]
fn web_parity_matches_fixtures() {
    eqs! { cyrb53("a") => "1c2ba782c97901"; cyrb53("\u{e9}\u{1F642} mixed\n") => "014c80285df9dd"; }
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
        let sp = split_trigger_prompt(&body);
        assert!(is_trigger_prompt(enc) && trigger_prompt_source(enc) == Some(cfg.source));
        eqs! {
            body => strip_trigger_header(enc); encode_trigger_prompt(&cfg, &cc) => enc; decode_trigger_prompt(enc) => Some(cfg.clone());
            is_task_session_trigger_prompt(&body) => c["taskSession"].as_bool().unwrap_or(false);
            sp.system_prompt.map(|_| sp.user_prompt) => c["splitUserPrompt"].as_str().map(str::to_owned);
        }
    }
}
