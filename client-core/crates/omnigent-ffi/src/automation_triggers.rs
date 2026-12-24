//! Jira, Slack, GitHub, Linear and PagerDuty trigger automations.
//!
//! The editor's templates, the manager prompt, and the header that reopens a saved trigger in
//! its form. The rules are `omnigent_core::automation_triggers`'.

use omnigent_core::automation_triggers as core;
pub use omnigent_core::automation_triggers::{
    TriggerCondition, TriggerConfig, TriggerConfigContext, TriggerFields, TriggerMessageBudget,
    TriggerOperator, TriggerPollingTarget, TriggerPromptDisplay, TriggerPromptParts,
    TriggerScopeOperator, TriggerSource, TriggerWorker, WorkerPlacement,
};

/// The value an event names inline, e.g. "Review requested from [me]".
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerEventTarget {
    /// Shown before the input, e.g. "from".
    pub word: String,
    /// Label.
    pub label: String,
    /// Placeholder.
    pub placeholder: String,
    /// Shown when a required value is missing or invalid.
    pub hint: Option<String>,
    /// An empty value can't render a prompt; otherwise empty means anyone.
    pub required: bool,
}

/// An event a template can fire on.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerEvent {
    /// Id.
    pub id: String,
    /// Label, e.g. "Ticket created".
    pub label: String,
    /// Who can write what it watches, e.g. "create a ticket in this project".
    pub author_action: String,
    /// The scope's label for this event, e.g. "sender".
    #[uniffi(default)]
    pub scope_label: String,
    /// The scope's placeholder for this event.
    #[uniffi(default)]
    pub scope_placeholder: String,
    /// Shown before the scope and stripped from entries: `#`, `@` or empty.
    #[uniffi(default)]
    pub scope_prefix: String,
    /// The scope lists every member of one group.
    #[uniffi(default)]
    pub scope_is_group: bool,
    /// Condition fields this event doesn't offer.
    #[uniffi(default)]
    pub hidden_fields: Vec<String>,
    /// The inline value the event names.
    #[uniffi(default)]
    pub target: Option<TriggerEventTarget>,
    /// The help text above the builder.
    #[uniffi(default)]
    pub description: String,
}

/// An operator a condition field offers, with its wording for that field.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerOperatorChoice {
    /// The operator.
    pub operator: TriggerOperator,
    /// Its label, e.g. "is unassigned".
    pub label: String,
    /// It compares against nothing, so the row has no value.
    pub is_valueless: bool,
}

/// A scope operator a template offers.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerScopeOperatorChoice {
    /// The operator.
    pub operator: TriggerScopeOperator,
    /// Its label, e.g. "equals".
    pub label: String,
}

/// A field a condition row can test.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerConditionField {
    /// Id.
    pub id: String,
    /// Label.
    pub label: String,
    /// Its operators, the default first.
    pub operators: Vec<TriggerOperatorChoice>,
    /// Placeholder.
    pub placeholder: String,
    /// Set when the row also names the field it compares.
    #[uniffi(default)]
    pub name_placeholder: Option<String>,
}

/// A source's editor template.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TriggerTemplate {
    /// The source.
    pub source: TriggerSource,
    /// The gallery card's title.
    pub title: String,
    /// The gallery card's description.
    #[uniffi(default)]
    pub description: String,
    /// The prefilled automation name.
    pub name: String,
    /// Events, the default first.
    pub events: Vec<TriggerEvent>,
    /// The scope's field, e.g. "project".
    pub scope_label: String,
    /// The scope's placeholder.
    pub scope_placeholder: String,
    /// The scope operators offered, in order.
    #[uniffi(default)]
    pub scope_operators: Vec<TriggerScopeOperatorChoice>,
    /// Condition fields.
    pub fields: Vec<TriggerConditionField>,
    /// The instructions' placeholder.
    pub instructions_placeholder: String,
    /// The link-back toggle's label.
    pub link_back_label: String,
    /// What it watches, plural.
    pub item_plural: String,
    /// What the agent needs where it runs to reach the service.
    pub tools_example: String,
    /// The service's name, e.g. "Jira".
    pub service_name: String,
}

/// The trigger sources, in the page's order.
#[must_use]
#[uniffi::export]
pub fn trigger_sources() -> Vec<TriggerSource> {
    TriggerSource::ALL.to_vec()
}

fn event_record(source: TriggerSource, event: &core::TriggerEvent) -> TriggerEvent {
    let scope = core::trigger_scope(source, event.id);
    TriggerEvent {
        id: event.id.to_owned(),
        label: event.label.to_owned(),
        author_action: event.author_action.to_owned(),
        scope_label: scope.label.to_owned(),
        scope_placeholder: scope.placeholder.to_owned(),
        scope_prefix: scope.prefix.to_owned(),
        scope_is_group: scope.is_group,
        hidden_fields: event
            .hidden_fields
            .iter()
            .map(|field| (*field).to_owned())
            .collect(),
        target: event.target.as_ref().map(|target| TriggerEventTarget {
            word: target.word.to_owned(),
            label: target.label.to_owned(),
            placeholder: target.placeholder.to_owned(),
            hint: target.hint.map(str::to_owned),
            required: target.required,
        }),
        description: core::trigger_event_description(source, event.id),
    }
}

/// `source`'s editor template.
#[must_use]
#[uniffi::export]
pub fn trigger_template(source: TriggerSource) -> TriggerTemplate {
    let template = core::trigger_template(source);
    TriggerTemplate {
        source,
        title: template.title.to_owned(),
        description: template.description.to_owned(),
        name: template.name.to_owned(),
        events: template
            .events
            .iter()
            .map(|event| event_record(source, event))
            .collect(),
        scope_label: template.scope_label.to_owned(),
        scope_placeholder: template.scope_placeholder.to_owned(),
        scope_operators: template
            .scope_operators
            .iter()
            .map(|&operator| TriggerScopeOperatorChoice {
                operator,
                label: operator.label().to_owned(),
            })
            .collect(),
        fields: template
            .fields
            .iter()
            .map(|field| TriggerConditionField {
                id: field.id.to_owned(),
                label: field.label.to_owned(),
                operators: field
                    .operators
                    .iter()
                    .map(|&operator| TriggerOperatorChoice {
                        operator,
                        label: field.operator_label(operator).to_owned(),
                        is_valueless: operator.is_valueless(),
                    })
                    .collect(),
                placeholder: field.placeholder.to_owned(),
                name_placeholder: field.name_placeholder.map(str::to_owned),
            })
            .collect(),
        instructions_placeholder: template.instructions_placeholder.to_owned(),
        link_back_label: template.link_back_label.to_owned(),
        item_plural: template.item_plural.to_owned(),
        tools_example: template.tools_example.to_owned(),
        service_name: source.service_name().to_owned(),
    }
}

/// The id placeholder a trigger's session link carries.
#[must_use]
#[uniffi::export]
pub fn trigger_session_link_placeholder() -> String {
    core::SESSION_LINK_ID_PLACEHOLDER.to_owned()
}

/// `prompt` without its header line.
#[must_use]
#[uniffi::export]
pub fn strip_trigger_header(prompt: String) -> String {
    core::strip_trigger_header(&prompt).to_owned()
}

/// Instructions put back into a saved template's text.
#[must_use]
#[uniffi::export]
pub fn combine_trigger_prompt(user_prompt: String, system_prompt: Option<String>) -> String {
    core::combine_trigger_prompt(&user_prompt, system_prompt.as_deref())
}
