public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A form section that can be embedded in the desktop column or the phone's scrolling document.
func settingsGroup(
  _ title: String? = nil, footer: String? = nil, in context: NativeViewContext,
  rows: [NativeView]
) -> NativeStack {
  let group = NativeStack(spacing: Theme.Spacing.small)
  if let title, !title.isEmpty {
    group.append(context.formHeading(title))
  }
  let controls = NativeStack(spacing: 10, insets: ContentInsets(10))
  controls.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
  for (index, row) in rows.enumerated() {
    if index != 0 { controls.append(contentDivider(), fixed: 1) }
    controls.append(row)
  }
  group.append(controls)
  if let footer, !footer.isEmpty {
    group.append(context.formDetail(footer))
  }
  return group
}

/// Reacts to settings written in other windows without replacing focused controls.
public final class SettingsDefaultsMonitor: NSObject {
  public override init() { super.init() }

  private var store: UserDefaults?
  private var action: (() -> Void)?

  /// Refreshes a settings reader when the observed store changes.
  public func watch(_ defaults: UserDefaults, action: @escaping () -> Void) {
    self.action = action
    guard defaults !== store else { return }
    store = defaults
    NotificationCenter.default.removeObserver(
      self, name: UserDefaults.didChangeNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(refresh),
      name: UserDefaults.didChangeNotification, object: defaults)
  }

  @objc nonisolated private func refresh() {
    Task { @MainActor [weak self] in self?.action?() }
  }
}

extension UserDefaults {
  func setting(_ key: String, default fallback: Bool) -> NativeValue<Bool> {
    NativeValue(
      get: { self.object(forKey: key) as? Bool ?? fallback },
      set: { self.set($0, forKey: key) })
  }

  func setting<Value: RawRepresentable & Sendable>(_ key: String, default fallback: Value)
    -> NativeValue<
      Value
    >
  where Value.RawValue == String {
    NativeValue(
      get: { self.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback },
      set: { self.set($0.rawValue, forKey: key) })
  }
}
