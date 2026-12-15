import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Automation-managed shares can be edited, but the next run will replace them.
struct ShareManagedNotice {
  let automation: String
  let open: (@MainActor () -> Void)?
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let notice = context.formSection()
    notice.append(
      contentCaption(
        "Sharing is managed by an automation",
        symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.warning.resolve(in: context)))
    let text =
      "Shares added or removed here are replaced with the automation’s list on each run of “\(automation)” and whenever its sharing changes. General access isn’t affected."
    notice.append(contentLabel(text, font: context.font(.callout), color: .secondaryText))
    if let open {
      notice.append(
        ContentAction("Open “\(automation)”", in: context) {
          close()
          open()
        }.named("share-managed-open"))
    }
    return notice.named("share-managed-by-automation")
  }
}
