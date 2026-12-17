import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What the user has entered into a decision card so far: form answers and the "Tell the agent
/// instead" reply. Kept per card id and shared by the inline card, the dock and the iPhone sheet,
/// so a half-written answer survives scrolling, paging and size-class changes. A field the user
/// has not touched reads its default.
struct FormDraft: Hashable {
  var text: [String: String] = [:]
  var selected: [String: [String]] = [:]
  /// An empty entry means Other is selected and waiting for the user to type.
  var custom: [String: String] = [:]
  var sessionTags: [String: [AnswerSessionTag]] = [:]
  var booleans: [String: Bool] = [:]
  /// Notes on answers, for fields that take one.
  var notes: [String: String] = [:]
  /// The reply for "Tell the agent instead".
  var feedback = ""
  /// The reply field is open.
  var isComposingFeedback = false

  /// The text a text or number field shows: what was typed, else its default.
  func text(for field: FormField) -> String {
    if let typed = text[field.key] { return typed }
    switch field.defaultValue {
    case .text(let value): return value
    case .integer(let value): return String(value)
    case .number(let value): return String(value)
    case .bool, .textList, .null, nil: return ""
    }
  }

  /// The options a choice field has selected: what was chosen, else its default.
  func selection(for field: FormField) -> [String] {
    if let chosen = selected[field.key] { return chosen }
    switch field.defaultValue {
    case .text(let value): return [value]
    case .textList(let values): return values
    case .bool, .integer, .number, .null, nil: return []
    }
  }

  /// A yes-or-no field's answer: what was chosen, else its default; `nil` while unanswered.
  func booleanAnswer(for field: FormField) -> ElicitationValue? {
    if let chosen = booleans[field.key] { return .bool(value: chosen) }
    if case .bool = field.defaultValue { return field.defaultValue }
    return nil
  }

  /// A problem the UI itself can see: unparseable numbers and missing required answers.
  /// Constraint checks (lengths, ranges, item counts, formats) are the core's validator.
  func localProblem(for fields: [FormField]) -> String? {
    fields.lazy.compactMap { problem(for: $0)?.message }.first
  }

  /// The local problem with one field, shown under that field.
  func problem(for field: FormField) -> FieldProblem? {
    switch field.kind {
    case .number, .integer:
      return numberProblem(for: field)
    case .text:
      return field.required && !field.exactText && text(for: field).isEmpty
        ? .missing(Self.sentence("Enter \(field.title)")) : nil
    case .boolean:
      return field.required && booleanAnswer(for: field) == nil
        ? .missing(Self.sentence("Choose Yes or No for \(field.title)")) : nil
    case .singleChoice, .multipleChoice:
      return field.required && value(for: field) == nil
        ? .missing(Self.sentence("Choose an answer for \(field.title)")) : nil
    }
  }

  /// Why Submit is off, or `nil` when it can be sent. A harness question names the first one
  /// still unanswered as the web does ("Answer question 2 (Platforms) to submit"); another form
  /// gives its first field's problem. A validator problem no field shows stands as it is.
  func submitBlockedReason(
    for fields: [FormField], asQuestions: Bool, validatorProblem: String?
  ) -> String? {
    for (index, field) in fields.enumerated() {
      guard let problem = problem(for: field) else { continue }
      guard asQuestions, !problem.isInvalid else { return problem.message }
      let header = field.detail.trimmingCharacters(in: .whitespacesAndNewlines)
      return "Answer question \(index + 1)\(header.isEmpty ? "" : " (\(header))") to submit"
    }
    return validatorProblem
  }

  /// `text` ending as a sentence: a full stop unless a question's own mark already ends it.
  static func sentence(_ text: String) -> String {
    text.last.map { ".?!".contains($0) } == true ? text : text + "."
  }

  private func numberProblem(for field: FormField) -> FieldProblem? {
    let raw = text(for: field).trimmingCharacters(in: .whitespaces)
    if raw.isEmpty { return field.required ? .missing(Self.sentence("Enter \(field.title)")) : nil }
    if field.kind == .integer, Int64(raw) == nil {
      return .invalid("\(field.title) must be a whole number.")
    }
    if field.kind == .number, Double(raw).map(\.isFinite) != true {
      return .invalid("\(field.title) must be a number.")
    }
    return nil
  }

  /// The field a keyless validator message is about (older validators), so it shows next to
  /// that field: the field whose title the message names (the longest, when titles overlap).
  /// `nil` keeps it with Submit.
  nonisolated static func field(for message: String, in fields: [FormField]) -> FormField? {
    fields.filter { !$0.title.isEmpty && message.localizedCaseInsensitiveContains($0.title) }
      .max { $0.title.count < $1.title.count }
  }

