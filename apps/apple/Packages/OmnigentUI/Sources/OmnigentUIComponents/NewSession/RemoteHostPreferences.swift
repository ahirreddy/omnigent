import SwiftUI

extension RemoteHostInventory {
  /// Settings shared by all instances on this Mac.
  public struct Preferences: Sendable {
    let fields: [String: String]
    let access: @Sendable (String, String?) async throws -> String

    /// Labels indexed by provider key and a read/write operation. Passing nil reads.
    public init(
      fields: [String: String], access: @escaping @Sendable (String, String?) async throws -> String
    ) {
      self.fields = fields
      self.access = access
    }
  }
}

struct RemoteHostPreferences: View {
  let preferences: RemoteHostInventory.Preferences
  @State private var expanded = false
  @State private var setting: String
  @State private var saved: String?
  @State private var value = ""
  @State private var saving = false
  @State private var error: String?

  init(_ preferences: RemoteHostInventory.Preferences) {
    self.preferences = preferences
    _setting = State(initialValue: preferences.fields.keys.min() ?? "")
  }

  var body: some View {
    Section {
      DisclosureGroup("Provider Preferences", isExpanded: $expanded) {
        Picker("Setting", selection: $setting) {
          ForEach(preferences.fields.keys.sorted(), id: \.self) { key in
            Text(preferences.fields[key] ?? key).tag(key)
          }
        }.disabled(saving)
        HStack {
          TextField("Value", text: $value)
          Button("Save") {
            saving = true
            Task {
              defer { saving = false }
              await update(setting, newValue: value)
            }
          }.disabled(saved == nil || value == saved || value.isEmpty || saving)
        }
        .disabled(saved == nil || saving)
        if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .task(id: expanded ? setting : nil) {
      guard expanded else { return }
      saved = nil
      value = ""
      await update(setting, newValue: nil)
    }
  }

  private func update(_ key: String, newValue: String?) async {
    do {
      let current = try await preferences.access(key, newValue)
      guard !Task.isCancelled && key == setting else { return }
      saved = current
      value = current
      error = nil
    } catch {
      if !Task.isCancelled && key == setting { self.error = error.localizedDescription }
    }
  }
}
