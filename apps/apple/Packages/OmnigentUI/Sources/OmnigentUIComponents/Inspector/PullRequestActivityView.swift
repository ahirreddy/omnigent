import SwiftUI

#if os(macOS)
  typealias PullRequestActivityRepresentable = NSViewRepresentable
#else
  typealias PullRequestActivityRepresentable = UIViewRepresentable
#endif

struct PullRequestActivityView: PullRequestActivityRepresentable {
  let activity: PullRequestActivity
  let provider: String
  let open: (@MainActor (URL) -> Void)?

  #if os(macOS)
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: nsView)
    }

    func makeNSView(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func updateNSView(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #else
    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: uiView)
    }

    func makeUIView(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func updateUIView(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #endif

  private func fittedSize(_ proposal: ProposedViewSize, view: PullRequestActivityFace)
    -> CGSize?
  {
    guard let content = view.content else { return nil }
    let ideal =
      content.heading.size().width + content.age.size().width + content.linkWidth + 4
      * Theme.Spacing.medium
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ceil(ideal)
    return view.layout(for: width)?.size
  }
}
