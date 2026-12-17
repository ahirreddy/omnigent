import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// The parts of a form field beyond the plain control: placeholders and keyboards for formatted
// text, a date picker for dates, the range and count hints, option previews and answer notes.
// The core still checks every rule.

extension FormDraft {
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

  /// The notes to send: trimmed and non-blank, on fields that take one.
  func notes(for fields: [FormField]) -> [String: String] {
    var kept: [String: String] = [:]
    for field in fields where field.acceptsNotes {
      let note = notes[field.key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
      if !note.isEmpty { kept[field.key] = note }
    }
    return kept
  }

  /// What Submit sends: the answers, with the notes when there are any.
  func response(for fields: [FormField]) -> DecisionResponse {
    let values = values(for: fields)
    let notes = notes(for: fields)
    return notes.isEmpty ? .form(values: values) : .formWithNotes(values: values, notes: notes)
  }

  /// The option whose preview a choice shows: the first option with one until something is
  /// chosen, then the chosen option's; `nil` for a choice without a preview or a typed answer.
  func previewedOption(for field: FormField) -> FormOption? {
    if field.allowsCustom, custom[field.key] != nil { return nil }
    let chosen = selection(for: field)
    let withPreview = field.options.filter { !$0.preview.isEmpty }
    if chosen.isEmpty { return withPreview.first }
    return withPreview.first { chosen.contains($0.value) }
  }
}

/// Hints a field shows under its control.
enum FormFieldHint {
  /// What a formatted text field shows while empty.
  static func placeholder(_ format: TextFormat) -> String {
    switch format {
    case .email: "name@example.com"
    case .uri: "https://"
    case .date: "YYYY-MM-DD"
    case .dateTime: "YYYY-MM-DDTHH:MM:SS+00:00"
    }
  }

  /// "Between 1 and 10" for a number field with bounds.
  static func range(_ field: FormField) -> String? {
    guard field.kind == .number || field.kind == .integer else { return nil }
    switch (field.minimum, field.maximum) {
    case (let lowest?, let highest?): return "Between \(number(lowest)) and \(number(highest))"
    case (let lowest?, nil): return "At least \(number(lowest))"
    case (nil, let highest?): return "At most \(number(highest))"
    case (nil, nil): return nil
    }
  }

  /// "Choose up to 2" for a multiple choice with item counts.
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

  /// A bound as written in a schema: `10`, not `10.0`.
  static func number(_ value: Double) -> String {
    value.formatted(.number.grouping(.never))
  }

  /// A hint line.
}

struct OptionPreview {
  let option: FormOption

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = NativeStack(spacing: Theme.Spacing.tiny)
    panel.append(
      contentLabel("Preview: \(option.label)", font: context.font(.caption1), color: .secondaryText)
    )
    let text = contentLabel(
      option.preview, font: DecisionCode.font(context.layoutWidth), selectable: true)
    let block = NativeStack(insets: .init(Theme.Spacing.medium), views: [text])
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

  /// `date` as the field's text.
  static func string(from date: Date, format: TextFormat) -> String {
    formatter(format).string(from: date)
  }

  /// The date the field's text names, if it is in the format.
  static func date(from text: String, format: TextFormat) -> Date? {
    formatter(format).date(from: text.trimmingCharacters(in: .whitespaces))
  }
}

/// A date picker beside a `date` or `date-time` field, kept in step with its text. While the text
/// names no date it offers Today (or Now) instead, so an empty field never looks answered.
final class FormDateEntry: NativeSlot {
  private let text: NativeValue<String>
  private let format: TextFormat
  private let observation = NativeObservation()
  #if os(macOS)
    private let picker = NSDatePicker()
  #else
    private let picker = UIDatePicker()
  #endif

