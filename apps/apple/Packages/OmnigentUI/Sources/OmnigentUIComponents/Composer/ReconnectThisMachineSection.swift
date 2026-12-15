import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ReconnectThisMachineSection {
  let reconnect: @MainActor () async -> String?
  let checkAgain: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let busy = NativeValue.local(false)
    let status = NativeValue<String?>.local(nil)
    return context.formSection(views: [
      ObservedContent(
        reading: { busy.value },
        render: { working in
          if working { return LoadingCaptionView(title: "Reconnecting this Mac…") }
          return ContentAction("Reconnect This Mac", symbol: "bolt.horizontal.circle", in: context)
          {
            guard !busy.value else { return }
            busy.value = true
            Task {
              status.value = await reconnect()
              busy.value = false
              checkAgain?()
            }
          }.named("reconnect-session-this-machine")
        }),
      ObservedContent(
        reading: { status.value },
        render: { value in
          value.map { context.formDetail($0).named("reconnect-session-this-machine-status") }
        }),
      context.formDetail(
        "This session’s host is this Mac. Reconnect it here, or run the command below."),
    ])
  }
}