  /// The typed answers. Fields left empty are omitted.
  func values(for fields: [FormField]) -> [String: ElicitationValue] {
    var values: [String: ElicitationValue] = [:]
    for field in fields {
      if let value = value(for: field) { values[field.key] = value }
    }
    return values
  }

  private func value(for field: FormField) -> ElicitationValue? {
    let raw = custom[field.key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    let other = AnswerSessionTag.expand(raw, tags: sessionTags[field.key, default: []])
    switch field.kind {
    case .text:
      // An editor's text is the answer even when empty.
      let raw = text(for: field)
      return raw.isEmpty && !field.exactText ? nil : .text(value: raw)
    case .integer:
      return Int64(text(for: field).trimmingCharacters(in: .whitespaces))
        .map { .integer(value: $0) }
    case .number:
      guard let number = Double(text(for: field).trimmingCharacters(in: .whitespaces)),
        number.isFinite
      else { return nil }
      return .number(value: number)
    case .boolean:
      return booleanAnswer(for: field)
    case .singleChoice:
      if field.allowsCustom, !other.isEmpty { return .text(value: other) }
      return selection(for: field).first.map { .text(value: $0) }
    case .multipleChoice:
      let chosen = selection(for: field)
      var choices = field.options.map(\.value).filter { chosen.contains($0) }
      if field.allowsCustom, !other.isEmpty, !choices.contains(other) { choices.append(other) }
      return choices.isEmpty ? nil : .textList(values: choices)
    }
  }
}

/// The fields of a form decision, laid out as native controls. Each field's problem shows right
/// under it: the local one first, else the validator's when it names that field.
struct DecisionFormFields {
  let fields: [FormField]
  @NativeValue var draft: FormDraft
  let cardID: String
  var isQuestion = false
  var validatorProblem: @MainActor () -> (key: String, message: String)? = { nil }

  func makeView(in context: NativeViewContext) -> NativeView {
    let form = NativeStack(spacing: Theme.Spacing.large)
    for field in fields {
      let id = "\(context.decisionIDPrefix)request-field"
      let section = NativeStack(spacing: Theme.Spacing.small)
      let title = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      title.append(
        contentLabel(field.title, font: context.font(.callout, weight: .semibold)), share: 1)
      title.append(
        contentLabel(
          field.required ? "Required" : "Optional", font: context.font(.caption1),
          color: .secondaryText))
      section.append(title)
      if !field.detail.isEmpty {
        section.append(
          contentLabel(field.detail, font: context.font(.caption1), color: .secondaryText))
      }
      section.append(control(for: field, in: context))
      section.append(
        ObservedContent {
          guard let problem = problem(for: field) else { return nil }
          return contentCaption(
            problem.message, symbol: "exclamationmark.circle", in: context,
            color: problem.isInvalid ? Theme.failure.resolve(in: context) : .secondaryText
          )
          .named("\(id)-problem-\(cardID)-\(field.key)")
        })
      form.append(section.named("\(id)-\(cardID)-\(field.key)"))
    }
    return form
  }

  private func problem(for field: FormField) -> FieldProblem? {
    if let local = draft.problem(for: field) { return local }
    guard let problem = validatorProblem(), problem.key == field.key else { return nil }
    return .invalid(problem.message)
  }

  private func control(for field: FormField, in context: NativeViewContext) -> NativeView {
    switch field.kind {
    case .text, .number, .integer:
      return textControl(field, in: context)
    case .boolean:
      let answer = booleanBinding(field)
      let selection = NativeValue<Int>(
        get: {
          switch answer.value {
          case .unanswered: -1
          case .answeredYes: 0
          case .answeredNo: 1
          }
        }, set: { answer.value = $0 == 0 ? .answeredYes : ($0 == 1 ? .answeredNo : .unanswered) })
      return NativeStack(
        alignment: .start,
        views: [
          ContentSegments(field.title, labels: ["Yes", "No"], selection: selection, in: context)
        ])
    case .singleChoice, .multipleChoice:
      return choiceControls(field, in: context)
    }
  }

