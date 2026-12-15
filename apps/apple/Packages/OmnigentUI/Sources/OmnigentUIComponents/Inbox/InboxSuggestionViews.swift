import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Agent-authored follow-ups, links and actions share one native layout.
struct InboxSuggestionDetail {
  let item: InboxItem
  let suggestion: InboxSuggestion
  let actions: InboxActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = NativeStack(spacing: Theme.Spacing.medium)
    content.append(contentLabel(suggestion.title, font: context.font(.body, weight: .semibold)))
    content.append(MarkdownView(suggestion.body).makeView(in: context))
    for chart in suggestion.charts {
      content.append(InboxChartView(chart: chart).makeView(in: context))
    }
    if !suggestion.links.isEmpty {
      content.append(
        contentLabel(
          "Source", font: context.font(.caption1, weight: .medium),
          color: .secondaryText))
      for link in suggestion.links {
        let button = ContentAction(link.title, in: context) { actions.openLink?(link) }
        button.isEnabled = context.isEnabled && actions.openLink != nil
        button.identify("inbox-suggestion-link-\(link.id)")
        content.append(button)
      }
    }
    if !suggestion.isAdvisor { content.append(postedFrom(in: context)) }
    if let buttons = buttons(in: context) { content.append(buttons) }
    return content.named("inbox-suggestion-\(item.id)")
  }

  private func postedFrom(in context: NativeViewContext) -> NativeView {
    let title = suggestion.sourceTitle
    let link = ContentAction(title, in: context) { actions.openSource?(item) }
    link.isEnabled = context.isEnabled && actions.openSource != nil
    link.identify("inbox-suggestion-source-\(item.id)")
    let row = InboxButtonLine()
    row.append(contentLabel("Posted from", font: context.font(.callout), color: .secondaryText))
    row.append(link)
    if !item.agentName.isEmpty, item.agentName != title {
      row.append(
        contentLabel("· \(item.agentName)", font: context.font(.callout), color: .secondaryText))
    }
    return row
  }

  private func buttons(in context: NativeViewContext) -> NativeView? {
    let row = InboxButtonLine()
    if let dismiss = actions.dismissSuggestion {
      let menu = contentMenu("Dismiss", symbol: "chevron.down", iconOnly: false, in: context) {
        suggestion.dismissChoices.map { choice in
          .action(.init(title: choice.title) { dismiss(item, choice) })
        }
      }
      row.append(menu.named("inbox-suggestion-dismiss-\(item.id)"))
    }
    if let take = actions.takeSuggestionAction {
      for (index, label) in suggestion.actions.enumerated() {
        let button = ContentAction(label, in: context) { take(item, index) }
        button.styleInboxAction(primary: index == 0, in: context)
        row.append(button.named("inbox-suggestion-action-\(item.id)-\(index)"))
      }
    }
    return row.subviews.isEmpty ? nil : row
  }
}

struct InboxAutomationFailureDetail {
  let item: InboxItem
  let failure: InboxAutomationFailure
  let actions: InboxActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = NativeStack(spacing: Theme.Spacing.small)
    content.append(contentLabel(failure.name, font: context.font(.body, weight: .semibold)))
    content.append(
      contentLabel(failure.reason, font: context.font(.callout), color: .secondaryText))
    let row = InboxButtonLine()
    if let open = actions.openAutomation {
      let button = ContentAction("Open automation", symbol: "arrow.up.forward.app", in: context) {
        open(item)
      }
      button.styleInboxAction(primary: true, in: context)
      row.append(button.named("inbox-open-automation-\(item.id)"))
    }
    if let markRead = actions.markRead {
      let button = ContentAction("Mark as read", symbol: "envelope.open", in: context) {
        markRead(item)
      }
      button.styleInboxAction(primary: false, in: context)
      row.append(button.named("inbox-mark-read-\(item.id)"))
    }
    if !row.subviews.isEmpty { content.append(row) }
    return content.named("inbox-automation-failure-\(item.id)")
  }
}

extension ContentAction {
  fileprivate func styleInboxAction(primary: Bool, in context: NativeViewContext) {
    #if os(macOS)
      isBordered = true
      bezelStyle = .push
      if primary { bezelColor = context.controlAccent }
    #else
      var style = primary ? UIButton.Configuration.filled() : .bordered()
      style.title = configuration?.title
      style.image = configuration?.image
      style.imagePadding = 6
      configuration = style
    #endif
  }
}

/// Lines of agent-defined actions can exceed the phone's width.
private final class InboxButtonLine: NativeLayoutView {
  func append(_ child: NativeView) { addSubview(child) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width ?? .greatestFiniteMagnitude, place: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, place: true)
  }

  private func measure(width: CGFloat, place: Bool) -> CGSize {
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var widest: CGFloat = 0
    let gap = Theme.Spacing.small
    for view in subviews {
      let size = view.contentSizeThatFits()
      let length = min(width, size.width)
      if leading > 0, leading + length > width {
        leading = 0
        top = bottom + gap
      }
      if place {
        let left = isLayoutRightToLeft ? width - leading - length : leading
        view.place(in: CGRect(x: left, y: top, width: length, height: size.height))
      }
      widest = max(widest, leading + length)
      leading += length + gap
      bottom = max(bottom, top + size.height)
    }
    return CGSize(width: widest, height: bottom)
  }
}
