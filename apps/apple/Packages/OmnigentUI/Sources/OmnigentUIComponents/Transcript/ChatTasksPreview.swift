import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The chat's one-line task preview (the web's `ChatTasksPreview`): "Tasks 3/7 · Profiling the
/// request".
nonisolated public struct ChatTasksPreviewState: Hashable, Sendable {
  /// The words that lead a task waiting for the user.
  public static let waitingForYou = "Waiting for you"

  /// Tasks finished, failed ones included.
  public var finished: Int
  /// All the tasks.
  public var total: Int
  /// The task waiting, running or next, or how they finished; `nil` says nothing more.
  public var text: String?
  /// The plan's name, which the preview's tooltip shows.
  public var planName: String?

  /// Creates a preview.
  /// - Parameters:
  ///   - finished: Finished tasks.
  ///   - total: All tasks.
  ///   - text: The line after the count.
  ///   - planName: The plan's name.
  public init(finished: Int, total: Int, text: String?, planName: String?) {
    self.finished = finished
    self.total = total
    self.text = text
    self.planName = planName
  }

  /// A task waits for the user, which the line names first.
  var isWaiting: Bool { text?.hasPrefix("\(Self.waitingForYou):") == true }

  /// What VoiceOver reads.
  var accessibilityLabel: String {
    let plan = planName.map { " for \($0)" } ?? ""
    let rest = text.map { ": \($0)" } ?? ""
    return "Tasks\(plan), \(finished) of \(total) finished\(rest)"
  }
}

/// The preview pinned above the chat while the session has tasks; a click opens the Tasks tab.
/// It reads the tasks itself, so their changes draw it and not the conversation.
struct ChatTasksPreviewBar {
  let read: @MainActor () -> ChatTasksPreviewState?
  let open: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(reading: read) { state in
      guard let state else { return nil }
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
        alignment: .center)
      row.backdrop = ThemeBackdrop(
        .card(tint: .controlTint.opacity(0.1), stroke: .controlTint.opacity(0.25)),
        in: context, radius: Theme.Radius.large)
      row.append(contentIcon("checklist", color: context.controlAccent))
      row.append(contentLabel("Tasks", font: context.font(.callout, weight: .medium), lines: 1))
      row.append(
        contentLabel(
          "\(state.finished)/\(state.total)",
          font: .monospacedDigitSystemFont(
            ofSize: context.font(.callout).pointSize, weight: .regular), color: .secondaryText,
          lines: 1))
      if let text = state.text {
        row.append(contentLabel("·", font: context.font(.callout), color: .secondaryText))
        row.append(description(text, waiting: state.isWaiting, in: context), share: 1)
      } else {
        row.appendSpace()
      }
      row.append(contentIcon("chevron.right", size: 12))
      let button = PressableContent(row, label: state.accessibilityLabel, in: context, action: open)
      button.button.identify("tasks-preview")
      button.button.explain(state.planName ?? "Show the Tasks tab")
      let width =
        context.hasDeviceHinge
        ? context.transcriptAppearance.contentWidth.maxWidth : Theme.transcriptWidth
      return ContentColumn(
        button, maximum: width,
        insets: .init(
          horizontal: Theme.Spacing.medium,
          vertical: Theme.Spacing.extraSmall))
    }
  }

  private func description(_ text: String, waiting: Bool, in context: NativeViewContext)
    -> NativeView
  {
    let detail = contentLabel(text, font: context.font(.callout), lines: 1)
    if waiting {
      let attributed = NSMutableAttributedString(string: text)
      let lead = ChatTasksPreviewState.waitingForYou
      attributed.addAttributes(
        [
          .foregroundColor: Theme.attention.resolve(in: context),
          .font: context.font(.callout, weight: .medium),
        ], range: NSRange(location: 0, length: lead.utf16.count))
      #if os(macOS)
        detail.attributedStringValue = attributed
      #else
        detail.attributedText = attributed
      #endif
    }
    return detail
  }
}
