import AppKit
import OmnigentPlatform
import SwiftUI

/// The destination of a newly opened Mac window.
struct DefaultServerSetting: NSViewRepresentable {
  @Binding var selection: URL?
  let managed: [ManagedServer]
  let recents: [URL]
  let error: ManagedPreferencesError?

  var formContent: AppKitSettingsContent {
    AppKitSettingsContent(
      reuseID: "settings.default-server",
      makeView: { Row() },
      update: { view, environment in view.apply(self, environment: environment) },
      height: { view, _ in view.fittingSize.height })
  }

  func makeNSView(context: Context) -> Row { Row() }

  func updateNSView(_ view: Row, context: Context) {
    view.apply(self, environment: context.environment)
  }

  final class Row: NSStackView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var model: DefaultServerSetting?
    private var locale = Locale.current
    private var needsMenu = true
    private var selectedURL: URL?

    init() {
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 4
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      popup.lineBreakMode = .byTruncatingMiddle
      popup.setAccessibilityIdentifier("settings.default-server")
      let controls = NSStackView(views: [label, popup])
      controls.alignment = .centerY
      controls.spacing = 12
      addArrangedSubview(controls)
      problem.textColor = .secondaryLabelColor
      problem.font = .preferredFont(forTextStyle: .callout)
      addArrangedSubview(problem)
      for view in [controls, problem] {
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: popup)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ next: DefaultServerSetting, environment: EnvironmentValues) {
      let localeChanged = locale != environment.locale
      locale = environment.locale
      let labelText = String(localized: "New windows open on", locale: locale)
      if label.stringValue != labelText {
        label.stringValue = labelText
        popup.setAccessibilityLabel(labelText)
      }
      popup.isEnabled = environment.isEnabled
      let newProblem =
        next.error.map {
          String(
            localized: "Your organization's server list was ignored: \($0.localizedSummary)",
            locale: locale)
        } ?? ""
      if problem.stringValue != newProblem { problem.stringValue = newProblem }
      problem.isHidden = newProblem.isEmpty
      let changed =
        model == nil || localeChanged || model?.managed != next.managed
        || model?.recents != next.recents || selectedURL != next.selection
      model = next
      guard changed else { return }
      selectedURL = next.selection
      needsMenu = true
      if let menu = popup.menu {
        menu.removeAllItems()
        let item = option(next.selection, title: closedTitle(next))
        menu.addItem(item)
        popup.select(item)
      }
    }

    private var pickerTitle: String { String(localized: "Server picker", locale: locale) }

    private func closedTitle(_ model: DefaultServerSetting) -> String {
      guard let url = model.selection else { return pickerTitle }
      if let server = model.managed.first(where: { $0.url == url }) { return server.displayName }
      if model.recents.contains(url),
        !ManagedPreferences.excludingManaged([url], managed: model.managed).isEmpty
      {
        return recentTitle(url)
      }
      return url.absoluteString
    }

    private func recentTitle(_ url: URL) -> String {
      url.host(percentEncoded: false) ?? url.absoluteString
    }

    @objc private func prepareMenu() {
      guard needsMenu, let model else { return }
      needsMenu = false
      let menu = NSMenu()
      menu.addItem(option(nil, title: pickerTitle))
      if !model.managed.isEmpty {
        menu.addItem(
          .sectionHeader(title: String(localized: "Provided by your organization", locale: locale)))
        for server in model.managed { menu.addItem(option(server.url, title: server.displayName)) }
      }
      let recents = ManagedPreferences.excludingManaged(model.recents, managed: model.managed)
      if !recents.isEmpty {
        menu.addItem(.sectionHeader(title: String(localized: "Recent", locale: locale)))
        for url in recents { menu.addItem(option(url, title: recentTitle(url))) }
      }
      if let current = model.selection {
        let match = menu.items.first { ($0.representedObject as? URL) == current }
        let selected = match ?? option(current, title: current.absoluteString)
        if match == nil { menu.addItem(selected) }
        popup.menu = menu
        popup.select(selected)
      } else {
        popup.menu = menu
        popup.selectItem(at: 0)
      }
    }

    private func option(_ url: URL?, title: String) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      return item
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard popup.isEnabled, let menu = popup.menu, menu.index(of: sender) >= 0 else { return }
      model?.selection = sender.representedObject as? URL
    }
  }
}
