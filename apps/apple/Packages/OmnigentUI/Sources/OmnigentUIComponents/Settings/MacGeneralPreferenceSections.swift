import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  /// General preferences shared with the phone and tablet forms.
  public struct MacGeneralPreferenceSections: SettingsContent {
    /// Uses the shared general preference groups.
    public init() {}

    /// Builds the general settings switches in the supplied context.
    public func makeView(in context: NativeViewContext = .init()) -> NativeView {
      SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: context)
    }

    /// Provides a reusable, width-aware settings pane for the Mac window.
    public var content: NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "settings.general.preferences",
        makeView: { SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: .init()) },
        update: { view, environment in view.apply(environment) },
        height: { view, width in view.contentSizeThatFits(width: width).height })
    }
  }
#endif

/// Keeps each switch mounted when the shared defaults or search highlight change.
final class SwitchGroupsView: NativeSlot {
  private let kinds: [SettingsSwitchGroup.Kind]
  private let monitor = SettingsDefaultsMonitor()
  private var context: NativeViewContext
  private var controls: [SettingsSwitchView] = []

  init(_ kinds: [SettingsSwitchGroup.Kind], in context: NativeViewContext) {
    self.kinds = kinds
    self.context = context
    super.init(frame: .zero)
    let column = NativeStack(spacing: Theme.Spacing.extraLarge)
    for kind in kinds {
      let group = kind.group(context.settingsDefaults)
      let views = group.rows.map { $0.makeView(in: context) }
      controls += views
      var title = group.title
      title.locale = context.locale
      column.append(settingsGroup(String(localized: title), in: context, rows: views))
    }
    content = column
    apply(context)
  }

  func apply(_ context: NativeViewContext) {
    self.context = context
    monitor.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }

  private func refresh() {
    let rows = kinds.flatMap { $0.group(context.settingsDefaults).rows }
    for (row, control) in zip(rows, controls) { control.apply(row, in: context) }
    invalidateMeasurement()
  }
}