  private func choiceControls(_ field: FormField, in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.tiny)
    let prefix = context.decisionIDPrefix
    appendOptions(for: field, to: column, in: context)
    if field.allowsCustom { column.append(otherAnswer(field, in: context)) }
    if let hint = FormFieldHint.choices(field) {
      column.append(contentLabel(hint, font: context.font(.caption1), color: .secondaryText))
    }
    if field.options.contains(where: { !$0.preview.isEmpty }) {
      column.append(
        ObservedContent {
          guard let option = draft.previewedOption(for: field) else { return nil }
          return OptionPreview(option: option).makeView(in: context)
            .named("\(prefix)request-field-preview-\(cardID)-\(field.key)")
        })
    }
    if field.acceptsNotes {
      let notes = ContentField(
        "Notes (optional)",
        text: NativeValue(
          get: { draft.notes[field.key, default: ""] }, set: { draft.notes[field.key] = $0 }),
        lines: 1...4, in: context
      ).navigatingWithTab()
      notes.describeContent("Notes for \(field.title)")
      column.append(notes.named("\(prefix)request-field-notes-\(cardID)-\(field.key)"))
    }
    return column
  }

  private func textControl(_ field: FormField, in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.small)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let binding = textBinding(field)
    let editor: ContentField
    if field.isSecret {
      editor = ContentField(field.title, text: binding, secure: true, in: context)
    } else if let format = field.format {
      editor = ContentField(FormFieldHint.placeholder(format), text: binding, in: context)
      editor.textEntry(for: format)
    } else if field.kind == .text {
      editor = ContentField(
        field.title, text: binding, lines: field.exactText ? 4...12 : 1...6, in: context
      )
      .navigatingWithTab()
    } else {
      editor = ContentField(
        field.kind == .integer ? "Whole number" : "Number", text: binding, in: context)
      #if os(iOS)
        editor.field.keyboardType = field.kind == .integer ? .numberPad : .decimalPad
      #endif
    }
    editor.describeContent(field.title)
    line.append(editor, share: 1)
    if let format = field.format, format == .date || format == .dateTime {
      line.append(FormDateEntry(format: format, title: field.title, text: binding, in: context))
    }
    column.append(line)
    if let maxLength = field.maxLength, field.kind == .text {
      column.append(
        ObservedContent {
          let count = binding.value.unicodeScalars.count
          return contentLabel(
            "\(count) of \(maxLength) characters", font: context.font(.caption2),
            color: UInt64(count) > maxLength ? Theme.failure.resolve(in: context) : .secondaryText)
        })
    }
    if let hint = FormFieldHint.range(field) {
      column.append(contentLabel(hint, font: context.font(.caption1), color: .secondaryText))
    }
    return column
  }

  private func textBinding(_ field: FormField) -> NativeValue<String> {
    NativeValue(get: { draft.text(for: field) }, set: { draft.text[field.key] = $0 })
  }

  /// A yes/no answer; `unanswered` is distinct from No.
  private enum YesNo: Hashable {
    case unanswered
    case answeredYes
    case answeredNo
  }

  private func booleanBinding(_ field: FormField) -> NativeValue<YesNo> {
    NativeValue(
      get: {
        switch draft.booleanAnswer(for: field) {
        case .bool(value: true): .answeredYes
        case .bool(value: false): .answeredNo
        default: .unanswered
        }
      },
      set: { answer in
        switch answer {
        case .answeredYes: draft.booleans[field.key] = true
        case .answeredNo: draft.booleans[field.key] = false
        case .unanswered: draft.booleans[field.key] = nil
        }
      })
  }

  private func otherAnswer(_ field: FormField, in context: NativeViewContext) -> NativeView {
    let text = NativeValue(
      get: { draft.custom[field.key, default: ""] },
      set: { draft.setCustom($0, for: field) })
    let editor = ContentField(
      "Type your answer", text: text, secure: field.isSecret, lines: 1...6, in: context
    ).navigatingWithTab()
    let id = "\(context.decisionIDPrefix)request-field-other-\(cardID)-\(field.key)"
    editor.identifyEditor("\(id)-input")
    editor.describeContent("Other answer for \(field.title)")
    editor.onActivate = {
      if draft.custom[field.key] == nil { draft.setCustom("", for: field) }
    }

    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(
      ObservedContent(
        reading: { draft.custom[field.key] != nil },
        render: { selected in
          OptionRow(
            option: FormOption(value: "Other"), isMultiple: field.kind == .multipleChoice,
            isSelected: selected
          ) {
            if field.kind == .multipleChoice, draft.custom[field.key] != nil {
              draft.setCustom(nil, for: field)
            } else {
              editor.onActivate?()
              editor.focus()
            }
          }.makeView(in: context).named(id)
        }))
    if !field.isSecret, isQuestion, let directory = context.answerSessionDirectory {
      row.append(
        AnswerSessionField(
          editor: editor, text: text,
          tags: NativeValue(
            get: { draft.sessionTags[field.key, default: []] },
            set: { draft.sessionTags[field.key] = $0 }), directory: directory), share: 1)
    } else {
      row.append(editor, share: 1)
    }
    return row
  }
}
