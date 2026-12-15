import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The schedule's Timezone row (the web's timezone combobox): UTC and this device's zone first,
/// then every zone by region, as submenus.
struct AutomationTimeZonePicker {
  @NativeValue var timezone: String

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { timezone },
      render: { value in
        let button = contentMenu(
          Self.label(value), symbol: "chevron.up.chevron.down", iconOnly: false, in: context
        ) {
          entries()
        }
        return ContentPair(
          contentLabel("Timezone", font: context.font(.body)), button.named("automation-timezone"))
      })
  }

  private func entries() -> [TabMenuEntry] {
    let top = Self.leading(current: TimeZone.current.identifier)
    var items = top.map { choice($0, title: Self.label($0)) }
    items.append(.divider)
    for region in Self.regions(TimeZone.knownTimeZoneIdentifiers) {
      let options = region.zones.map { zone in
        choice(zone, title: Self.label(String(zone.dropFirst(region.name.count + 1))))
      }
      items.append(.submenu(region.name, options))
    }
    return items
  }

  private func choice(_ zone: String, title: String) -> TabMenuEntry {
    .action(.init(title: title, symbol: zone == timezone ? "checkmark" : nil) { timezone = zone })
  }

  /// A zone as the web shows it: "America/New York".
  static func label(_ zone: String) -> String {
    zone.replacingOccurrences(of: "_", with: " ")
  }

  /// UTC, then this device's zone when it is another.
  static func leading(current: String) -> [String] {
    current == "UTC" || current.isEmpty ? ["UTC"] : ["UTC", current]
  }

  /// The zones grouped by their region ("Africa", "America"), each sorted; zones without a
  /// region ("UTC") are left to the top of the menu.
  static func regions(_ zones: [String]) -> [(name: String, zones: [String])] {
    let grouped = Dictionary(grouping: zones.filter { $0.contains("/") }) {
      String($0.prefix { $0 != "/" })
    }
    return grouped.keys.sorted().map { (name: $0, zones: (grouped[$0] ?? []).sorted()) }
  }
}
