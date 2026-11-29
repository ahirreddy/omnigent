import OmnigentCoreFFI
import OmnigentStores
import SwiftUI

struct DeviceUIFeatureSheet: View {
  let pages: PagesStore
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("UI feature flags").font(.headline)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }.padding()
      Form {
        Section {
          ForEach(LocalUIFeature.allCases) { feature in
            if let server = pages.featureDefault(feature) {
              Picker(
                feature.title,
                selection: Binding(
                  get: { pages.override(for: feature) },
                  set: { pages.setOverride($0, for: feature) })
              ) {
                Text("Automatic (\(server.enabled ? "On" : "Off"))").tag(
                  DeviceFeatureChoice.automatic)
                Text("On").tag(DeviceFeatureChoice.enabled)
                Text("Off").tag(DeviceFeatureChoice.disabled)
              }
            }
          }
        } footer: {
          Text("Automatic follows this server. Your choices apply on this device.")
        }
        Button("Reset all to Automatic") { pages.clearUIFeatureOverrides() }
          .disabled(!LocalUIFeature.allCases.contains { pages.override(for: $0) != .automatic })
      }.formStyle(.grouped)
    }
    #if os(macOS)
      .frame(minWidth: 420, idealWidth: 500, minHeight: 360, idealHeight: 540)
    #endif
  }
}
