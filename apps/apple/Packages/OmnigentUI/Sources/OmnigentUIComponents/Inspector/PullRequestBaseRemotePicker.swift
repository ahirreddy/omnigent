import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestBaseRemotePicker {
  let extras: PullRequestPanelExtras

  func makeView(in context: NativeViewContext) -> NativeView? {
    guard let choose = extras.setBaseRemote, !extras.baseRemotes.isEmpty else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    row.append(
      contentLabel("Workspace base", font: context.font(.caption1), color: .secondaryText), share: 1
    )
    let selected = extras.baseRemotes.first { $0.systemImage != nil }?.id ?? "Automatic"
    let menu = contentMenu(selected, symbol: "chevron.down", iconOnly: false, in: context) {
      extras.baseRemotes.map { remote in
        .action(.init(title: remote.title, symbol: remote.systemImage) { choose(remote.id) })
      }
    }
    menu.describeContent("Workspace base remote")
    menu.isEnabled = context.isEnabled && !extras.isBusy
    row.append(menu)
    return row
  }
}
