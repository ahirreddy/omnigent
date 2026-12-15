import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ActivityKind {
  var systemImage: String {
    switch self {
    case .toolCall, .toolResult: "wrench.and.screwdriver"
    case .nativeTool: "sparkles"
    case .reasoning: "brain"
    case .compaction: "arrow.down.right.and.arrow.up.left"
    case .command: "command"
    case .terminal: "apple.terminal"
    case .routing: "arrow.triangle.branch"
    case .resource: "shippingbox"
    case .error: "exclamationmark.octagon"
    case .unknown: "questionmark.square.dashed"
    case .retry: "arrow.clockwise"
    case .file: "doc.badge.plus"
    case .policy: "hand.raised"
    case .clientTask: "laptopcomputer"
    case .browser: "globe"
    case .sidechat: "bubble.left.and.text.bubble.right"
    case .systemNotice: "info.circle"
    case .subagentMarker: "cpu"
    case .taskMarker: "checklist"
    case .answeredDecision: "checkmark.circle"
    }
  }

  var displayName: String {
    switch self {
    case .toolCall: "Tool call"
    case .toolResult: "Tool result"
    case .nativeTool: "Native tool"
    case .reasoning: "Reasoning"
    case .compaction: "Compaction"
    case .command: "Command"
    case .terminal: "Terminal"
    case .routing: "Routing"
    case .resource: "Resource"
    case .error: "Error"
    case .unknown: "Unsupported item"
    case .retry: "Retry"
    case .file: "File"
    case .policy: "Policy"
    case .clientTask: "Client task"
    case .browser: "Browser"
    case .sidechat: "Side question"
    case .systemNotice: "System"
    case .subagentMarker: "Sub-agent"
    case .taskMarker: "Task"
    case .answeredDecision: "Answered request"
    }
  }
}

/// A tool's file and the session viewer that opens it.
struct ToolFileAction {
  let verb: String
  let path: String
  let open: () -> Void
}

