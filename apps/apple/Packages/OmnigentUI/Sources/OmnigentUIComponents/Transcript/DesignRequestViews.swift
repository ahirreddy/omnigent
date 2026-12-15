import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DesignRequestSubject {
  let request: DesignRequest

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    row.append(
      contentIcon(request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble"))
    row.append(
      contentLabel(request.subject, font: context.font(.callout), color: .secondaryText), share: 1)
    stack.append(row)
    if request.noScreenshot {
      stack.append(
        contentLabel(
          DesignRequest.noScreenshotNote, font: context.font(.caption1), color: .secondaryText))
    }
    return stack.named("design-request-subject")
  }
}
