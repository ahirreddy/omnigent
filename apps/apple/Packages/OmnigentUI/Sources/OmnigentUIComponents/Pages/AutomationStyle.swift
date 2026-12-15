import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum AutomationStyle {
  static let cardRadius: CGFloat = 10

  static func gutter(_ layout: LayoutWidth) -> CGFloat {
    layout == .compact ? Theme.Spacing.large : Theme.Spacing.extraLarge
  }

  static func brandColor(_ source: String) -> NativeColor {
    switch source {
    case "jira": .systemBlue
    case "slack": .systemPurple
    case "linear": .systemIndigo
    case "pagerduty": .systemGreen
    default: .primaryText
    }
  }

  static func card(in context: NativeViewContext, highlighted: Bool = false) -> ThemeBackdrop {
    ThemeBackdrop(
      .card(tint: highlighted ? .hover : nil, stroke: .border),
      in: context, radius: cardRadius)
  }
}

struct AutomationErrorBanner {
  let message: String
  var detail: String?
  var actionTitle: String?
  var action: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    line.backdrop = AutomationStyle.card(in: context)
    line.append(contentIcon("exclamationmark.triangle.fill", color: .systemRed))
    let text = NativeStack(
      spacing: Theme.Spacing.tiny, views: [contentLabel(message, font: context.font(.body))])
    if let detail {
      text.append(
        contentLabel(detail, font: context.font(.caption1), color: .secondaryText, lines: 2))
    }
    line.append(text, share: 1)
    if let actionTitle, let action {
      line.append(ContentAction(actionTitle, in: context, action: action))
    }
    return line
  }
}

struct AutomationLoadingRow {
  let title: String
  var verticalPadding: CGFloat = 48

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: verticalPadding))
    row.appendSpace()
    row.append(inspectorSpinner())
    row.append(contentLabel(title, font: context.font(.body), color: .secondaryText))
    row.appendSpace()
    row.describeContent(title)
    return row
  }
}
