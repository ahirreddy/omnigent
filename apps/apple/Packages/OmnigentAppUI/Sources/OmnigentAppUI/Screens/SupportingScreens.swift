import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ConnectionIssuesBanner {
  let connection: ConnectionStore
  var retry: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stack = NativeStack()
    let status = ObservedContent {
      Self.status(connection.health)
    } render: { status in
      guard let status else { return nil }
      return ConnectionStatusBanner(state: status, retry: retry).makeView(in: context)
    }
    stack.append(status)
    let issue = ObservedContent { () -> String? in
      let issues = Self.shownIssues(connection)
      guard let issue = issues.last else { return nil }
      return issues.count > 1
        ? "\(issue.error.message) (\(issues.count) problems)" : issue.error.message
    } render: { message in
      guard let message else { return nil }
      return TabFailureBanner(message: message, dismiss: connection.dismissIssues)
        .makeView(in: context, identifier: "connection.issue", buttonID: "issues.dismiss")
    }
    stack.append(issue)
    return stack.named("connection.issues")
  }

  static func status(_ health: ConnectionHealth) -> ConnectionBannerState? {
    if health.showsReconnected { return .reconnected }
    switch health.visibleDisruption {
    case .online, .offline, nil: return nil
    case .reconnecting(let reason, _): return .reconnecting(detail: ConnectionReason.text(reason))
    case .unreachable(let error): return .unreachable(detail: ConnectionReason.text(error))
    }
  }

  /// Whether the state line covers an outage of the server connection, which the composer
  /// then leaves to it.
  static func showsOutage(_ health: ConnectionHealth) -> Bool {
    switch health.visibleDisruption {
    case .reconnecting, .unreachable: true
    case .online, .offline, nil: false
    }
  }

  /// The failures to show: while the server can't be reached the state line says so, and its
  /// return clears them, so failures that only say the network is down wait unseen.
  static func shownIssues(_ connection: ConnectionStore) -> [CoreIssue] {
    connection.issues.filter { !$0.error.isConnectivityProblem }
  }
}

struct TabFailureBanner {
  let message: String
  let dismiss: @MainActor () -> Void

  func makeView(
    in context: NativeViewContext, identifier: String = "tab-failure",
    buttonID: String = "tab-failure.dismiss"
  ) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: 10, insets: .init(horizontal: 12, vertical: 6), alignment: .center)
    line.backdrop = ThemeBackdrop(.bar, in: context)
    line.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle", in: context,
        color: .systemRed, selectable: true), share: 1)
    line.append(ContentAction("Dismiss", in: context, action: dismiss).named(buttonID))
    return line.named(identifier)
  }
}
