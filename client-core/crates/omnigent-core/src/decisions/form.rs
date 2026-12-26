//! Typed decision forms: a flat MCP `requestedSchema` or an `AskUserQuestion` payload becomes a [`DecisionForm`], and answers are validated against it without coercion.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::ElicitationValue;
use serde_json::{Map, Number, Value};

use super::text_format::TextFormat;
use crate::macros::{
    build, choose, enum_table, lut, methods, pub_consts, pub_enums, pub_structs, table,
};
pub_consts! {
    pub const MAX_FORM_FIELDS: usize = 100 => "Most fields (schema properties or questions) one native form renders.";
    pub const MAX_FIELD_OPTIONS: usize = 1000 => "Most options one field offers.";
    const SCHEMA_KEYS: &str = "type properties required title description $schema additionalProperties";
    const PROPERTY_KEYS: &str = "type title description enum enumNames oneOf const format default minimum maximum minLength maxLength minItems maxItems items uniqueItems";
    const ITEMS_KEYS: [&str; 5] = ["type", "enum", "enumNames", "anyOf", "oneOf"];
    const CONST_OPTION_KEYS: [&str; 3] = ["const", "title", "description"];
}
methods! { fn has_key(keys: &str, name: &str) -> bool { keys.split(' ').any(|k| k == name) } }

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct FormOption {
        pub value: String, pub label: String, pub detail: String, #[cfg_attr(feature = "uniffi", uniffi(default))] pub preview: String,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent answer rules a schema or question sets one by one")] pub struct FormField {
        pub key: String, pub title: String, pub detail: String, pub kind: FieldKind,
        pub required: bool, pub options: Vec<FormOption>, pub allows_custom: bool,
        pub is_secret: bool, #[cfg_attr(feature = "uniffi", uniffi(default))] pub exact_text: bool,
        pub minimum: Option<f64>, pub maximum: Option<f64>, pub min_length: Option<u64>, pub max_length: Option<u64>,
        pub min_items: Option<u64>, pub max_items: Option<u64>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub format: Option<TextFormat>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub default_value: Option<ElicitationValue>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub accepts_notes: bool,
    }
}

