public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What the new-session page shows before its composer can, such as an Add nested agent page
/// whose source is loading or can't be read: one line, a spinner while waiting, and an optional
/// way on.
public struct NewSessionNotice {
  private let title: String
  private let message: String
  private let isWaiting: Bool
  private let action: (title: String, run: @MainActor () -> Void)?

  /// Creates the notice.
  /// - Parameters:
  ///   - title: The navigation title.
  ///   - message: The line to show.
  ///   - isWaiting: Shows a spinner above it.
  ///   - action: A button under it, such as "Continue in a new session".
  public init(
    title: String, message: String, isWaiting: Bool = false,
    action: (title: String, run: @MainActor () -> Void)? = nil
  ) {
    self.title = title
    self.message = message
    self.isWaiting = isWaiting
    self.action = action
  }

  /// The notice.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.extraLarge),
      alignment: .center)
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    stack.appendSpace()
    stack.append(context.formHeading(title))
    if isWaiting {
      stack.append(LoadingCaptionView(title: message).named("new-session-notice"))
    } else {
      let label = contentLabel(message, font: context.font(.body), color: .secondaryText)
      label.alignmentForNotice()
      stack.append(label.named("new-session-notice"))
    }
    if let action {
      stack.append(
        ContentAction(action.title, in: context, action: action.run).named(
          "new-session-notice-action"))
    }
    stack.appendSpace()
    return stack
  }
}

extension ContentLabel {
  fileprivate func alignmentForNotice() {
    #if os(macOS)
      alignment = .center
    #else
      textAlignment = .center
    #endif
  }
}
