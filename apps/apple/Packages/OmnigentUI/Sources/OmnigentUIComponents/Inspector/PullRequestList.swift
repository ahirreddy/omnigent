import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias LinkedRequests = MacLinkedPullRequestList
#else
  import UIKit
  private typealias LinkedRequests = MobileLinkedPullRequestList
#endif

/// A pull request's status as the web's icon set draws it.
struct PullRequestStatusIcon {
  let status: PullRequestSummary.Status

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    contentIcon(Self.symbol(status), size: 16, color: Self.color(status).resolve(in: context))
  }

  static func symbol(_ status: PullRequestSummary.Status) -> String {
    switch status {
    case .merged: "arrow.triangle.merge"
    case .closed: "xmark.circle"
    case .conflicts: "arrow.left.arrow.right.circle"
    case .failing: "xmark.circle.fill"
    case .ready: "checkmark.circle.fill"
    case .running: "circle.dotted.circle"
    case .draft: "circle.dashed"
    case .open, .unknown: "arrow.triangle.pull"
    }
  }

  static func color(_ status: PullRequestSummary.Status) -> ThemeColor {
    switch status {
    case .ready, .open: .prGreen
    case .conflicts, .failing, .closed: .prRed
    case .running: .prAmber
    case .merged: .prPurple
    case .draft, .unknown: .secondary
    }
  }
}

/// Linked pull requests, newest first as the server orders them. Choosing one opens it in the
/// panel when the app can read it, otherwise its page.
struct PullRequestList {
  let pullRequests: [PullRequestSummary]
  let open: (@MainActor (URL) -> Void)?
  var actions = PullRequestPanelActions()
  /// Each PR's live checks or offline badge, by URL.
  var rows: [String: PullRequestRowExtras] = [:]
  /// The provider, for "Open in GitHub".
  var providerName = "GitHub"

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = LinkedRequestContent(frame: .zero)
    update(list, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? LinkedRequestContent)?.show(self, in: context)
  }
}

final class LinkedRequestContent: NativeSlot {
  private var clock: Timer?
  private var visible = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.schedule() }
  }

  isolated deinit { clock?.invalidate() }

  func show(_ source: PullRequestList, in context: NativeViewContext) {
    visible = !context.isTabContentHidden
    if source.pullRequests.isEmpty {
      content = requestNotice(
        "No pull requests",
        message: "Pull requests created or worked on in this session appear here.", in: context)
    } else {
      let table = LinkedRequests(source: source, now: .now)
      if let list = content as? BoundControl<LinkedRequests> {
        list.apply(table, in: context)
      } else {
        content = table.makeView(in: context)
      }
    }
    schedule()
  }

  private func schedule() {
    guard visible, contentIsAttached, let list = content as? BoundControl<LinkedRequests>,
      list.configuration.source.rows.values.contains(where: { $0.updatedAt != nil })
    else {
      clock?.invalidate()
      clock = nil
      return
    }
    guard clock == nil else { return }
    let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let list = self?.content as? BoundControl<LinkedRequests> else { return }
        let table = LinkedRequests(source: list.configuration.source, now: .now)
        list.apply(table, in: list.context.environment)
      }
    }
    timer.tolerance = 5
    clock = timer
    RunLoop.main.add(timer, forMode: .common)
  }
}