impl FormOption {
    methods! { fn plain(value: String) -> Self { Self { label: value.clone(), value, detail: String::new(), preview: String::new() } } }
}
pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum FieldKind { Text, Number, Integer, Boolean, SingleChoice, MultipleChoice }
}
enum_table! {
    impl FieldKind;
    const fn label;
    impl Display;
    { Text => "text", Number => "number", Integer => "integer", Boolean => "boolean", SingleChoice => "single choice", MultipleChoice => "multiple choice" }
}
impl FormField {
    methods! {
        #[must_use] pub fn new(key: impl Into<String>, title: impl Into<String>, kind: FieldKind) -> Self => "A required field of `kind` with no options or constraints." {
            build! { Self { key: key.into(), title: title.into(), detail: String::new(), kind, required: true, options: Vec::new(), allows_custom: false, is_secret: false, accepts_notes: false, exact_text: false, minimum: None, maximum: None, min_length: None, max_length: None, min_items: None, max_items: None, format: None, default_value: None } }
        }
        fn offers(&self, value: &str) -> bool { self.options.iter().any(|o| o.value == value) }
        pub fn validate(&self, value: Option<&ElicitationValue>) -> Result<(), AnswerError> => "Checks one answer.\n# Errors\nThe first rule the answer breaks." {
            let field = || self.title.clone();
            let value = lut! { value; None | Some(ElicitationValue::Null) if self.required => return Err(AnswerError::Missing { field: field() }); None | Some(ElicitationValue::Null) => return Ok(()); Some(v) => v; };
            lut! { (self.kind, value);
                (FieldKind::Text | FieldKind::SingleChoice, ElicitationValue::Text(t)) => self.validate_text(t);
                (FieldKind::Number, ElicitationValue::Number(n)) => self.validate_number(*n);
                (FieldKind::Number | FieldKind::Integer, ElicitationValue::Integer(i)) => Number::from(*i).as_f64().ok_or_else(|| AnswerError::NotANumber { field: field() }).and_then(|n| self.validate_number(n));
                (FieldKind::Integer, ElicitationValue::Number(_)) => Err(AnswerError::NotAWholeNumber { field: field() });
                (FieldKind::Boolean, ElicitationValue::Bool(_)) => Ok(());
                (FieldKind::MultipleChoice, ElicitationValue::TextList(vs)) => self.validate_choices(vs);
                _ => Err(AnswerError::WrongType { field: field() });
            }
        }
        fn validate_text(&self, text: &str) -> Result<(), AnswerError> {
            let field = self.title.clone();
            if self.required && !self.exact_text && text.trim().is_empty() { return Err(AnswerError::Missing { field }); }
            let len = u64::try_from(text.chars().count()).unwrap_or(u64::MAX);
            if let Some(min) = self.min_length.filter(|m| len < *m) { return Err(AnswerError::TooShort { field, min }); }
            if let Some(max) = self.max_length.filter(|m| len > *m) { return Err(AnswerError::TooLong { field, max }); }
            if self.kind == FieldKind::SingleChoice && !self.allows_custom && !self.offers(text) { return Err(AnswerError::NotAnOption { field }); }
            if let Some(format) = self.format.filter(|f| !f.matches(text)) { return Err(AnswerError::WrongFormat { field, format }); }
            Ok(())
        }
        fn validate_number(&self, number: f64) -> Result<(), AnswerError> {
            let field = self.title.clone();
            if !number.is_finite() { return Err(AnswerError::NotANumber { field }); }
            if let Some(min) = self.minimum.filter(|m| number < *m) { return Err(AnswerError::BelowMinimum { field, min }); }
            if let Some(max) = self.maximum.filter(|m| number > *m) { return Err(AnswerError::AboveMaximum { field, max }); }
            Ok(())
        }
        fn validate_choices(&self, values: &[String]) -> Result<(), AnswerError> {
            let field = self.title.clone();
            let len = u64::try_from(values.len()).unwrap_or(u64::MAX);
            if len < self.min_items.unwrap_or_else(|| u64::from(self.required)) { return Err(AnswerError::TooFewChoices { field }); }
            if let Some(max) = self.max_items.filter(|m| len > *m) { return Err(AnswerError::TooManyChoices { field, max }); }
            let distinct: BTreeSet<&str> = values.iter().map(String::as_str).collect();
            if distinct.len() != values.len() || values.iter().any(|v| v.trim().is_empty()) { return Err(AnswerError::DuplicateOrEmptyChoices { field }); }
            if !self.allows_custom && !values.iter().all(|v| self.offers(v)) { return Err(AnswerError::ChoicesNotOffered { field }); }
            Ok(())
        }
        fn without_invalid_default(mut self) -> Self {
            if self.default_value.as_ref().is_some_and(|v| self.validate(Some(v)).is_err()) { self.default_value = None; }
            self
        }
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, thiserror::Error)] pub enum AnswerError {
        #[error("This response contains an unknown field.")] UnknownField { key: String },
        #[error("Answer {field}.")] Missing { field: String },
        #[error("{field} needs at least {min} characters.")] TooShort { field: String, min: u64 },
        #[error("{field} allows at most {max} characters.")] TooLong { field: String, max: u64 },
        #[error("Choose an available answer for {field}.")] NotAnOption { field: String },
        #[error("Enter a valid number for {field}.")] NotANumber { field: String },
        #[error("Enter a valid whole number for {field}.")] NotAWholeNumber { field: String },
        #[error("{field} must be at least {min}.")] BelowMinimum { field: String, min: f64 },
        #[error("{field} must be at most {max}.")] AboveMaximum { field: String, max: f64 },
        #[error("Choose an answer for {field}.")] TooFewChoices { field: String },
        #[error("Choose at most {max} answers for {field}.")] TooManyChoices { field: String, max: u64 },
        #[error("Choose distinct, nonempty answers for {field}.")] DuplicateOrEmptyChoices { field: String },
        #[error("Choose available answers for {field}.")] ChoicesNotOffered { field: String },
        #[error("Enter a valid answer for {field}.")] WrongType { field: String },
        #[error("Enter {} for {field}.", format.expected())] WrongFormat { field: String, format: TextFormat },
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum FormError {
        #[error("the schema is not a flat object schema")] NotAnObjectSchema,
        #[error("the form has no fields")] NoFields,
        #[error("the form has {count} fields, over the {MAX_FORM_FIELDS}-field limit")] TooManyFields { count: usize },
        #[error("the schema uses the unsupported keyword {keyword:?}")] UnsupportedSchemaKeyword { keyword: String },
        #[error("the schema keyword {keyword:?} is malformed")] MalformedSchemaKeyword { keyword: String },
        #[error("the schema requires the undefined field {field:?}")] RequiredFieldMissing { field: String },
        #[error("field {field:?} uses the unsupported keyword {keyword:?}")] UnsupportedKeyword { field: String, keyword: String },
        #[error("field {field:?} has a malformed {keyword:?} constraint")] MalformedConstraint { field: String, keyword: String },
        #[error("field {field:?} uses {keyword:?}, which does not apply to its type")] ConstraintNotApplicable { field: String, keyword: String },
        #[error("field {field:?} has the unsupported type {type_name:?}")] UnsupportedType { field: String, type_name: String },
        #[error("field {field:?} has malformed options")] MalformedOptions { field: String },
        #[error("field {field:?} needs the format {format:?}, which the app cannot check")] UnsupportedFormat { field: String, format: String },
        #[error("question {index} is malformed")] MalformedQuestion { index: usize },
    }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct FormProblem { pub field_key: Option<String>, pub error: AnswerError }
    #[derive(Debug, Clone, PartialEq)] pub struct DecisionForm { pub fields: Vec<FormField> }
}
impl DecisionForm {
    methods! {
        pub fn validate(&self, values: &BTreeMap<String, ElicitationValue>) -> Result<(), AnswerError> => "Checks a whole answer set: no unknown keys, then each field in order.\n# Errors\nThe first problem found." {
            self.problem(values).map_or(Ok(()), |p| Err(p.error))
        }
        #[must_use] pub fn problem(&self, values: &BTreeMap<String, ElicitationValue>) -> Option<FormProblem> => "The first problem with an answer set, with the key of the field it is about." {
            if let Some(key) = values.keys().find(|k| !self.fields.iter().any(|f| &f.key == *k)) {
                return Some(FormProblem { field_key: None, error: AnswerError::UnknownField { key: key.clone() } });
            }
            self.fields.iter().find_map(|f| f.validate(values.get(&f.key)).err().map(|error| FormProblem { field_key: Some(f.key.clone()), error }))
        }
        pub fn from_schema(schema: &Map<String, Value>) -> Result<Self, FormError> => "Parses a flat MCP `requestedSchema` object.\n# Errors\n[`FormError`] for any unsupported shape or constraint." {
            if let Some(keyword) = schema.keys().find(|k| !has_key(SCHEMA_KEYS, k)) { return Err(FormError::UnsupportedSchemaKeyword { keyword: keyword.clone() }); }
            if schema.get("type").is_some_and(|k| k.as_str() != Some("object")) { return Err(FormError::NotAnObjectSchema); }
            let properties = schema.get("properties").and_then(Value::as_object).ok_or(FormError::NotAnObjectSchema)?;
            if properties.is_empty() { return Err(FormError::NoFields); }
            if properties.len() > MAX_FORM_FIELDS { return Err(FormError::TooManyFields { count: properties.len() }); }
            if schema.get("additionalProperties").is_some_and(|v| !v.is_boolean()) { return Err(FormError::MalformedSchemaKeyword { keyword: "additionalProperties".to_owned() }); }
            let required = required_keys(schema)?;
            if let Some(missing) = required.iter().find(|k| !properties.contains_key(*k)) { return Err(FormError::RequiredFieldMissing { field: missing.clone() }); }
            let mut keys: Vec<&String> = properties.keys().collect();
            keys.sort();
            let fields = keys.into_iter().map(|key| {
                let prop = properties.get(key).and_then(Value::as_object).ok_or_else(|| FormError::unsupported_type(key, "non-object property"))?;
                let branch = without_null_branch(key, prop)?;
                parse_property(key, branch.as_ref().unwrap_or(prop), required.contains(key))
            }).collect::<Result<Vec<_>, _>>()?;
            Ok(Self { fields })
        }
        pub fn from_questions(payload: &Value) -> Result<Self, FormError> => "Parses an `AskUserQuestion` payload (`{\"questions\": [...]}`).\n# Errors\n[`FormError`] for malformed or empty questions." {
            let questions = payload.get("questions").and_then(Value::as_array).filter(|q| !q.is_empty()).ok_or(FormError::NoFields)?;
            if questions.len() > MAX_FORM_FIELDS { return Err(FormError::TooManyFields { count: questions.len() }); }
            let mut fields: Vec<FormField> = Vec::with_capacity(questions.len());
            for (index, question) in questions.iter().enumerate() {
                let field = parse_question(index, question)?;
                if !fields.iter().any(|k| k.key == field.key) { fields.push(field); }
            }
            Ok(Self { fields })
        }
    }
}
impl FormError {
    methods! {
        fn unsupported_kw(field: &str, keyword: &str) -> Self { Self::UnsupportedKeyword { field: field.to_owned(), keyword: keyword.to_owned() } }
        fn malformed_constraint(field: &str, keyword: &str) -> Self { Self::MalformedConstraint { field: field.to_owned(), keyword: keyword.to_owned() } }
        fn not_applicable(field: &str, keyword: &str) -> Self { Self::ConstraintNotApplicable { field: field.to_owned(), keyword: keyword.to_owned() } }
        fn unsupported_type(field: &str, type_name: &str) -> Self { Self::UnsupportedType { field: field.to_owned(), type_name: type_name.to_owned() } }
        fn malformed_opts(field: &str) -> Self { Self::MalformedOptions { field: field.to_owned() } }
    }
}
fn ordered<T: PartialOrd>(
    field: &str,
    keyword: &str,
    lower: Option<T>,
    upper: Option<T>,
) -> Result<(), FormError> {
    lut! { (lower, upper); (Some(l), Some(u)) if l > u => Err(FormError::malformed_constraint(field, keyword)); _ => Ok(()); }
}
methods! {
    fn required_keys(schema: &Map<String, Value>) -> Result<BTreeSet<String>, FormError> {
        let malformed = || FormError::MalformedSchemaKeyword { keyword: "required".to_owned() };
        lut! { schema.get("required"); None => Ok(BTreeSet::new()); Some(Value::Array(vs)) => vs.iter().map(|v| v.as_str().map(str::to_owned).ok_or_else(malformed)).collect(); Some(_) => Err(malformed()); }
    }
    fn bound(field: &str, property: &Map<String, Value>, keyword: &str) -> Result<Option<f64>, FormError> {
        property.get(keyword).map(|v| v.as_f64().filter(|n| v.is_number() && n.is_finite()).ok_or_else(|| FormError::malformed_constraint(field, keyword))).transpose()
    }
    fn count(field: &str, property: &Map<String, Value>, keyword: &str) -> Result<Option<u64>, FormError> {
        property.get(keyword).map(|v| v.as_u64().ok_or_else(|| FormError::malformed_constraint(field, keyword))).transpose()
    }
    fn string_options(field: &str, values: Option<&Value>) -> Result<Vec<String>, FormError> {
        let malformed = || FormError::malformed_opts(field);
        let values = values.and_then(Value::as_array).filter(|vs| !vs.is_empty() && vs.len() <= MAX_FIELD_OPTIONS).ok_or_else(malformed)?;
        let options: Vec<String> = values.iter().map(|v| v.as_str().map(str::to_owned).ok_or_else(malformed)).collect::<Result<_, _>>()?;
        if options.iter().map(String::as_str).collect::<BTreeSet<_>>().len() != options.len() { return Err(malformed()); }
        Ok(options)
    }
    fn enum_labels(property: &Map<String, Value>) -> Vec<Option<String>> {
        property.get("enumNames").and_then(Value::as_array).map(|ls| ls.iter().map(|l| l.as_str().map(str::to_owned)).collect()).unwrap_or_default()
    }
    fn labelled_options(key: &str, schema: &Map<String, Value>) -> Result<Vec<FormOption>, FormError> {
        let labels = enum_labels(schema);
        Ok(string_options(key, schema.get("enum"))?.into_iter().enumerate().map(|(i, value)| lut! { labels.get(i).cloned().flatten();
            Some(label) => build! { FormOption { label, value, detail: String::new(), preview: String::new() } };
            None => FormOption::plain(value);
        }).collect())
    }
    fn const_options(key: &str, keyword: &str, values: Option<&Value>) -> Result<Vec<FormOption>, FormError> {
        let (malformed, union) = (|| FormError::malformed_opts(key), || FormError::unsupported_kw(key, keyword));
        let entries = values.and_then(Value::as_array).filter(|es| !es.is_empty() && es.len() <= MAX_FIELD_OPTIONS).ok_or_else(malformed)?;
        let options = entries.iter().map(|entry| {
            let entry = entry.as_object().ok_or_else(union)?;
            if entry.keys().any(|n| !CONST_OPTION_KEYS.contains(&n.as_str())) { return Err(union()); }
            let value = entry.get("const").and_then(Value::as_str).ok_or_else(union)?;
            let text = |n: &str| lut! { entry.get(n); None => Ok(None); Some(Value::String(t)) => Ok(Some(t.clone())); Some(_) => Err(malformed()); };
            Ok(build! { FormOption { value: value.to_owned(), label: text("title")?.unwrap_or_else(|| value.to_owned()), detail: text("description")?.unwrap_or_default(), preview: String::new() } })
        }).collect::<Result<Vec<_>, FormError>>()?;
        if options.iter().map(|o| o.value.as_str()).collect::<BTreeSet<_>>().len() != options.len() { return Err(malformed()); }
        Ok(options)
    }
    fn array_options(key: &str, property: &Map<String, Value>) -> Result<Vec<FormOption>, FormError> {
        let unsupported = |kw: &str| FormError::unsupported_kw(key, kw);
        let items = property.get("items").and_then(Value::as_object).ok_or_else(|| unsupported("items"))?;
        if let Some(kw) = items.keys().find(|k| !ITEMS_KEYS.contains(&k.as_str())) { return Err(unsupported(kw)); }
        let titled = lut! { (items.get("anyOf"), items.get("oneOf")); (Some(_), Some(_)) => return Err(unsupported("oneOf")); (Some(o), None) => Some(("anyOf", o)); (None, Some(o)) => Some(("oneOf", o)); (None, None) => None; };
        if !items.get("type").map_or_else(|| titled.is_some(), |k| k.as_str() == Some("string")) { return Err(FormError::unsupported_type(key, "array of non-strings")); }
        lut! { titled;
            Some((kw, _)) if items.contains_key("enum") || items.contains_key("enumNames") => Err(FormError::not_applicable(key, kw));
            Some((kw, opts)) => const_options(key, kw, Some(opts));
            None => labelled_options(key, items);
        }
    }
    fn property_kind(key: &str, property: &Map<String, Value>) -> Result<(FieldKind, Vec<FormOption>), FormError> {
        let offers = ["enum", "oneOf", "const"].into_iter().filter(|k| property.contains_key(*k)).count();
        let declared = lut! { property.get("type"); None if offers > 0 => "string"; None => ""; Some(Value::String(k)) => k.as_str(); Some(_) => return Err(FormError::unsupported_type(key, "union")); };
        let (kind, options) = lut! { declared;
            "string" if offers > 1 => return Err(FormError::not_applicable(key, choose! { property.contains_key("oneOf") => "oneOf"; "const" }));
            "string" if property.contains_key("enum") => (FieldKind::SingleChoice, labelled_options(key, property)?);
            "string" if property.contains_key("oneOf") => (FieldKind::SingleChoice, const_options(key, "oneOf", property.get("oneOf"))?);
            "string" if property.contains_key("const") => (FieldKind::SingleChoice, vec![FormOption::plain(property.get("const").and_then(Value::as_str).ok_or_else(|| FormError::malformed_opts(key))?.to_owned())]);
            "string" => (FieldKind::Text, Vec::new()); "boolean" => (FieldKind::Boolean, Vec::new());
            "number" => (FieldKind::Number, Vec::new()); "integer" => (FieldKind::Integer, Vec::new());
            "array" => (FieldKind::MultipleChoice, array_options(key, property)?);
            other => return Err(FormError::unsupported_type(key, other));
        };
        if let Some(kw) = ["enum", "oneOf", "const"].into_iter().find(|k| property.contains_key(*k) && kind != FieldKind::SingleChoice) { return Err(FormError::not_applicable(key, kw)); }
        Ok((kind, options))
    }
    fn check_applicable(key: &str, property: &Map<String, Value>, kind: FieldKind) -> Result<(), FormError> {
        let groups: [(&[&str], bool); 4] = table! {
            (&["minimum", "maximum"], matches!(kind, FieldKind::Number | FieldKind::Integer)),
            (&["minLength", "maxLength"], matches!(kind, FieldKind::Text | FieldKind::SingleChoice)),
            (&["items", "minItems", "maxItems", "uniqueItems"], kind == FieldKind::MultipleChoice),
            (&["format"], kind == FieldKind::Text),
        };
        for (kws, applies) in groups { if !applies && let Some(kw) = kws.iter().find(|k| property.contains_key(**k)) { return Err(FormError::not_applicable(key, kw)); } }
        if property.get("uniqueItems").is_some_and(|u| !u.is_boolean()) { return Err(FormError::malformed_constraint(key, "uniqueItems")); }
        Ok(())
    }
    fn without_null_branch(key: &str, property: &Map<String, Value>) -> Result<Option<Map<String, Value>>, FormError> {
        let is_null = |k: &Value| k.as_str() == Some("null");
        if let Some(Value::Array(types)) = property.get("type") {
            let others: Vec<&Value> = types.iter().filter(|k| !is_null(k)).collect();
            return Ok(lut! { others.as_slice(); [only] if others.len() < types.len() => { let mut b = property.clone(); b.insert("type".to_owned(), (*only).clone()); Some(b) }; _ => None; });
        }
        let Some(branches) = property.get("anyOf") else { return Ok(None); };
        let union = || FormError::unsupported_kw(key, "anyOf");
        let branches = branches.as_array().ok_or_else(union)?;
        let others: Vec<&Value> = branches.iter().filter(|b| !b.as_object().is_some_and(|o| o.len() == 1 && o.get("type").is_some_and(is_null))).collect();
        let [other] = others.as_slice() else { return Err(union()); };
        if others.len() == branches.len() { return Err(union()); }
        let mut branch: Map<String, Value> = property.iter().filter(|(n, _)| n.as_str() != "anyOf").map(|(n, v)| (n.clone(), v.clone())).collect();
        for (n, v) in other.as_object().ok_or_else(union)? { branch.entry(n.clone()).or_insert_with(|| v.clone()); }
        Ok(Some(branch))
    }
    fn parse_property(key: &str, property: &Map<String, Value>, required: bool) -> Result<FormField, FormError> {
        if let Some(kw) = property.keys().find(|k| !has_key(PROPERTY_KEYS, k)) { return Err(FormError::unsupported_kw(key, kw)); }
        let (minimum, maximum) = (bound(key, property, "minimum")?, bound(key, property, "maximum")?);
        let (min_length, max_length) = (count(key, property, "minLength")?, count(key, property, "maxLength")?);
        let (min_items, max_items) = (count(key, property, "minItems")?, count(key, property, "maxItems")?);
        ordered(key, "minimum", minimum, maximum)?;
        ordered(key, "minLength", min_length, max_length)?;
        ordered(key, "minItems", min_items, max_items)?;
        let (kind, options) = property_kind(key, property)?;
        check_applicable(key, property, kind)?;
        let (format, default_value) = (text_format(key, property)?, schema_default(key, property, kind)?);
        let text = |n: &str| property.get(n).and_then(Value::as_str).map(str::to_owned);
        Ok(build! { FormField { detail: text("description").unwrap_or_default(), required, options, minimum, maximum, min_length, max_length, min_items, max_items, format, default_value, ..FormField::new(key, text("title").unwrap_or_else(|| key.to_owned()), kind) } }.without_invalid_default())
    }
    fn text_format(key: &str, property: &Map<String, Value>) -> Result<Option<TextFormat>, FormError> {
        let Some(value) = property.get("format") else { return Ok(None); };
        let name = value.as_str().ok_or_else(|| FormError::malformed_constraint(key, "format"))?;
        TextFormat::parse(name).map(Some).ok_or_else(|| FormError::UnsupportedFormat { field: key.to_owned(), format: name.to_owned() })
    }
    #[allow(clippy::as_conversions, clippy::cast_possible_truncation, reason = "checked whole and in i64")]
    fn whole_number(number: &Number) -> Option<i64> {
        const I64_BOUND: f64 = 9_223_372_036_854_775_808.0;
        number.as_i64().or_else(|| number.as_f64().filter(|v| v.fract() == 0.0 && (-I64_BOUND..I64_BOUND).contains(v)).map(|v| v as i64))
    }
    fn schema_default(key: &str, property: &Map<String, Value>, kind: FieldKind) -> Result<Option<ElicitationValue>, FormError> {
        let Some(value) = property.get("default").filter(|v| !v.is_null()) else { return Ok(None); };
        let malformed = || FormError::malformed_constraint(key, "default");
        Ok(Some(lut! { (kind, value);
            (FieldKind::Text | FieldKind::SingleChoice, Value::String(t)) => ElicitationValue::Text(t.clone());
            (FieldKind::Boolean, Value::Bool(f)) => ElicitationValue::Bool(*f);
            (FieldKind::Integer, Value::Number(n)) => ElicitationValue::Integer(whole_number(n).ok_or_else(malformed)?);
            (FieldKind::Number, Value::Number(n)) => n.as_i64().map_or_else(|| Ok(ElicitationValue::Number(n.as_f64().ok_or_else(malformed)?)), |i| Ok(ElicitationValue::Integer(i)))?;
            (FieldKind::MultipleChoice, Value::Array(vs)) => ElicitationValue::TextList(vs.iter().map(|v| v.as_str().map(str::to_owned)).collect::<Option<_>>().ok_or_else(malformed)?);
            _ => return Err(malformed());
        }))
    }
    const fn has_no_options(options: Option<&Value>) -> bool { lut! { options; None | Some(Value::Null) => true; Some(Value::Array(o)) => o.is_empty(); Some(_) => false; } }
    fn question_options(title: &str, raw_options: Option<&Value>) -> Result<Vec<FormOption>, FormError> {
        let malformed = || FormError::malformed_opts(title);
        let raw_options = raw_options.and_then(Value::as_array).filter(|o| o.len() <= MAX_FIELD_OPTIONS).ok_or_else(malformed)?;
        let (mut seen, mut options) = (BTreeSet::new(), Vec::with_capacity(raw_options.len()));
        for raw in raw_options {
            let opt = raw.as_object().ok_or_else(malformed)?;
            let label = opt.get("label").and_then(Value::as_str).filter(|l| !l.is_empty()).ok_or_else(malformed)?;
            if !seen.insert(label) { continue; }
            let text = |k: &str| opt.get(k).and_then(Value::as_str).unwrap_or_default().to_owned();
            options.push(build! { FormOption { value: label.to_owned(), label: label.to_owned(), detail: text("description"), preview: text("preview") } });
        }
        Ok(options)
    }
    fn parse_question(index: usize, question: &Value) -> Result<FormField, FormError> {
        let malformed = || FormError::MalformedQuestion { index };
        let obj = question.as_object().ok_or_else(malformed)?;
        let title = obj.get("question").and_then(Value::as_str).filter(|t| !t.is_empty()).ok_or_else(malformed)?;
        let flag = |n: &str| obj.get(n).and_then(Value::as_bool);
        let (multi, is_other, raw_options) = (flag("multiSelect") == Some(true), flag("isOther"), obj.get("options"));
        let supplied_id = obj.get("id").and_then(Value::as_str).unwrap_or_default();
        let field = build! { FormField {
            key: choose! { supplied_id.is_empty() => title; supplied_id }.to_owned(), title: title.to_owned(),
            detail: obj.get("header").and_then(Value::as_str).unwrap_or_default().to_owned(),
            is_secret: flag("isSecret") == Some(true), accepts_notes: flag("acceptsNotes") == Some(true),
            ..FormField::new(String::new(), String::new(), FieldKind::Text)
        } };
        if has_no_options(raw_options) {
            if is_other == Some(false) { return Err(FormError::malformed_opts(title)); }
            let ti = obj.get("textInput").filter(|i| i.is_object());
            let prefill = ti.and_then(|i| i.get("default")).and_then(Value::as_str).map(|t| ElicitationValue::Text(t.to_owned()));
            return Ok(build! { FormField { default_value: prefill, exact_text: ti.is_some(), ..field } }.without_invalid_default());
        }
        Ok(build! { FormField { kind: choose! { multi => FieldKind::MultipleChoice; FieldKind::SingleChoice }, options: question_options(title, raw_options)?, allows_custom: is_other != Some(false), ..field } })
    }
}
