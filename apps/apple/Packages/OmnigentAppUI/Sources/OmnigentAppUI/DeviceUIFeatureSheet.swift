import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Device overrides follow live server defaults while this settings sheet is open.
struct DeviceUIFeatureSheet {
  let pages: PagesStore

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = ObservedContent {
      let section = context.formSection()
      for feature in LocalUIFeature.allCases {
        guard let server = pages.featureDefault(feature) else { continue }
        let value = NativeValue(
          get: { pages.override(for: feature) },
          set: { pages.setOverride($0, for: feature) })
        section.append(
          context.formChoice(
            feature.title, selection: value,
            options: [
              (.automatic, "Automatic (\(server.enabled ? "On" : "Off"))"),
              (.enabled, "On"), (.disabled, "Off"),
            ], identifier: "feature-\(feature.rawValue)"))
      }
      let reset = ContentAction("Reset all to Automatic", in: context) {
        pages.clearUIFeatureOverrides()
      }
      reset.isEnabled = LocalUIFeature.allCases.contains { pages.override(for: $0) != .automatic }
      let note = context.formDetail(
        "Automatic follows this server. Your choices apply on this device.")
      return NativeStack(
        spacing: 12, insets: .init(16), views: [section, note, reset.named("reset-ui-features")])
    }
    return NativeScrollPane(content: content)
  }
}