/// A header that toggles a detail area, with an icon, a title, trailing accessories and a
/// rotating chevron.
struct ExpandableHeader {
  let isExpanded: NativeValue<Bool>
  let systemImage: String
  var tint: ThemeColor = .secondary
  let title: String
  var fileAction: ToolFileAction?
  var titleSuffix: String?
  var titleLead: String?
  var titleLineLimit = 2
  var monospacedTitle = false
  var subtitle: String?
  var monospacedSubtitle = false
  var isEnabled = true
  var identifier: String?
  var accessory: NativeView?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    let icon = contentIcon(systemImage, size: Theme.Control.icon, color: tint.resolve(in: context))
    let trailing = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if let accessory { trailing.append(accessory) }
    if isEnabled {
      trailing.append(contentIcon(isExpanded.value ? "chevron.down" : "chevron.right", size: 12))
    }
    let heading = [titleLead, title, titleSuffix].compactMap { $0 }.joined(separator: " ")
    let subtitleLabel = subtitle.flatMap { value -> NativeView? in
      guard !value.isEmpty, isExpanded.value || !isEnabled else { return nil }
      return contentLabel(
        value, font: monospacedSubtitle ? Theme.codeFont : context.font(.caption1),
        color: .secondaryText, lines: 1)
    }
    if let fileAction, isEnabled {
      let wrapper = NativeStack(.vertical)
      let name = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, alignment: .center,
        views: [
          icon, contentLabel(fileAction.verb, font: context.font(.callout), color: .secondaryText),
        ])
      row.append(pressable(name, title: fileAction.verb, in: context))
      let file = ContentAction(fileAction.path, in: context, action: { fileAction.open() })
      file.describeContent("Open file \(fileAction.path)")
      file.explain(fileAction.path)
      #if os(macOS)
        file.cell?.lineBreakMode = .byTruncatingHead
      #else
        file.titleLabel?.lineBreakMode = .byTruncatingHead
      #endif
      row.append(file, share: 1)
      let toggle = pressable(trailing, title: "\(fileAction.verb) \(fileAction.path)", in: context)
      toggle.button.identify(identifier)
      row.append(toggle)
      wrapper.append(row)
      if let subtitleLabel { wrapper.append(subtitleLabel) }
      return wrapper
    }
    row.append(icon)
    row.append(headingText(subtitleLabel, in: context), share: 1)
    row.append(trailing)
    guard isEnabled else { return row }
    let control = pressable(row, title: heading, in: context)
    control.button.identify(identifier)
    return control
  }

  private func headingText(_ subtitleLabel: NativeView?, in context: NativeViewContext)
    -> NativeView
  {
    let text = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    let titleLine = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    titleLine.append(
      contentLabel(
        [titleLead, title].compactMap { $0 }.joined(separator: " "),
        font: monospacedTitle ? Theme.codeFont : context.font(.callout), color: .secondaryText,
        lines: titleLineLimit), share: 1)
    if let titleSuffix {
      titleLine.append(
        contentLabel(titleSuffix, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    text.append(titleLine)
    if let subtitleLabel { text.append(subtitleLabel) }
    return text
  }

  private func pressable(_ content: NativeView, title: String, in context: NativeViewContext)
    -> PressableContent
  {
    let header = PressableContent(content, label: title, in: context) { isExpanded.value.toggle() }
    header.button.explain("Shows details")
    #if os(macOS)
      header.button.setAccessibilityValue(isExpanded.value ? "Expanded" : "Collapsed")
    #else
      header.button.accessibilityValue = isExpanded.value ? "Expanded" : "Collapsed"
    #endif
    return header
  }
}

struct ActivityStatusView {
  let isRunning: Bool
  let isFailure: Bool
  var status: String?

  var state: State {
    if isRunning { return .running }
    if isFailure { return .failed }
    if let status, ["cancelled", "canceled"].contains(status.lowercased()) { return .cancelled }
    return .completed
  }

  enum State {
    case running, failed, cancelled, completed

    var symbol: String {
      switch self {
      case .running: "circle.dotted"
      case .failed: "xmark.circle.fill"
      case .cancelled: "minus.circle"
      case .completed: "checkmark.circle"
      }
    }

    var label: LocalizedStringResource {
      switch self {
      case .running: "Running"
      case .failed: "Failed"
      case .cancelled: "Cancelled"
      case .completed: "Completed"
      }
    }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let color: NativeColor = state == .failed ? Theme.failure.resolve(in: context) : .secondaryText
    let icon = contentIcon(state.symbol, color: color)
    icon.describeContent(String(localized: state.label))
    if state == .completed { icon.fade(0.65) }
    return icon
  }
}

struct DetailSectionsView {
  let sections: [DetailSection]
  let rowID: String
  static let defaultLimit = 24
  var maxSections = Self.defaultLimit

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for section in sections.prefix(max(0, maxSections)) {
      let box = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      let header = NativeStack(.horizontal, alignment: .center)
      header.append(
        contentLabel(
          section.title.uppercased(), font: context.font(.caption1, weight: .semibold),
          color: .secondaryText), share: 1)
      if !section.isCode {
        header.append(
          ContentAction("Copy \(section.title)", symbol: "doc.on.doc", iconOnly: true, in: context)
          {
            context.copyWithConfirmation(section.text, confirmation: "Copied")
          })
      }
      box.append(header)
      if section.isCode {
        if let diff = DiffSummary.parse(section.text) {
          box.append(DiffView(diff: diff).makeView(in: context))
        } else {
          box.append(
            CodeBlockView(code: section.text, language: nil, maxLines: 30).makeView(in: context))
        }
      } else {
        box.append(contentLabel(section.text, font: context.font(.callout), selectable: true))
      }
      stack.append(box.named("activity-detail-\(rowID)-\(section.id)"))
    }
    if sections.count > maxSections {
      stack.append(
        contentLabel(
          "\(sections.count - maxSections) more sections are available in the web app.",
          font: context.font(.caption1), color: .secondaryText))
    }
    return stack
  }
}
