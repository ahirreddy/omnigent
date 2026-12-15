import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension LookFixtures {
  // MARK: Connection

  /// A session's detail while the server is away, coming back and back: the connection line on
  /// top and the transcript. The composer's line shows offline only; while the window's line
  /// covers an outage, the composer does not repeat it.
  static func connection(_ screen: LookScreen, in values: NativeViewContext) -> NativeView {
    let state: ConnectionBannerState? =
      switch screen {
      case .connectionReconnecting: .reconnecting(detail: "Could not connect to the server.")
      case .connectionUnreachable: .unreachable(detail: "The network connection was lost.")
      case .connectionReconnected: .reconnected
      default: nil
      }
    let stack = NativeStack()
    if let state {
      stack.append(ConnectionStatusBanner(state: state, retry: {}).makeView(in: values))
    }
    stack.append(connectionTranscript(in: values), share: 1)
    if let notice = connectionNotice(screen) {
      stack.append(
        NativeStack(
          insets: .init(horizontal: 0, vertical: Theme.Spacing.small),
          views: [
            ConnectionNoticeRow(notice: notice, reconnect: {}).makeView(in: values)
          ]))
    }
    if screen == .connectionOffline {
      let bar = SidebarNativeBar(
        .offline, message: "Offline \u{2014} showing saved sessions", retry: {})
      stack.append(bar.makeView(in: values))
    }
    return stack
  }

  private static func connectionNotice(_ screen: LookScreen) -> ComposerConnectionNotice? {
    switch screen {
    case .connectionOffline:
      ComposerConnectionNotice(
        message: "Offline \u{2014} showing saved messages", isOffline: true)
    default: nil
    }
  }

  /// A few lines of a conversation under the connection line.
  private static func connectionTranscript(in values: NativeViewContext) -> NativeView {
    let bubble = NativeStack(
      insets: .init(Theme.Spacing.medium),
      views: [
        contentLabel("Run the test suite and fix what fails.", font: values.font(.body))
      ])
    bubble.backdrop = ThemeBackdrop(.card(tint: .hover), in: values, radius: Theme.Radius.medium)
    let row = NativeStack(.horizontal)
    row.appendSpace()
    row.append(bubble)
    let stack = NativeStack(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
      views: [
        row,
        contentLabel(
          "All 214 tests pass. Two were flaky on the first run; both now wait for the server to answer.",
          font: values.font(.body)),
      ])
    stack.appendSpace()
    return stack
  }
}
