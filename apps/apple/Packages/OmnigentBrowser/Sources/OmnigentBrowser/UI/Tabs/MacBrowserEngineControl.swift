#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  final class MacBrowserEngineControl: BrowsingControlRow {
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var choices: [BrowserEngineKind] = []
    private var selection: Binding<BrowserEngineKind>?
    private var localizedLabel: String?
    private var fill: NSColor?
    private var rightToLeft = false
    private lazy var search = AppKitSettingsRow("settings.browserEngine", row: self, control: popup)

    static func content(selection: Binding<BrowserEngineKind>, engines: [BrowserEngineKind])
      -> AppKitSettingsContent
    {
      AppKitSettingsContent(
        reuseID: "settings.browserEngine",
        makeView: { MacBrowserEngineControl() },
        update: { view, environment in view.apply(selection, engines: engines, in: environment) },
        height: { view, width in view.height(at: width) })
    }

    init() {
      super.init(control: popup)
      popup.target = self
      popup.action = #selector(changed)
      popup.setAccessibilityIdentifier("settings.browserEngine")
      popup.cell?.setAccessibilityIdentifier("settings.browserEngine")
    }

    required init?(coder: NSCoder) { nil }

    private func apply(
      _ next: Binding<BrowserEngineKind>, engines: [BrowserEngineKind],
      in environment: EnvironmentValues
    ) {
      selection = next
      let title = String(localized: "Browser engine", locale: environment.locale)
      if title != localizedLabel {
        localizedLabel = title
        label(title)
      }
      if choices != engines {
        choices = engines
        popup.removeAllItems()
        popup.addItems(withTitles: choices.map(\.displayName))
      }
      let index = choices.firstIndex(of: next.wrappedValue) ?? -1
      if popup.indexOfSelectedItem != index { popup.selectItem(at: index) }
      popup.isEnabled = environment.isEnabled
      rightToLeft = environment.layoutDirection == .rightToLeft
      needsLayout = true
      let highlight = search.update(in: environment)
      if highlight != fill {
        fill = highlight
        needsDisplay = true
      }
    }

    override func layout() {
      super.layout()
      place(rtl: rightToLeft)
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      super.draw(dirtyRect)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      search.revealIfMounted()
    }

    @objc private func changed() {
      let index = popup.indexOfSelectedItem
      guard choices.indices.contains(index) else { return }
      selection?.wrappedValue = choices[index]
    }
  }
#endif
