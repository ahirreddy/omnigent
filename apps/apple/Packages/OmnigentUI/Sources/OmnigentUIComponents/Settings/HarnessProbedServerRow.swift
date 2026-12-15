import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only opening a server starts a probe. A refreshed result keeps the disclosure open.
struct HarnessProbedServerRow: SettingsContent {
  let server: HarnessCatalogState.Server
  let probe: @MainActor (String) -> Void
  var expanded: NativeValue<Bool> = .local(false)

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 8)
    line.append(contentIcon("server.rack"))
    let title = server.title + (server.status?.toolCount.map { " · \($0)" } ?? "")
    line.append(context.settingsCaption(title, detail: server.detail), share: 1)
    if let status = server.status {
      let color: NativeColor =
        switch status.tone {
        case .connected: .systemGreen
        case .attention: .systemOrange
        case .failed: .systemRed
        }
      let badge = NativeStack(
        .horizontal, spacing: 4,
        views: [
          contentIcon("circle.fill", size: 8, color: color), context.formDetail(status.label),
        ])
      badge.identify("harness-mcp-status")
      line.append(badge)
    }
    line.append(
      ObservedContent(
        reading: { expanded.value },
        render: { visible in
          contentIcon(visible ? "chevron.down" : "chevron.forward", size: 12)
        }))
    let toggle = PressableContent(line, label: title, in: context) {
      expanded.value.toggle()
      if expanded.value { probe(server.id) }
    }
    toggle.button.identify("harness-mcp-\(server.id)")
    let body = ObservedContent(
      reading: { expanded.value },
      render: { [weak button = toggle.button] visible in
        #if os(macOS)
          button?.setAccessibilityValue(visible ? "Expanded" : "Collapsed")
        #else
          button?.accessibilityValue = visible ? "Expanded" : "Collapsed"
        #endif
        return visible ? tools(in: context) : nil
      })
    return NativeStack(spacing: 6, views: [toggle, body])
  }

  private func tools(in context: NativeViewContext) -> NativeView {
    switch server.probe {
    case nil, .loading: return LoadingCaptionView(title: "Loading tools…")
    case .notice(let text): return context.formDetail(text)
    case .tools(let tools, let truncated):
      let list = NativeStack(spacing: 6, insets: ContentInsets(leading: 18))
      if tools.isEmpty { list.append(context.formDetail("No tools reported.")) }
      if truncated { list.append(context.formDetail("Showing the first 500 tools.")) }
      let font = NativeFont.monospacedSystemFont(
        ofSize: context.font(.caption1).pointSize, weight: .regular)
      for tool in tools {
        if let description = tool.description {
          list.append(
            contentDisclosure(tool.name, expanded: .local(false), in: context) {
              contentLabel(
                description, font: context.font(.caption1), color: .secondaryText, selectable: true)
            })
        } else {
          list.append(contentLabel(tool.name, font: font))
        }
      }
      return list
    }
  }
}

/// A managed server's switch remains visible but cannot be changed.
final class HarnessMcpSwitchView: NativeSlot {
  private let control = SettingsToggle(frame: .zero)
  private let change: @MainActor (Bool) -> Void

  init(
    server: HarnessCatalogState.Server, current: HarnessMcpSwitch,
    toggle: (@MainActor (String, Bool) -> Void)?, in context: NativeViewContext
  ) {
    change = { toggle?(server.id, $0) }
    super.init(frame: .zero)
    content = control
    control.identify("harness-mcp-switch-\(server.id)")
    control.describeContent("Enable \(server.title)")
    control.explain(current.isLocked ? "Managed by your organization" : "Omnigent sessions only")
    control.isEnabled = context.isEnabled && !current.isLocked && !current.isSaving && toggle != nil
    #if os(macOS)
      control.controlSize = .small
      control.state = current.isOn ? .on : .off
      control.target = self
      control.action = #selector(changed)
    #else
      control.isOn = current.isOn
      control.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  @objc private func changed() {
    guard control.isEnabled else { return }
    #if os(macOS)
      change(control.state == .on)
    #else
      change(control.isOn)
    #endif
  }
}
