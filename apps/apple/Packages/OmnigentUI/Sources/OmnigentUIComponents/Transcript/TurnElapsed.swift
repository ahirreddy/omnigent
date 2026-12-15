import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The live turn's elapsed time, shared by the chat and CLI styles: "Working · 12s" in chat and
/// "Working (12s · esc to interrupt)" in CLI, as the Codex CLI shows it.
nonisolated enum TurnElapsed {
  /// When the running turn started: the store's time, else the timestamp of the message that
  /// started it. `nil` when neither is known, so no wrong time is shown.
  /// - Parameter state: The conversation.
  /// - Returns: The start, while a turn runs.
  static func start(in state: ConversationViewState) -> Date? {
    guard state.header.status == .running else { return nil }
    if let started = state.turnStartedAt { return started }
    guard let prompt = state.rows.last(where: { $0.role == .user }) else { return nil }
    return state.timestamps[prompt.id] ?? prompt.createdAt
  }

  /// "12s" or "1m 4s" since `start`.
  static func elapsed(since start: Date, now: Date) -> String {
    TurnLayout.duration(max(0, now.timeIntervalSince(start)).rounded(.down))
  }

  /// "Working · 12s", or "Working" without a start.
  static func label(since start: Date?, now: Date) -> String {
    guard let start else { return "Working" }
    return "Working \u{00B7} \(elapsed(since: start, now: now))"
  }

  /// "Worked for 3s" under a settled answer.
  static func worked(_ duration: TimeInterval) -> String {
    "Worked for \(TurnLayout.duration(duration))"
  }
}

/// Re-renders its content once a second while a start is known; otherwise once.
final class ElapsedTimeline: NativeSlot {
  private var ticking: Task<Void, Never>?
  private let label: ContentLabel
  private let render: @MainActor (Date) -> String

  init(
    start: Date?, font: NativeFont, color: NativeColor = .secondaryText,
    render: @escaping @MainActor (Date) -> String
  ) {
    self.render = render
    label = contentLabel(render(Date()), font: font, color: color)
    super.init(frame: .zero)
    content = label
    guard start != nil else { return }
    attachmentDidChange = { [weak self] attached in self?.schedule(attached) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  isolated deinit { ticking?.cancel() }

  private func schedule(_ attached: Bool) {
    ticking?.cancel()
    guard attached else { return }
    ticking = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }

  private func refresh() {
    label.setContent(render(Date()))
    contentParent?.requestLayout()
  }
}

extension TypingIndicator {
  static func makeView(in context: NativeViewContext) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion).makeView(in: context), width: size.width,
      height: size.height)
  }
}

extension LiveIndicator {
  static func makeView(in context: NativeViewContext, color: ThemeColor = .running) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion, color: color).makeView(in: context),
      width: size.width, height: size.height)
  }
}

struct WorkedForLabel {
  let duration: TimeInterval
  let finished: Date?
  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(
      TurnElapsed.worked(duration), font: context.font(.caption1), color: .secondaryText)
    label.explain(finished.map { "Finished \(MessageTimestamp.format($0, now: Date()))" })
    return label.named("worked-for")
  }
}

enum TurnStatusRow {
  static let glyphWidth: CGFloat = 26
  static func make(glyph: NativeView, label: NativeView) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let column = NativeStack(.vertical, alignment: .start, views: [glyph])
    row.append(column, fixed: glyphWidth)
    row.append(label, share: 1)
    return row
  }
}

struct StartupDeliveryLabel {
  let outcome: StartupDelivery
  let rowID: String

  var title: LocalizedStringResource {
    outcome == .notDelivered ? "Not delivered" : "Delivery unconfirmed"
  }
  static let symbol = "exclamationmark.circle"
  var identifier: String { "message-undelivered-\(rowID)" }

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      if let view = MacMessageAccessory(.startupDelivery(outcome), rowID: rowID, in: context) {
        return view
      }
    #endif
    return NativeStack(
      .horizontal, spacing: Theme.Spacing.small, alignment: .center,
      views: [
        contentIcon(Self.symbol),
        contentLabel(
          String(localized: title), font: context.font(.caption1), color: .secondaryText),
      ]
    ).named(identifier)
  }
}

struct RespondingLabel {
  static let title: LocalizedStringResource = "Responding"
  static let preparingTitle: LocalizedStringResource = "Preparing a reply"
  var preparing = false

  func makeView(in context: NativeViewContext) -> NativeView {
    TurnStatusRow.make(
      glyph: preparing
        ? TypingIndicator.makeView(in: context) : LiveIndicator.makeView(in: context),
      label: contentLabel(
        String(localized: preparing ? Self.preparingTitle : Self.title),
        font: context.font(.callout), color: .secondaryText))
  }
}

struct AssistantMessageFooter {
  let row: Row
  let decoration: MessageDecoration
  let actions: ConversationActions
  let focus: NativeValue<Bool>

  func makeView(in context: NativeViewContext) -> NativeView {
    if row.isStreaming {
      return row.text.isEmpty ? NativeSlot(frame: .zero) : RespondingLabel().makeView(in: context)
    }
    let line = NativeStack(.horizontal, alignment: .center)
    if let workedFor = decoration.workedFor {
      line.append(
        WorkedForLabel(duration: workedFor, finished: decoration.timestamp).makeView(in: context))
    }
    line.appendSpace()
    line.append(
      MessageActionRow(
        row: row, actions: actions, timestamp: decoration.timestamp,
        focus: focus
      ).makeView(in: context))
    return line
  }
}
