#if os(iOS)
  import OmnigentPlatform
  public import UIKit

  /// Native iPhone and iPad settings for the engines and profiles available in this edition.
  public final class BrowserSettingsController: UITableViewController {
    private let browser: BrowserEnvironment
    private let observation = NativeObservation()
    private let engine = UITableViewCell()
    private let search = UITableViewCell()
    private let custom = UITableViewCell()
    private let bookmarks = UITableViewCell()
    private let agents = UITableViewCell()
    private let advanced = UITableViewCell()
    private let profiles = UITableViewCell()
    private let template = BrowserTextField(
      "Search URL with %s", identifier: "settings.browser.searchTemplate")
    private var sections: [[UITableViewCell]] = []

    /// Edits a browser environment's persisted choices.
    public init(environment: BrowserEnvironment) {
      browser = environment
      super.init(style: .insetGrouped)
      title = "Browser"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Installs the switches once, so external changes keep text input and selection intact.
    public override func viewDidLoad() {
      super.viewDidLoad()
      tableView.keyboardDismissMode = .onDrag
      setSwitch(
        bookmarks, title: "Show bookmarks bar", setting: \.showsBookmarksBar, id: "bookmarksBar")
      setSwitch(
        agents, title: "Let agents use this browser", setting: \.agentDevTools,
        id: "agentDevTools", detail: String(localized: BrowserSettingsSections.agentDetail))
      setSwitch(
        advanced, title: "Advanced browser tools for agents", setting: \.advancedAgentTools,
        id: "advancedAgentTools", detail: String(localized: BrowserSettingsSections.advancedHelp))
      template.keyboardType = .URL
      template.autocorrectionType = .no
      template.autocapitalizationType = .none
      template.frame.size = CGSize(width: 166, height: 38)
      template.edit = { [weak browser] in browser?.settings.customSearchTemplate = $0 }
      custom.accessoryView = template
      profiles.accessoryType = .disclosureIndicator
      observation.observe { [weak self] in self?.updateSettings() }
    }

    private func updateSettings() {
      let preferences = browser.preferences
      let settings = browser.settings
      setMenu(
        engine, title: "Browser engine",
        items: browser.provider.offeredEngines.map { ($0.displayName, $0) },
        selected: preferences.engine
      ) { preferences.engine = $0 }
      var engines = BrowserSearchEngine.builtIn.map { ($0.name, $0.id) }
      engines.append(("Custom", "custom"))
      setMenu(
        search, title: "Search engine",
        items: engines, selected: settings.searchEngineID
      ) { settings.searchEngineID = $0 }
      let editing = settings.searchEngineID == "custom"
      if editing {
        template.value = settings.customSearchTemplate
        var label = custom.defaultContentConfiguration()
        label.text = "Search URL"
        if !BrowserSearchEngine.isValidTemplate(template.value) {
          label.secondaryText = String(localized: BrowserSettingsSections.invalidTemplate)
        }
        custom.contentConfiguration = label
      }
      (bookmarks.accessoryView as? UISwitch)?.isOn = settings.showsBookmarksBar
      (agents.accessoryView as? UISwitch)?.isOn = settings.agentDevTools
      (advanced.accessoryView as? UISwitch)?.isOn = settings.advancedAgentTools
      var profile = profiles.defaultContentConfiguration()
      profile.text = "Manage Profiles…"
      profile.secondaryText = browser.profiles.defaultProfile.name
      profile.image = BrowserProfileAvatar.image(for: browser.profiles.defaultProfile, size: 24)
      profiles.contentConfiguration = profile
      let next = [
        [engine], [search] + (editing ? [custom] : []) + [bookmarks, agents, advanced, profiles],
      ]
      if sections != next {
        sections = next
        tableView.reloadData()
      } else {
        tableView.performBatchUpdates(nil)
      }
    }

    private func setMenu<Value: Equatable>(
      _ cell: UITableViewCell, title: String, items: [(String, Value)],
      selected: Value, apply: @escaping (Value) -> Void
    ) {
      var label = cell.defaultContentConfiguration()
      label.text = title
      if cell === engine,
        case .unavailable(let error) = browser.provider.availability(of: browser.preferences.engine)
      {
        label.secondaryText = error.localizedDescription
        label.secondaryTextProperties.color = .systemRed
      }
      cell.contentConfiguration = label
      cell.selectionStyle = .none
      let button = (cell.accessoryView as? UIButton) ?? UIButton(configuration: .plain())
      button.configuration?.title = items.first { $0.1 == selected }?.0
      button.accessibilityIdentifier =
        cell === engine ? "settings.browserEngine" : "settings.browser.searchEngine"
      button.accessibilityLabel = title
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(
        children: items.map { name, value in
          UIAction(title: name, state: value == selected ? .on : .off) { _ in apply(value) }
        })
      button.sizeToFit()
      cell.accessoryView = button
    }

    private func setSwitch(
      _ cell: UITableViewCell, title: String,
      setting: ReferenceWritableKeyPath<BrowserSettings, Bool>, id: String, detail: String? = nil
    ) {
      var label = cell.defaultContentConfiguration()
      label.text = title
      label.secondaryText = detail
      cell.contentConfiguration = label
      cell.selectionStyle = .none
      let toggle = UISwitch()
      toggle.accessibilityIdentifier = "settings.browser.\(id)"
      toggle.accessibilityLabel = title
      toggle.accessibilityHint = detail
      toggle.addAction(
        UIAction { [weak toggle, weak browser] _ in
          if let toggle { browser?.settings[keyPath: setting] = toggle.isOn }
        }, for: .valueChanged)
      cell.accessoryView = toggle
    }

    /// Engine selection and browsing preferences.
    public override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    /// Includes the custom URL field only for a custom engine.
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int)
      -> Int
    {
      sections[section].count
    }

    /// Returns retained cells so external preference changes keep the editor.
    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      sections[indexPath.section][indexPath.row]
    }

    /// Labels the browser and browsing groups.
    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      section == 0 ? "Browser" : "Browsing"
    }

    /// Explains the engine default.
    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    {
      section == 0 ? BrowserSettingsSections.engineFooter(preferences: browser.preferences) : nil
    }

    /// Opens the same profile manager used by a browser tab.
    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: true)
      guard sections[indexPath.section][indexPath.row] === profiles else { return }
      BrowserSheets.present(
        BrowserProfileManagerView(environment: browser), from: view, width: 520, height: 420)
    }
  }
#endif
