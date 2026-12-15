import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

struct RemoteHostPreferences {
  let preferences: RemoteHostInventory.Preferences

  init(_ preferences: RemoteHostInventory.Preferences) { self.preferences = preferences }

  func makeView(in context: NativeViewContext) -> NativeView {
    let keys = preferences.fields.keys.sorted()
    let setting = NativeValue.local(keys.first ?? "")
    return contentDisclosure("Provider Preferences", expanded: .local(false), in: context) {
      let saving = NativeValue.local(false)
      let picker = ObservedContent(
        reading: { saving.value },
        render: { disabled in
          context.setting(\.isEnabled, !disabled && context.isEnabled).formChoice(
            "Setting", selection: setting,
            options: keys.map { ($0, preferences.fields[$0] ?? $0) })
        })
      let detail = ObservedContent(
        reading: { setting.value },
        render: { key in
          ContentLoad(LoadingCaptionView(title: "Reading setting…")) { present in
            do {
              let saved = try await preferences.access(key, nil)
              guard !Task.isCancelled else { return }
              present(editor(key, initial: saved, saving: saving, in: context))
            } catch {
              if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
            }
          }
        })
      return NativeStack(.vertical, spacing: Theme.Spacing.small, views: [picker, detail])
    }
  }

  private func editor(
    _ key: String, initial: String, saving: NativeValue<Bool>, in context: NativeViewContext
  ) -> NativeView {
    let saved = NativeValue.local(initial)
    let value = NativeValue.local(initial)
    let error = NativeSlot(frame: .zero)
    let field = ContentField("Value", text: value, in: context)
    let button = ContentAction("Save", in: context) { [weak field, weak error] in
      guard !saving.value else { return }
      let text = value.value
      saving.value = true
      field?.setEditable(false)
      Task { [weak field, weak error] in
        defer {
          saving.value = false
          field?.setEditable(context.isEnabled)
        }
        do {
          let current = try await preferences.access(key, text)
          saved.value = current
          value.value = current
          error?.content = nil
        } catch let issue {
          error?.content = context.formDetail(issue.localizedDescription)
        }
      }
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(field, share: 1)
    row.append(
      ObservedContent(
        reading: {
          !value.value.isEmpty && value.value != saved.value && !saving.value
        },
        render: { enabled in
          button.isEnabled = enabled && context.isEnabled
          return button
        }))
    return NativeStack(.vertical, views: [row, error])
  }
}
