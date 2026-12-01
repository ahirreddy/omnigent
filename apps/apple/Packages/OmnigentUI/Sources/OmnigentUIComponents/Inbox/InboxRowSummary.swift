import SwiftUI

#if os(macOS)
  import AppKit
  typealias InboxSummaryRepresentable = NSViewRepresentable
#else
  import UIKit
  typealias InboxSummaryRepresentable = UIViewRepresentable
#endif

/// The virtualized list keeps ownership of the disclosure, swipe actions and keyboard focus.
struct InboxRowSummary: View {
  let item: InboxItem
  let now: Date?

  var body: some View {
    if let now {
      face(at: now)
    } else {
      TimelineView(.periodic(from: .now, by: 60)) { context in face(at: context.date) }
    }
  }

  private func face(at date: Date) -> some View {
    let summary = InboxSummary(item, now: date)
    return HStack(alignment: .top, spacing: Theme.Spacing.medium) {
      InboxKindTile(item: item)
      InboxSummaryText(summary: summary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      ([item.comment?.author].compactMap { $0 } + summary.lines).joined(separator: ", "))
  }
}

private struct InboxSummaryText: InboxSummaryRepresentable {
  let summary: InboxSummary

  #if os(macOS)
    func makeNSView(context: Context) -> InboxSummaryFace { InboxSummaryFace(frame: .zero) }
    func updateNSView(_ view: InboxSummaryFace, context: Context) {
      view.update(summary, environment: context.environment)
    }
  #else
    func makeUIView(context: Context) -> InboxSummaryFace {
      let view = InboxSummaryFace(frame: .zero)
      view.isUserInteractionEnabled = false
      view.isOpaque = false
      return view
    }
    func updateUIView(_ view: InboxSummaryFace, context: Context) {
      view.update(summary, environment: context.environment)
    }
  #endif

  func sizeThatFits(_ proposal: ProposedViewSize, _ view: InboxSummaryFace, context: Context)
    -> CGSize?
  {
    view.size(for: proposal.width)
  }
}
