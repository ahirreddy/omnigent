import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct RemoteHostForwardForm {
  let name: String
  let submit: (UInt16, UInt16, Bool) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let local = NativeValue.local("")
    let remote = NativeValue.local("")
    let direction = NativeValue.local(0)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    stack.append(context.formHeading("Forward a port · \(name)"))
    stack.append(
      ContentSegments(
        "Listen on", labels: ["This Mac", "Remote host"], selection: direction, in: context))
    stack.append(ContentField("Port on this Mac", text: local, in: context))
    stack.append(ContentField("Port on remote host", text: remote, in: context))
    let start = ContentAction("Start Forward", in: context) {
      guard let first = UInt16(local.value), let second = UInt16(remote.value), first > 0,
        second > 0
      else { return }
      context.dismiss()
      submit(first, second, direction.value == 1)
    }
    stack.append(
      ObservedContent(
        reading: { (UInt16(local.value) ?? 0) > 0 && (UInt16(remote.value) ?? 0) > 0 },
        render: { valid in
          start.isEnabled = valid && context.isEnabled
          return start
        }))
    return NativeScrollPane(content: stack)
  }
}
