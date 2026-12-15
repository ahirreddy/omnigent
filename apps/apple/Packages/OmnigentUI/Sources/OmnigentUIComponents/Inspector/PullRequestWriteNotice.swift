import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestWriteNotice {
  let checkAgain: (@MainActor () -> Void)?
  let acknowledge: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: 6, insets: .init(Theme.Spacing.medium))
    stack.append(contentLabel("Waiting to confirm a change", font: context.font(.headline)))
    stack.append(
      contentLabel(
        "Refresh to check what the provider saved before making another change.",
        font: context.font(.body)))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let checkAgain { row.append(ContentAction("Refresh", in: context, action: checkAgain)) }
    row.append(
      ContentAction("I checked the provider", in: context) { [weak row] in
        var anchor = context
        anchor.presentationAnchor = row
        anchor.confirm(
          "Allow changes to this pull request again?",
          message: "Confirm that you checked the previous change on the provider.",
          accept: "Allow Changes", action: acknowledge)
      })
    stack.append(row)
    return stack
  }
}

struct PullRequestErrorBar {
  let message: String
  let dismiss: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.backdrop = ThemeBackdrop(.card(tint: Theme.failure.opacity(0.08)), in: context)
    line.append(
      contentIcon("exclamationmark.triangle.fill", color: Theme.failure.resolve(in: context)))
    line.append(contentLabel(message, font: context.font(.callout), selectable: true), share: 1)
    if let dismiss {
      line.append(
        ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context, action: dismiss))
    }
    return line
  }
}

func requestNotice(
  _ title: String, symbol: String = "arrow.triangle.pull", message: String? = nil,
  action: NativeView? = nil, in context: NativeViewContext
) -> NativeView {
  let stack = NativeStack(spacing: Theme.Spacing.small, alignment: .center)
  stack.append(contentIcon(symbol, size: 34))
  stack.append(contentLabel(title, font: context.font(.headline)))
  if let message {
    stack.append(
      contentLabel(message, font: context.font(.body), color: .secondaryText, selectable: true))
  }
  if let action { stack.append(action) }
  return inspectorCentered(stack)
}

/// The address editor remains in place through failed and in-flight link requests.
final class RequestLinkEntry: NativeSlot {
  @Observable fileprivate final class Address { var value = "" }
  private let address = Address()
  private var extras: PullRequestPanelExtras?
  private var close: (() -> Void)?
  private let validation = NativeObservation()

  func show(
    linking: Bool, extras: PullRequestPanelExtras, in context: NativeViewContext,
    close: @escaping () -> Void
  ) {
    self.extras = extras
    self.close = close
    guard linking && extras.actions.link != nil else {
      validation.cancel()
      content = nil
      address.value = ""
      return
    }
    let button: ContentAction
    if let current = linkButton {
      button = current
    } else {
      let field = ContentField(
        extras.provider.linkPlaceholder,
        text: NativeValue(
          get: { [address] in address.value }, set: { [address] in address.value = $0 }),
        in: context)
      field.field.identify("pr-link-url")
      field.field.describeContent("Pull request URL")
      field.onSubmit = { [weak self] in self?.submit() }
      field.keyPressed = { [weak self] key in
        guard key == .cancel else { return false }
        self?.close?()
        return true
      }
      field.focusWhenShown()
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
      line.append(field, share: 1)
      button = ContentAction("Link", in: context) { [weak self] in self?.submit() }
      linkButton = button
      line.append(button)
      line.append(ContentAction("Cancel", in: context) { [weak self] in self?.close?() })
      content = NativeStack(views: [line, contentDivider()])
    }
    validation.bind { [address] in
      context.isEnabled && !extras.isBusy
        && !address.value.trimmingCharacters(in: .whitespaces).isEmpty
    } update: { [weak button] in
      button?.isEnabled = $0
    }
  }

  private weak var linkButton: ContentAction?

  private func submit() {
    guard let extras, !extras.isBusy, let link = extras.actions.link,
      !address.value.trimmingCharacters(in: .whitespaces).isEmpty
    else { return }
    link(address.value) { [weak self] linked in
      if linked { self?.close?() }
    }
  }
}
