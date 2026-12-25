import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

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
      let raw = text(for: field).trimmedSpaces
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
      let header = field.detail.trimmed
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
    Dictionary(uniqueKeysWithValues: fields.compactMap { f in value(for: f).map { (f.key, $0) } })
  }
  private func value(for field: FormField) -> ElicitationValue? {
    let raw = custom[field.key, default: ""].trimmed
    let other = AnswerSessionTag.expand(raw, tags: sessionTags[field.key, default: []])
    switch field.kind {
    case .text:
      let raw = text(for: field)
      return raw.isEmpty && !field.exactText ? nil : .text(value: raw)
    case .integer:
      return Int64(text(for: field).trimmedSpaces).map { .integer(value: $0) }
    case .number:
      guard let number = Double(text(for: field).trimmedSpaces), number.isFinite
      else { return nil }
      return .number(value: number)
    case .boolean: return booleanAnswer(for: field)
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
      let note = notes[field.key, default: ""].trimmed
      if !note.isEmpty { kept[field.key] = note }
    }
    return kept
  }
  func response(for fields: [FormField]) -> DecisionResponse {
    let (values, notes) = (values(for: fields), notes(for: fields))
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
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let (form, id) = (vCol(Theme.Spacing.large, []), "\(ctx.decisionIDPrefix)request-field")
    for field in fields {
      let title = NativeStack.spread(
        contentLabel(field.title, font: ctx.font(.callout, weight: .semibold)),
        [ctx.muted(field.required ? "Required" : "Optional")], alignment: .fill)
      let section = vCol(Theme.Spacing.small, [title])
      if !field.detail.isEmpty { section.append(ctx.muted(field.detail)) }
      section.append(control(for: field, in: ctx))
      section.append(
        ObservedContent {
          guard let problem = problem(for: field) else { return nil }
          return contentCaption(
            problem.message, symbol: "exclamationmark.circle", in: ctx,
            color: problem.isInvalid ? Theme.failure.resolve(in: ctx) : .secondaryText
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
  private func control(for field: FormField, in ctx: NativeViewContext) -> NativeView {
    switch field.kind {
    case .text, .number, .integer: return textControl(field, in: ctx)
    case .boolean:
      let selection = NativeValue<Int>(
        {
          switch draft.booleanAnswer(for: field) {
          case .bool(value: true): 0
          case .bool(value: false): 1
          default: -1
          }
        }, { draft.booleans[field.key] = $0 == 0 ? true : ($0 == 1 ? false : nil) })
      return vCol(
        0, alignment: .start,
        [ContentSegments(field.title, labels: ["Yes", "No"], selection: selection, in: ctx)])
    case .singleChoice, .multipleChoice: return choiceControls(field, in: ctx)
    }
  }
  private func choiceControls(_ field: FormField, in ctx: NativeViewContext) -> NativeView {
    let (column, prefix) = (vCol(Theme.Spacing.tiny, []), ctx.decisionIDPrefix)
    appendOptions(for: field, to: column, in: ctx)
    if field.allowsCustom { column.append(otherAnswer(field, in: ctx)) }
    if let hint = choicesHint(field) { column.append(ctx.muted(hint)) }
    if field.options.contains(where: { !$0.preview.isEmpty }) {
      column.append(
        ObservedContent {
          draft.previewedOption(for: field).map {
            optionPreview($0, in: ctx).named(
              "\(prefix)request-field-preview-\(cardID)-\(field.key)")
          }
        })
    }
    if field.acceptsNotes {
      let notes = ContentField(
        "Notes (optional)",
        text: NativeValue({ draft.notes[field.key, default: ""] }, { draft.notes[field.key] = $0 }),
        lines: 1...4, in: ctx
      ).navigatingWithTab()
      notes.describeContent("Notes for \(field.title)")
      column.append(notes.named("\(prefix)request-field-notes-\(cardID)-\(field.key)"))
    }
    return column
  }
  private func textControl(_ field: FormField, in ctx: NativeViewContext) -> NativeView {
    let column = vCol(Theme.Spacing.small, [])
    let line = hRow(Theme.Spacing.small, alignment: .fill, [])
    let binding = NativeValue({ draft.text(for: field) }, { draft.text[field.key] = $0 })
    let editor: ContentField
    if field.isSecret {
      editor = ContentField(field.title, text: binding, secure: true, in: ctx)
    } else if let format = field.format {
      editor = ContentField(formatPlaceholder(format), text: binding, in: ctx)
      editor.textEntry(for: format)
    } else if field.kind == .text {
      editor = ContentField(
        field.title, text: binding, lines: field.exactText ? 4...12 : 1...6, in: ctx
      ).navigatingWithTab()
    } else {
      editor = ContentField(
        field.kind == .integer ? "Whole number" : "Number", text: binding, in: ctx)
      editor.setNumericKeyboard(integer: field.kind == .integer)
    }
    editor.describeContent(field.title)
    line.append(editor, share: 1)
    if let format = field.format, format == .date || format == .dateTime {
      line.append(FormDateEntry(format: format, title: field.title, text: binding, in: ctx))
    }
    column.append(line)
    if let maxLength = field.maxLength, field.kind == .text {
      column.append(
        ObservedContent {
          let count = binding.value.unicodeScalars.count
          return contentLabel(
            "\(count) of \(maxLength) characters", font: ctx.font(.caption2),
            color: UInt64(count) > maxLength ? Theme.failure.resolve(in: ctx) : .secondaryText)
        })
    }
    if let hint = rangeHint(field) { column.append(ctx.muted(hint)) }
    return column
  }
  private func otherAnswer(_ field: FormField, in ctx: NativeViewContext) -> NativeView {
    let text = NativeValue(
      { draft.custom[field.key, default: ""] }, { draft.setCustom($0, for: field) })
    let editor = ContentField(
      "Type your answer", text: text, secure: field.isSecret, lines: 1...6, in: ctx
    ).navigatingWithTab()
    let id = "\(ctx.decisionIDPrefix)request-field-other-\(cardID)-\(field.key)"
    editor.identifyEditor("\(id)-input")
    editor.describeContent("Other answer for \(field.title)")
    editor.onActivate = { if draft.custom[field.key] == nil { draft.setCustom("", for: field) } }
    let row = hRow(Theme.Spacing.small, alignment: .fill, [])
    row.append(
      ObservedContent(
        { draft.custom[field.key] != nil },
        { selected in
          optionRow(
            FormOption(value: "Other"), isMultiple: field.kind == .multipleChoice,
            isSelected: selected, in: ctx
          ) {
            if field.kind == .multipleChoice, draft.custom[field.key] != nil {
              draft.setCustom(nil, for: field)
            } else {
              editor.onActivate?()
              editor.focus()
            }
          }.named(id)
        }))
    if !field.isSecret, isQuestion, let directory = ctx.answerSessionDirectory {
      row.append(
        AnswerSessionField(
          editor: editor, text: text,
          tags: NativeValue(
            { draft.sessionTags[field.key, default: []] }, { draft.sessionTags[field.key] = $0 }),
          directory: directory), share: 1)
    } else {
      row.append(editor, share: 1)
    }
    return row
  }
  func appendOptions(for field: FormField, to column: NativeStack, in ctx: NativeViewContext) {
    if Self.choosesFromMenu(field) {
      column.append(
        ObservedContent {
          let binding = NativeValue<String?>(
            { draft.selection(for: field).first },
            { value in
              if let value { toggle(value, in: field) } else { draft.selected[field.key] = [] }
            })
          let label = field.options.first { $0.value == binding.value }?.label ?? "Choose…"
          let button = contentMenu(
            label, symbol: "chevron.up.chevron.down", iconOnly: false, in: ctx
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
          return vCol(0, alignment: .start, [button])
        })
    } else {
      for option in field.options {
        column.append(
          ObservedContent(
            { draft.selection(for: field).contains(option.value) },
            {
              optionRow(
                option, isMultiple: field.kind == .multipleChoice, isSelected: $0, in: ctx
              ) { toggle(option.value, in: field) }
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
private func formatPlaceholder(_ format: TextFormat) -> String {
  switch format {
  case .email: "name@example.com"
  case .uri: "https://"
  case .date: "YYYY-MM-DD"
  case .dateTime: "YYYY-MM-DDTHH:MM:SS+00:00"
  }
}
private func rangeHint(_ field: FormField) -> String? {
  guard field.kind == .number || field.kind == .integer else { return nil }
  let fmt: (Double) -> String = { $0.formatted(.number.grouping(.never)) }
  switch (field.minimum, field.maximum) {
  case (let lowest?, let highest?): return "Between \(fmt(lowest)) and \(fmt(highest))"
  case (let lowest?, nil): return "At least \(fmt(lowest))"
  case (nil, let highest?): return "At most \(fmt(highest))"
  case (nil, nil): return nil
  }
}
private func choicesHint(_ field: FormField) -> String? {
  guard field.kind == .multipleChoice else { return nil }
  switch (field.minItems, field.maxItems) {
  case (let fewest?, let most?) where fewest == most: return "Choose \(fewest)"
  case (let fewest?, let most?) where fewest > 1: return "Choose \(fewest) to \(most)"
  case (_, let most?): return "Choose up to \(most)"
  case (let fewest?, nil) where fewest > 1: return "Choose at least \(fewest)"
  default: return nil
  }
}
private func optionPreview(_ option: FormOption, in ctx: NativeViewContext) -> NativeView {
  let block = vCol(
    0, insets: .init(Theme.Spacing.medium),
    [contentLabel(option.preview, font: DecisionCode.font(ctx.layoutWidth), selectable: true)])
  block.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
  return vCol(
    Theme.Spacing.tiny,
    [ctx.muted("Preview: \(option.label)"), NativeScrollPane(content: block, axis: .horizontal)])
}
private func optionRow(
  _ option: FormOption, isMultiple: Bool, isSelected: Bool, in ctx: NativeViewContext,
  action: @escaping @MainActor () -> Void
) -> NativeView {
  let line = hRow(
    Theme.Spacing.small,
    insets: .init(
      horizontal: 0, vertical: platformValue(mac: Theme.Spacing.tiny, ios: Theme.Spacing.small)),
    alignment: .fill, [])
  let leading: String? = platformValue(
    mac: isMultiple
      ? (isSelected ? "checkmark.square.fill" : "square")
      : (isSelected ? "circle.inset.filled" : "circle"),
    ios: isMultiple ? (isSelected ? "checkmark.circle.fill" : "circle") : nil)
  if let leading {
    line.append(contentIcon(leading, color: isSelected ? ctx.controlAccent : .secondaryText))
  }
  let labels = vCol(Theme.Spacing.tiny, [contentLabel(option.label, font: ctx.font(.body))])
  if !option.detail.isEmpty { labels.append(ctx.muted(option.detail)) }
  line.append(labels, share: 1)
  if platformValue(mac: false, ios: !isMultiple && isSelected) {
    line.append(contentIcon("checkmark", color: ctx.controlAccent))
  }
  let view = PressableContent(line, label: option.label, in: ctx, action: action)
  view.button.configureAccessibility(
    value: isSelected ? "Selected" : "Not selected", selected: isSelected)
  return view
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
    formatter(format).date(from: text.trimmedSpaces)
  }
}
private final class FormDateEntry: NativeSlot {
  private let text: NativeValue<String>
  private let format: TextFormat
  private let observation = NativeObservation()
  fileprivate let picker = FormDateEntry.makePlatformPicker()
  init(format: TextFormat, title: String, text: NativeValue<String>, in context: NativeViewContext)
  {
    (self.format, self.text) = (format, text)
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
        (pickerDate, content) = (date, picker)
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
struct FieldProblem: Hashable {
  let message: String
  let isInvalid: Bool
  static func missing(_ message: String) -> Self { Self(message: message, isInvalid: false) }
  static func invalid(_ message: String) -> Self { Self(message: message, isInvalid: true) }
}
/// Session choice that can be tagged in a question answer.
nonisolated public struct AnswerSession: Identifiable, Hashable, Sendable {
  /// Server session identifier.
  public let id: String
  /// Display title sanitized for session markers.
  public let title: String
  /// Whether the session is a subagent spawned by the answering agent.
  public let isSubagent: Bool
  /// Creates a session choice from the server's id and title.
  public init(id: String, title: String, isSubagent: Bool = false) {
    let words = title.split { $0.isWhitespace || "\"[]".contains($0) }
    (self.id, self.title, self.isSubagent) = (
      id, words.isEmpty ? "Untitled session" : words.joined(separator: " "), isSubagent
    )
  }
  var marker: String { "[Session: \"\(title)\" id=\(id) subagent=\(isSubagent ? "yes" : "no")]" }
  var hasValidID: Bool {
    !id.isEmpty
      && id.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || [45, 58, 95].contains($0)
      }
  }
}
/// Local session list and server title search for question answers.
public struct AnswerSessionDirectory: Sendable {
  let loaded: @MainActor @Sendable () -> [AnswerSession]
  let search: @MainActor @Sendable (String) async -> [AnswerSession]
  /// Creates a session directory backed by loaded rows and remote title search.
  public init(
    loaded: @escaping @MainActor @Sendable () -> [AnswerSession],
    search: @escaping @MainActor @Sendable (String) async -> [AnswerSession]
  ) { (self.loaded, self.search) = (loaded, search) }
}
extension NativeViewContext {
  /// Current conversation's session picker for question answers.
  public var answerSessionDirectory: AnswerSessionDirectory? {
    get { self[AnswerSessionDirectoryOption.self] }
    set { self[AnswerSessionDirectoryOption.self] = newValue }
  }
  private enum AnswerSessionDirectoryOption: NativeContextKey {
    static let defaultValue: AnswerSessionDirectory? = nil
  }
}
nonisolated struct AnswerSessionTag: Hashable {
  let session: AnswerSession
  let label: String
  init(session: AnswerSession, existing: [Self]) {
    self.session = session
    if let same = existing.first(where: { $0.session.id == session.id }) {
      label = same.label
      return
    }
    let (taken, title) = (Set(existing.map(\.label)), session.title)
    guard taken.contains(title) else {
      label = title
      return
    }
    let suffixes = [String(session.id.prefix(6)), String(session.id.prefix(12)), session.id]
    if let available = suffixes.map({ "\(title) (\($0))" }).first(where: { !taken.contains($0) }) {
      label = available
      return
    }
    var suffix = 2
    while taken.contains("\(title) (\(suffix))") { suffix += 1 }
    label = "\(title) (\(suffix))"
  }
  private static let hint =
    "[Tagged sessions: read with sys_session_get_history; if asked to message one, use "
    + "sys_session_send if it is your own subagent and that tool is available, otherwise sys_session_message]"
  enum Part: Equatable {
    case text(String)
    case session(id: String, title: String, subagent: Bool)
  }
  static func splitSubmitted(_ text: String) -> [Part] {
    let end = text.trimmingSuffix(while: \.isWhitespace)
    guard let hint = end.range(of: "[Tagged sessions:", options: .backwards),
      end.last == "]", !end[hint.upperBound...].dropLast().contains("]")
    else { return [.text(text)] }
    let body = String(end[..<hint.lowerBound]).trimmingSuffix(while: \.isWhitespace)
    let marker = #/\[Session: "([^"\]]*)" id=([A-Za-z0-9_:-]+) subagent=(yes|no)\]/#
    var parts: [Part] = []
    var start = body.startIndex
    for match in body.matches(of: marker) {
      if start < match.range.lowerBound {
        parts.append(.text(String(body[start..<match.range.lowerBound])))
      }
      let (_, title, id, subagent) = match.output
      parts.append(.session(id: String(id), title: String(title), subagent: subagent == "yes"))
      start = match.range.upperBound
    }
    guard !parts.isEmpty else { return [.text(text)] }
    if start < body.endIndex { parts.append(.text(String(body[start...]))) }
    return parts
  }
  static func expand(_ text: String, tags: [Self]) -> String {
    let tags = tags.filter(\.session.hasValidID)
    let ranges = ComposerTokens.mentions(in: text, paths: tags.map(\.label))
    guard !ranges.isEmpty else { return text }
    let markers = Dictionary(
      tags.map { ("@" + $0.label, $0.session.marker) }, uniquingKeysWith: { first, _ in first })
    var result = text
    for offsets in ranges.reversed() {
      let lower = result.index(result.startIndex, offsetBy: offsets.lowerBound)
      let upper = result.index(lower, offsetBy: offsets.count)
      if let marker = markers[String(result[lower..<upper])] {
        result.replaceSubrange(lower..<upper, with: marker)
      }
    }
    result = result.trimmed
    return result.hasSuffix(hint) ? result : result + "\n\n" + hint
  }
}
final class AnswerSessionField: NativeSlot {
  @NativeValue private var text: String
  @NativeValue private var tags: [AnswerSessionTag]
  private let directory: AnswerSessionDirectory
  private let editor: ContentField
  private let results = AnswerSuggestions(frame: .zero)
  private var (dismissed, query, needle): (String?, NSRange?, String?) = (nil, nil, nil)
  private var search: Task<Void, Never>?
  init(
    editor: ContentField, text: NativeValue<String>, tags: NativeValue<[AnswerSessionTag]>,
    directory: AnswerSessionDirectory
  ) {
    (_text, _tags, self.directory, self.editor) = (text, tags, directory, editor)
    super.init(frame: .zero)
    content = NativeStack(spacing: Theme.Spacing.tiny, views: [editor, results])
    results.isHidden = true
    editor.onSelection = { [weak self] in self?.refresh($0) }
    editor.keyPressed = { [weak self] in self?.handle($0) == true }
    results.pick = { [weak self] in self?.pick($0) }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  deinit { search?.cancel() }
  static func mention(in text: String, at caret: String.Index, titles: [String])
    -> Range<String.Index>?
  {
    guard let sign = text[..<caret].lastIndex(of: "@"),
      sign == text.startIndex || text[text.index(before: sign)].isWhitespace
    else { return nil }
    let query = text[text.index(after: sign)..<caret]
    guard !query.contains("/"), !query.contains(where: { $0.isWhitespace && $0 != " " }) else {
      return nil
    }
    if query.contains(" ") {
      guard query.first != " ", !query.contains("  "), query.utf16.count <= 80,
        titles.contains(where: { $0.localizedCaseInsensitiveContains(String(query)) })
      else { return nil }
    }
    return sign..<caret
  }
  private func handle(_ key: ContentField.Key) -> Bool {
    guard query != nil else { return false }
    if key == .cancel {
      dismissed = text
      refresh(nil)
      return true
    }
    guard !results.rows.isEmpty else { return false }
    switch key {
    case .moveUp: results.move(-1)
    case .moveDown: results.move(1)
    case .accept: pick(results.rows[results.index])
    case .cancel: break
    }
    return true
  }
  private func refresh(_ selection: NSRange?) {
    guard let selection, selection.length == 0, dismissed != text,
      let caret = Range(selection, in: text)?.lowerBound,
      let range = Self.mention(in: text, at: caret, titles: results.rows.map(\.title))
    else {
      search?.cancel()
      (query, needle) = (nil, nil)
      results.show([])
      return
    }
    query = NSRange(range, in: text)
    let next = String(text[range].dropFirst())
    guard next != needle else { return }
    needle = next
    search?.cancel()
    let local = directory.loaded()
    results.show(rows(local, matching: next), reset: true)
    guard !next.isEmpty else { return }
    search = Task { [weak self, directory] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      let remote = await directory.search(next)
      guard !Task.isCancelled, let self, self.needle == next else { return }
      results.show(rows(local + remote, matching: next))
    }
  }
  private func rows(_ sessions: [AnswerSession], matching needle: String) -> [AnswerSession] {
    var seen = Set<String>()
    return sessions.filter {
      $0.hasValidID && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle))
        && seen.insert($0.id).inserted
    }
  }
  private func pick(_ session: AnswerSession) {
    guard let query, let range = Range(query, in: text), String(text[range]) == "@" + (needle ?? "")
    else { return }
    let tag = AnswerSessionTag(session: session, existing: tags)
    let insertion = "@" + tag.label + " "
    let updated = text.replacingCharacters(in: range, with: insertion)
    (text, dismissed) = (updated, updated)
    if !tags.contains(tag) { tags.append(tag) }
    refresh(nil)
    editor.focus(selection: NSRange(location: query.location + insertion.utf16.count, length: 0))
  }
}
private final class AnswerSuggestions: NativeLayoutView {
  private(set) var rows: [AnswerSession] = []
  private var rowsByID: [String: AnswerSession] = [:]
  private(set) var index = 0
  var pick: ((AnswerSession) -> Void)?
  private let list: NativeListView<Int, String>
  override init(frame: CGRect) {
    list = NativeListView(
      style: .plain, scrolls: true, rowHeight: .fixed(platformValue(mac: 26, ios: 44)))
    super.init(frame: frame)
    (list.acceptsFirstResponder, list.selectionMode, list.activationPolicy) = (
      false, .single(allowsEmpty: true), .singleClick
    )
    (list.showsSeparators, list.maximumHeight) = (false, 160)
    list.tableView.describeContent("Sessions")
    list.onActivate = { [weak self] id, _ in
      if let session = self?.rowsByID[id] { self?.pick?(session) }
    }
    list.makeRow = { _ in
      #if os(macOS)
        NativeLabel("", lines: 1)
      #else
        let row = NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          insets: .init(horizontal: Theme.Spacing.medium, vertical: 0), alignment: .center)
        row.append(NativeIcon(symbol: "bubble.left", pointSize: 15, tintColor: .secondaryLabel))
        row.append(NativeLabel("", lines: 1), share: 1)
        return row
      #endif
    }
    list.configureRow = { [weak self] view, id, _ in
      guard let title = self?.rowsByID[id]?.title else { return }
      (platformValue(mac: view as? NativeLabel, ios: view.subviews.last as? NativeLabel))?.value =
        title
    }
    addSubview(list)
  }
  func show(_ next: [AnswerSession], reset: Bool = false) {
    guard reset || rows != next else { return }
    rows = next
    rowsByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    isHidden = next.isEmpty
    list.apply(rows: next.map(\.id))
    if reset { index = 0 }
    move(0)
    invalidateMeasurement()
  }
  func move(_ delta: Int) {
    guard !rows.isEmpty else { return }
    index = min(max(0, index + delta), rows.count - 1)
    let target = rows[index].id
    list.setSelection([target])
    list.reveal(target, position: .nearest)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.preferredSize(in: ControlSizeLimit(width: limit.width ?? 240, height: limit.height))
  }
}
#if os(macOS)
  extension FormDateEntry {
    fileprivate static func makePlatformPicker() -> NSDatePicker { NSDatePicker() }
    fileprivate var pickerDate: Date {
      get { picker.dateValue }
      set { picker.dateValue = newValue }
    }
    fileprivate func configurePlatformPicker(format: TextFormat) {
      (picker.datePickerElements, picker.datePickerStyle, picker.target, picker.action) = (
        format == .date ? [.yearMonthDay] : [.yearMonthDay, .hourMinute], .textFieldAndStepper,
        self, #selector(picked)
      )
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
      (field.autocapitalizationType, field.autocorrectionType) = (.none, .no)
      switch format {
      case .email: (field.keyboardType, field.textContentType) = (.emailAddress, .emailAddress)
      case .uri: (field.keyboardType, field.textContentType) = (.URL, .URL)
      case .date, .dateTime: field.keyboardType = .numbersAndPunctuation
      }
    }
    func setNumericKeyboard(integer: Bool) {
      field.keyboardType = integer ? .numberPad : .decimalPad
    }
  }
#endif
