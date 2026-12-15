import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DesignRequestStrip {
  let rows: [DesignRequestRow]
  let actions: DesignRequestActions?
  static let slowNote = "The server hasn\u{2019}t answered yet; it\u{2019}s still trying"

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
    for row in rows {
      let label = contentLabel(row.label, font: context.font(.callout), lines: 2)
        .named("design-request-label-\(row.id.uuidString)")
      let summary = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
      summary.append(contentIcon(row.tool.systemImage, size: 14, color: .secondaryText))
      summary.append(
        NativeStack(spacing: Theme.Spacing.tiny, views: [label, status(row.state, in: context)]),
        share: 1)
      let controls = FlowLayout(spacing: Theme.Spacing.small, views: [])
      if let actions, case .failed(_, true) = row.state {
        let retry = ContentAction("Retry", symbol: "arrow.clockwise", in: context) {
          actions.retry(row.id)
        }
        retry.explain("Send this request again")
        controls.addSubview(retry.named("design-request-retry"))
      }
      if let actions, row.state != .sending, row.state != .slow {
        let remove = ContentAction("Remove", symbol: "xmark", in: context) {
          actions.remove(row.id)
        }
        remove.explain("Remove this request")
        controls.addSubview(remove.named("design-request-remove"))
      }
      let card = NativeStack(
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
      card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      card.append(
        controls.subviews.isEmpty ? summary : ContentPair(summary, controls, minimumLeading: 144))
      stack.append(card.named("design-request-\(row.id.uuidString)"))
    }
    return stack
  }

  private func status(_ state: DesignRequestRow.State, in context: NativeViewContext) -> NativeView
  {
    switch state {
    case .waiting: return context.formDetail("Waiting for the agent")
    case .sending, .slow:
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      line.append(inspectorSpinner(compact: true))
      line.append(context.formDetail(state == .slow ? Self.slowNote : "Sending\u{2026}"), share: 1)
      return line
    case .failed(let message, _):
      return contentCaption(
        message, symbol: "exclamationmark.circle.fill", in: context, color: .systemRed)
    }
  }
}
