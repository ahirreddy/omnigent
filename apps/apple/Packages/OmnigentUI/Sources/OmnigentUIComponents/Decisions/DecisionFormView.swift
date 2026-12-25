import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct FormDraft: Hashable {
  var text: [String: String] = [:]
  var selected: [String: [String]] = [:]
  var custom: [String: String] = [:]
  var sessionTags: [String: [AnswerSessionTag]] = [:]
  var booleans: [String: Bool] = [:]
  var notes: [String: String] = [:]
  var feedback = ""
  var isComposingFeedback = false

  func text(for field: FormField) -> String {
    if let typed = text[field.key] { return typed }
    switch field.defaultValue {
    case .text(let value): return value
    case .integer(let value): return String(value)
    case .number(let value): return String(value)
    case .bool, .textList, .null, nil: return ""
    }
  }

  func selection(for field: FormField) -> [String] {
    if let chosen = selected[field.key] { return chosen }
    switch field.defaultValue {
    case .text(let value): return [value]
    case .textList(let values): return values
    case .bool, .integer, .number, .null, nil: return []
    }
  }

  func booleanAnswer(for field: FormField) -> ElicitationValue? {
    if let chosen = booleans[field.key] { return .bool(value: chosen) }
    return if case .bool = field.defaultValue { field.defaultValue } else { nil }
  }

  func localProblem(for fields: [FormField]) -> String? {
    fields.lazy.compactMap { problem(for: $0)?.message }.first
  }

  func problem(for field: FormField) -> FieldProblem? {
    switch field.kind {
    case .number, .integer:
      let raw = text(for: field).trimmingCharacters(in: .whitespaces)
      if raw.isEmpty {
        return field.required ? .missing(Self.sentence("Enter \(field.title)")) : nil
      }
      if field.kind == .integer, Int64(raw) == nil {
        return .invalid("\(field.title) must be a whole number.")
      }
      if field.kind == .number, Double(raw).map(\.isFinite) != true {
        return .invalid("\(field.title) must be a number.")
      }
      return nil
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

  static func sentence(_ text: String) -> String {
    text.last.map { ".?!".contains($0) } == true ? text : text + "."
  }

  nonisolated static func field(for message: String, in fields: [FormField]) -> FormField? {
    fields.filter { !$0.title.isEmpty && message.localizedCaseInsensitiveContains($0.title) }
      .max { $0.title.count < $1.title.count }
  }

  func values(for fields: [FormField]) -> [String: ElicitationValue] {
    var values: [String: ElicitationValue] = [:]
    for field in fields { if let value = value(for: field) { values[field.key] = value } }
    return values
  }

  private func value(for field: FormField) -> ElicitationValue? {
    let raw = custom[field.key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    let other = AnswerSessionTag.expand(raw, tags: sessionTags[field.key, default: []])
    switch field.kind {
    case .text:
      let raw = text(for: field)
      return raw.isEmpty && !field.exactText ? nil : .text(value: raw)
    case .integer:
      return Int64(text(for: field).trimmingCharacters(in: .whitespaces)).map {
        .integer(value: $0)
      }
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

  mutating func setCustom(_ answer: String?, for field: FormField) {
    custom[field.key] = answer
    guard let answer else {
      sessionTags[field.key] = nil
      return
    }
    if field.kind == .singleChoice { selected[field.key] = [] }
    sessionTags[field.key]?.removeAll {
      ComposerTokens.mentions(in: answer, paths: [$0.label]).isEmpty
    }
  }

  func notes(for fields: [FormField]) -> [String: String] {
    var kept: [String: String] = [:]
    for field in fields where field.acceptsNotes {
      let note = notes[field.key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
      if !note.isEmpty { kept[field.key] = note }
    }
    return kept
  }

  func response(for fields: [FormField]) -> DecisionResponse {
    let values = values(for: fields)
    let notes = notes(for: fields)
    return notes.isEmpty ? .form(values: values) : .formWithNotes(values: values, notes: notes)
  }

  func previewedOption(for field: FormField) -> FormOption? {
    if field.allowsCustom, custom[field.key] != nil { return nil }
    let chosen = selection(for: field)
    let withPreview = field.options.filter { !$0.preview.isEmpty }
    return chosen.isEmpty ? withPreview.first : withPreview.first { chosen.contains($0.value) }
  }
}

struct DecisionFormFields {
  static let menuThreshold = 10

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
          ).named("\(id)-problem-\(cardID)-\(field.key)")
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
      let selection = NativeValue<Int>(
        get: {
          switch draft.booleanAnswer(for: field) {
          case .bool(value: true): 0
          case .bool(value: false): 1
          default: -1
          }
        },
        set: { draft.booleans[field.key] = $0 == 0 ? true : ($0 == 1 ? false : nil) })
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
    let binding = NativeValue(get: { draft.text(for: field) }, set: { draft.text[field.key] = $0 })
    let editor: ContentField
    if field.isSecret {
      editor = ContentField(field.title, text: binding, secure: true, in: context)
    } else if let format = field.format {
      editor = ContentField(FormFieldHint.placeholder(format), text: binding, in: context)
      editor.textEntry(for: format)
    } else if field.kind == .text {
      editor = ContentField(
        field.title, text: binding, lines: field.exactText ? 4...12 : 1...6, in: context
      ).navigatingWithTab()
    } else {
      editor = ContentField(
        field.kind == .integer ? "Whole number" : "Number", text: binding, in: context)
      editor.setNumericKeyboard(integer: field.kind == .integer)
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

  private func otherAnswer(_ field: FormField, in context: NativeViewContext) -> NativeView {
    let text = NativeValue(
      get: { draft.custom[field.key, default: ""] }, set: { draft.setCustom($0, for: field) })
    let editor = ContentField(
      "Type your answer", text: text, secure: field.isSecret, lines: 1...6, in: context
    ).navigatingWithTab()
    let id = "\(context.decisionIDPrefix)request-field-other-\(cardID)-\(field.key)"
    editor.identifyEditor("\(id)-input")
    editor.describeContent("Other answer for \(field.title)")
    editor.onActivate = { if draft.custom[field.key] == nil { draft.setCustom("", for: field) } }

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

  func appendOptions(for field: FormField, to column: NativeStack, in context: NativeViewContext) {
    if Self.choosesFromMenu(field) {
      column.append(
        ObservedContent {
          let binding = NativeValue<String?>(
            get: { draft.selection(for: field).first },
            set: { value in
              if let value { toggle(value, in: field) } else { draft.selected[field.key] = [] }
            })
          let label = field.options.first { $0.value == binding.value }?.label ?? "Choose…"
          let button = contentMenu(
            label, symbol: "chevron.up.chevron.down", iconOnly: false, in: context
          ) {
            [.action(.init(title: "Choose…") { binding.value = nil })]
              + field.options.map { option in
                .action(
                  .init(
                    title: option.label, symbol: binding.value == option.value ? "checkmark" : nil
                  ) { binding.value = option.value })
              }
          }
          button.describeContent(field.title)
          return NativeStack(alignment: .start, views: [button])
        })
    } else {
      for option in field.options {
        column.append(
          ObservedContent(
            reading: { draft.selection(for: field).contains(option.value) },
            render: { selected in
              OptionRow(
                option: option, isMultiple: field.kind == .multipleChoice, isSelected: selected
              ) { toggle(option.value, in: field) }.makeView(in: context)
            }))
      }
    }
  }

  private func toggle(_ value: String, in field: FormField) {
    var current = draft.selection(for: field)
    if field.kind == .singleChoice {
      current = [value]
      draft.setCustom(nil, for: field)
    } else if let index = current.firstIndex(of: value) {
      current.remove(at: index)
    } else {
      current.append(value)
    }
    draft.selected[field.key] = current
  }

  static func choosesFromMenu(_ field: FormField) -> Bool {
    field.kind == .singleChoice && field.options.count > menuThreshold
      && field.options.allSatisfy { $0.detail.isEmpty && $0.preview.isEmpty }
  }
}

enum FormFieldHint {
  static func placeholder(_ format: TextFormat) -> String {
    switch format {
    case .email: "name@example.com"
    case .uri: "https://"
    case .date: "YYYY-MM-DD"
    case .dateTime: "YYYY-MM-DDTHH:MM:SS+00:00"
    }
  }

  static func range(_ field: FormField) -> String? {
    guard field.kind == .number || field.kind == .integer else { return nil }
    switch (field.minimum, field.maximum) {
    case (let lowest?, let highest?): return "Between \(number(lowest)) and \(number(highest))"
    case (let lowest?, nil): return "At least \(number(lowest))"
    case (nil, let highest?): return "At most \(number(highest))"
    case (nil, nil): return nil
    }
  }

  static func choices(_ field: FormField) -> String? {
    guard field.kind == .multipleChoice else { return nil }
    switch (field.minItems, field.maxItems) {
    case (let fewest?, let most?) where fewest == most: return "Choose \(fewest)"
    case (let fewest?, let most?) where fewest > 1: return "Choose \(fewest) to \(most)"
    case (_, let most?): return "Choose up to \(most)"
    case (let fewest?, nil) where fewest > 1: return "Choose at least \(fewest)"
    default: return nil
    }
  }

  static func number(_ value: Double) -> String { value.formatted(.number.grouping(.never)) }
}

struct OptionPreview {
  let option: FormOption

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = NativeStack(spacing: Theme.Spacing.tiny)
    panel.append(
      contentLabel("Preview: \(option.label)", font: context.font(.caption1), color: .secondaryText)
    )
    let block = NativeStack(
      insets: .init(Theme.Spacing.medium),
      views: [
        contentLabel(
          option.preview, font: DecisionCode.font(context.layoutWidth), selectable: true)
      ])
    block.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    panel.append(NativeScrollPane(content: block, axis: .horizontal))
    return panel
  }
}

enum FormDateText {
  private static func formatter(_ format: TextFormat) -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = .current
    formatter.formatOptions = format == .date ? [.withFullDate] : [.withInternetDateTime]
    return formatter
  }

  static func string(from date: Date, format: TextFormat) -> String {
    formatter(format).string(from: date)
  }

  static func date(from text: String, format: TextFormat) -> Date? {
    formatter(format).date(from: text.trimmingCharacters(in: .whitespaces))
  }
}

final class FormDateEntry: NativeSlot {
  private let text: NativeValue<String>
  private let format: TextFormat
  private let observation = NativeObservation()
  fileprivate let picker = FormDateEntry.makePlatformPicker()

  init(format: TextFormat, title: String, text: NativeValue<String>, in context: NativeViewContext)
  {
    self.format = format
    self.text = text
    super.init(frame: .zero)
    picker.describeContent(title)
    picker.isEnabled = context.isEnabled
    configurePlatformPicker(format: format)
    observation.bind {
      FormDateText.date(from: text.value, format: format)
    } update: {
      [weak self] date in
      guard let self else { return }
      if let date {
        pickerDate = date
        content = picker
      } else {
        let today = ContentAction(format == .date ? "Today" : "Now", in: context) {
          text.value = FormDateText.string(from: Date(), format: format)
        }
        today.describeContent(format == .date ? "Use today for \(title)" : "Use now for \(title)")
        content = today
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc fileprivate func picked() {
    text.value = FormDateText.string(from: pickerDate, format: format)
  }
}

struct OptionRow {
  let option: FormOption
  let isMultiple: Bool
  let isSelected: Bool
  let action: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: OptionRowGlyph.verticalPadding))
    if let leading = OptionRowGlyph.leading(isMultiple: isMultiple, isSelected: isSelected) {
      line.append(contentIcon(leading, color: isSelected ? context.controlAccent : .secondaryText))
    }
    let labels = NativeStack(spacing: Theme.Spacing.tiny)
    labels.append(contentLabel(option.label, font: context.font(.body)))
    if !option.detail.isEmpty {
      labels.append(
        contentLabel(option.detail, font: context.font(.caption1), color: .secondaryText))
    }
    line.append(labels, share: 1)
    if let trailing = OptionRowGlyph.trailing(isMultiple: isMultiple, isSelected: isSelected) {
      line.append(contentIcon(trailing, color: context.controlAccent))
    }
    let view = PressableContent(line, label: option.label, in: context, action: action)
    view.button.configureAccessibility(
      value: isSelected ? "Selected" : "Not selected", selected: isSelected)
    return view
  }
}

enum OptionRowGlyph {}

struct FieldProblem: Hashable {
  let message: String
  let isInvalid: Bool

  static func missing(_ message: String) -> Self { Self(message: message, isInvalid: false) }
  static func invalid(_ message: String) -> Self { Self(message: message, isInvalid: true) }
}

#if os(macOS)
  extension FormDateEntry {
    fileprivate static func makePlatformPicker() -> NSDatePicker { NSDatePicker() }
    fileprivate var pickerDate: Date {
      get { picker.dateValue }
      set { picker.dateValue = newValue }
    }

    fileprivate func configurePlatformPicker(format: TextFormat) {
      picker.datePickerElements = format == .date ? [.yearMonthDay] : [.yearMonthDay, .hourMinute]
      picker.datePickerStyle = .textFieldAndStepper
      picker.target = self
      picker.action = #selector(picked)
    }
  }

  extension ContentField {
    func navigatingWithTab() -> Self {
      multilineCommand = { editor, command in
        guard let window = unsafe editor.window else { return false }
        switch command {
        case #selector(NSResponder.insertTab(_:)): window.selectKeyView(following: editor)
        case #selector(NSResponder.insertBacktab(_:)): window.selectKeyView(preceding: editor)
        default: return false
        }
        return true
      }
      return self
    }

    func textEntry(for format: TextFormat) { field.isAutomaticTextCompletionEnabled = false }
    func setNumericKeyboard(integer: Bool) {}
  }

  extension OptionRowGlyph {
    static let verticalPadding = Theme.Spacing.tiny

    static func leading(isMultiple: Bool, isSelected: Bool) -> String? {
      if isMultiple { return isSelected ? "checkmark.square.fill" : "square" }
      return isSelected ? "circle.inset.filled" : "circle"
    }

    static func trailing(isMultiple: Bool, isSelected: Bool) -> String? { nil }
  }
#else
  extension FormDateEntry {
    fileprivate static func makePlatformPicker() -> UIDatePicker { UIDatePicker() }
    fileprivate var pickerDate: Date {
      get { picker.date }
      set { picker.date = newValue }
    }

    fileprivate func configurePlatformPicker(format: TextFormat) {
      picker.datePickerMode = format == .date ? .date : .dateAndTime
      picker.preferredDatePickerStyle = .compact
      picker.addTarget(self, action: #selector(picked), for: .valueChanged)
    }
  }

  extension ContentField {
    func navigatingWithTab() -> Self { self }

    func textEntry(for format: TextFormat) {
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      switch format {
      case .email:
        field.keyboardType = .emailAddress
        field.textContentType = .emailAddress
      case .uri:
        field.keyboardType = .URL
        field.textContentType = .URL
      case .date, .dateTime:
        field.keyboardType = .numbersAndPunctuation
      }
    }

    func setNumericKeyboard(integer: Bool) {
      field.keyboardType = integer ? .numberPad : .decimalPad
    }
  }

  extension OptionRowGlyph {
    static let verticalPadding = Theme.Spacing.small

    static func leading(isMultiple: Bool, isSelected: Bool) -> String? {
      guard isMultiple else { return nil }
      return isSelected ? "checkmark.circle.fill" : "circle"
    }

    static func trailing(isMultiple: Bool, isSelected: Bool) -> String? {
      !isMultiple && isSelected ? "checkmark" : nil
    }
  }
#endif
