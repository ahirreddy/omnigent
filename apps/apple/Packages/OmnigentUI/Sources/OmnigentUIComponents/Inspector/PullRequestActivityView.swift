import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias PullRequestActivityRepresentable = NativeControlConfiguration
#else
  typealias PullRequestActivityRepresentable = NativeControlConfiguration
#endif

struct PullRequestActivityView: PullRequestActivityRepresentable {
  let activity: PullRequestActivity
  let provider: String
  let open: (@MainActor (URL) -> Void)?

  #if os(macOS)
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: nsView)
    }

    typealias Coordinator = Void
    typealias Control = PullRequestActivityFace
    func makeControl(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func refresh(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #else
    func measure(
      _ proposal: ControlSizeLimit, control uiView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: uiView)
    }

    typealias Coordinator = Void
    typealias Control = PullRequestActivityFace
    func makeControl(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func refresh(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #endif

  private func fittedSize(_ proposal: ControlSizeLimit, view: PullRequestActivityFace)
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
