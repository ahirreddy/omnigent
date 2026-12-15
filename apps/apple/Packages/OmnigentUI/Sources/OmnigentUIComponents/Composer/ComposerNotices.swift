import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct CommandNoticeView {
  let text: String
  let dismiss: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      alignment: .start)
    line.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    line.append(contentLabel(text, font: Theme.codeFont, selectable: true), share: 1)
    if let dismiss {
      line.append(
        ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context, action: dismiss)
          .named("composer-command-notice-dismiss"))
    }
    return line.named("composer-command-notice")
  }
}

struct ConnectionNoticeRow {
  let notice: ComposerConnectionNotice
  let reconnect: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    let color: NativeColor = notice.isFailure ? Theme.failure.resolve(in: context) : .secondaryText
    if notice.isOffline || notice.isFailure {
      row.append(contentIcon("wifi.slash", size: 14, color: color))
    } else {
      row.append(inspectorSpinner(compact: true))
    }
    row.append(
      contentLabel(notice.message, font: context.font(.callout), color: color, lines: 2), share: 1)
    if let reconnect {
      row.append(
        ContentAction("Reconnect", in: context, action: reconnect).named("composer-reconnect"))
    }
    return row.named("composer-connection")
  }
}