  init(format: TextFormat, title: String, text: NativeValue<String>, in context: NativeViewContext)
  {
    self.format = format
    self.text = text
    super.init(frame: .zero)
    picker.describeContent(title)
    picker.isEnabled = context.isEnabled
    #if os(macOS)
      picker.datePickerElements = format == .date ? [.yearMonthDay] : [.yearMonthDay, .hourMinute]
      picker.datePickerStyle = .textFieldAndStepper
      picker.target = self
      picker.action = #selector(picked)
    #else
      picker.datePickerMode = format == .date ? .date : .dateAndTime
      picker.preferredDatePickerStyle = .compact
      picker.addTarget(self, action: #selector(picked), for: .valueChanged)
    #endif
    observation.bind {
      FormDateText.date(from: text.value, format: format)
    } update: { [weak self] date in
      guard let self else { return }
      if let date {
        #if os(macOS)
          picker.dateValue = date
        #else
          picker.date = date
        #endif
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

  @objc private func picked() {
    #if os(macOS)
      let date = picker.dateValue
    #else
      let date = picker.date
    #endif
    text.value = FormDateText.string(from: date, format: format)
  }
}

extension ContentField {
  /// Let multiline answers participate in the same Tab order as single-line fields.
  func navigatingWithTab() -> Self {
    #if os(macOS)
      multilineCommand = { editor, command in
        guard let window = unsafe editor.window else { return false }
        switch command {
        case #selector(NSResponder.insertTab(_:)): window.selectKeyView(following: editor)
        case #selector(NSResponder.insertBacktab(_:)): window.selectKeyView(preceding: editor)
        default: return false
        }
        return true
      }
    #endif
    return self
  }

  func textEntry(for format: TextFormat) {
    #if os(iOS)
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
    #else
      field.isAutomaticTextCompletionEnabled = false
    #endif
  }
}

extension DecisionFormFields {
  func appendOptions(for field: FormField, to column: NativeStack, in context: NativeViewContext) {
    if Self.choosesFromMenu(field) {
      column.append(
        ObservedContent {
          let binding = menuBinding(field)
          let label = field.options.first { $0.value == binding.value }?.label ?? "Choose…"
          let button = contentMenu(
            label, symbol: "chevron.up.chevron.down", iconOnly: false, in: context
          ) {
            [.action(.init(title: "Choose…") { binding.value = nil })]
              + field.options.map { option in
                .action(
                  .init(
                    title: option.label, symbol: binding.value == option.value ? "checkmark" : nil
                  ) {
                    binding.value = option.value
                  })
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
                option: option, isMultiple: field.kind == .multipleChoice,
                isSelected: selected
              ) {
                toggle(option.value, in: field)
              }.makeView(in: context)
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

  /// A choice's options: radio rows or checkboxes, or a pop-up menu for a long plain list.
  /// Most options a single choice lists as radio rows; a longer plain list is a pop-up menu.
  static let menuThreshold = 10

  /// A long single choice whose options are bare labels (a Pi select, a model list) picks from a
  /// menu, as a Mac or iOS settings list would.
  static func choosesFromMenu(_ field: FormField) -> Bool {
    field.kind == .singleChoice && field.options.count > menuThreshold
      && field.options.allSatisfy { $0.detail.isEmpty && $0.preview.isEmpty }
  }

  private func menuBinding(_ field: FormField) -> NativeValue<String?> {
    NativeValue(
      get: { draft.selection(for: field).first },
      set: { value in
        if let value { toggle(value, in: field) } else { draft.selected[field.key] = [] }
      })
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
    #if os(macOS)
      view.button.setAccessibilityValue(isSelected ? "Selected" : "Not selected")
    #else
      view.button.accessibilityValue = isSelected ? "Selected" : "Not selected"
      if isSelected { view.button.accessibilityTraits.insert(.selected) }
    #endif
    return view
  }
}

enum OptionRowGlyph {
  /// The radio button or checkbox a Mac draws before the label; the selection circle iOS draws
  /// before a multiple-choice label; nothing before a single-choice label on iOS.
  static func leading(isMultiple: Bool, isSelected: Bool) -> String? {
    #if os(macOS)
      if isMultiple { return isSelected ? "checkmark.square.fill" : "square" }
      return isSelected ? "circle.inset.filled" : "circle"
    #else
      guard isMultiple else { return nil }
      return isSelected ? "checkmark.circle.fill" : "circle"
    #endif
  }

  /// The checkmark iOS draws after a chosen single-choice label.
  static func trailing(isMultiple: Bool, isSelected: Bool) -> String? {
    #if os(macOS)
      return nil
    #else
      return !isMultiple && isSelected ? "checkmark" : nil
    #endif
  }

  /// A Mac's radio rows sit close together; touch rows keep room for a finger.
  #if os(macOS)
    static let verticalPadding = Theme.Spacing.tiny
  #else
    static let verticalPadding = Theme.Spacing.small
  #endif
}

/// Why one field's answer can't be sent yet.
struct FieldProblem: Hashable {
  let message: String
  /// The answer is there but wrong (an error), rather than still missing (a hint).
  let isInvalid: Bool

  static func missing(_ message: String) -> Self { Self(message: message, isInvalid: false) }
  static func invalid(_ message: String) -> Self { Self(message: message, isInvalid: true) }
}
