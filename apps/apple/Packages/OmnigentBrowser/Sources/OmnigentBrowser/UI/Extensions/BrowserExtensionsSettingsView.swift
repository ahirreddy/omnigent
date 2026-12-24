#if os(macOS)
  internal import AppKit
  internal import Observation
  public import OmnigentPlatform
  internal import os

  extension BrowserSettingsSections {
    /// Installed extensions, installation, restart and agent access for the browser.
    public static func extensions(environment: BrowserEnvironment) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "settings.extensions", makeView: { BrowserExtensionsSettingsView() },
        update: { view, context in view.apply(environment, in: context) },
        height: { view, width in view.height(at: width) })
    }
  }

  /// Inspection errors and restarts don't necessarily modify the extension store.
  @Observable private final class ExtensionFeedback {
    var error: BrowserError?
    var restartCount = 0
  }

  final class BrowserExtensionsSettingsView: NativeLayoutView {
    private let empty = NativeLabel.browser(
      "No extensions. Add one unpacked or import it from Google Chrome.", secondary: true, lines: 0)
    private let installed = MacInstalledExtensions.Controls()
    private let load = NativeButton.bordered(
      "Load Unpacked…", id: "settings.extensions.loadUnpacked")
    private let importChrome = NativeButton.bordered(
      "Import from Google Chrome…", id: "settings.extensions.importChrome")
    private let restart = NativeButton.bordered(
      "Restart Browser", symbol: "arrow.clockwise", id: "settings.extensions.restart")
    private lazy var restartRow = BrowsingControlRow(control: restart)
    private let agentsToggle = NativeToggle(id: "settings.extensions.agents")
    private lazy var agents = BrowsingControlRow(control: agentsToggle)
    private let message = NativeLabel.browser("", lines: 0, style: .caption1)
    private let stack = NativeStack(.vertical, spacing: 16)
    private let feedback = ExtensionFeedback()
    private var environment: BrowserEnvironment?

    init() {
      super.init(frame: .zero)
      message.textColor = .systemRed
      message.isHidden = true
      agents.label(
        "Let agents use extensions",
        detail:
          "Off: agents driving a tab cannot open an extension's pages or reach its frames and "
          + "scripts. Extensions still run on the pages themselves, and never in agents' private tabs."
      )
      agentsToggle.onChange = { [weak self] enabled in
        self?.environment?.extensions?.agentsMayUseExtensions = enabled
        self?.environment?.provider.runningExtensionEngine?.setAgentsMayUseExtensions(enabled)
      }
      restartRow.label("Restart the browser to apply your changes.")
      let actions = NativeWrapRow(spacing: 8, views: [load, importChrome])
      for child in [empty, installed, actions, restartRow, agents, message] as [NativeView] {
        stack.append(child)
      }
      addSubview(stack)
    }

    func apply(_ browser: BrowserEnvironment, in context: NativeViewContext) {
      if environment !== browser { feedback.error = nil }
      environment = browser
      isHidden = browser.extensions == nil
      guard let store = browser.extensions else { return }
      userInterfaceLayoutDirection = context.isRightToLeft ? .rightToLeft : .leftToRight
      let hasExtensions = !store.extensions.isEmpty
      empty.isHidden = hasExtensions
      installed.isHidden = !hasExtensions
      if hasExtensions {
        let settings = MacInstalledExtensions(
          items: store.extensions,
          showDetails: { [weak self] in self?.details($0) },
          remove: { [weak self] in self?.confirmRemoval($0, store) },
          setEnabled: { store.setEnabled($0, $1) })
        installed.apply(settings, in: context)
      }
      load.onPress = { [weak self] in self?.loadUnpacked(store) }
      importChrome.onPress = { [weak self] in self?.showImport(store) }
      _ = feedback.restartCount
      restartRow.isHidden = !needsRestart(store)
      restart.onPress = { [weak self] in
        browser.provider.runningExtensionEngine?.restart(loadingExtensions: store.enabledFolders)
        self?.feedback.restartCount += 1
      }
      agentsToggle.isOn = store.agentsMayUseExtensions
      for control in [load, importChrome, restart, agentsToggle] as [NSControl] {
        control.isEnabled = context.isEnabled
      }
      for row in [restartRow, agents] { row.place(rtl: context.isRightToLeft) }
      let issue = feedback.error ?? store.lastError
      message.value = issue?.localizedDescription ?? ""
      message.isHidden = issue == nil
      invalidateMeasurement()
    }

    func height(at width: CGFloat) -> CGFloat {
      isHidden ? 0 : stack.contentSizeThatFits(width: width).height
    }

    private func needsRestart(_ store: BrowserExtensionStore) -> Bool {
      guard let engine = environment?.provider.runningExtensionEngine else { return false }
      return engine.loadedExtensionFolders.map(\.path) != store.enabledFolders.map(\.path)
    }

    private func loadUnpacked(_ store: BrowserExtensionStore) {
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.message = "Choose an extension's folder, the one with manifest.json."
      panel.prompt = "Select"
      panel.beginSheetModal(for: window) { [weak self] result in
        guard result == .OK, let url = panel.url else { return }
        self?.inspect(url, source: .unpacked, store)
      }
    }

    private func showImport(_ store: BrowserExtensionStore) {
      let panel = ChromeExtensionImportView { [weak self] picked in
        self?.inspect(picked.folder, source: .chrome(profile: picked.profile), store)
      }
      BrowserSheets.present(
        panel, from: self, width: 480, height: 420, initialFocus: panel.list.selectionTable)
    }

    private func inspect(
      _ folder: URL, source: BrowserExtensionSource, _ store: BrowserExtensionStore
    ) {
      do throws(BrowserError) {
        let candidate = try store.inspect(folder: folder, source: source)
        feedback.error = nil
        let panel = BrowserExtensionReviewView(
          manifest: candidate.manifest, id: candidate.id,
          source: sourceText(candidate.source, folder: candidate.folder)
        ) { [weak self] in self?.install(candidate, store) }
        BrowserSheets.present(panel, from: self, width: 440, height: panel.sheetHeight)
      } catch {
        feedback.error = error
      }
    }

    private func details(_ item: BrowserExtension) {
      guard let manifest = item.manifest else { return }
      let panel = BrowserExtensionReviewView(
        manifest: manifest, id: item.id,
        source: sourceText(item.record.source, folder: item.folder), confirm: nil)
      BrowserSheets.present(panel, from: self, width: 440, height: panel.sheetHeight)
    }

    private func install(_ candidate: BrowserExtensionCandidate, _ store: BrowserExtensionStore) {
      do throws(BrowserError) {
        try store.install(candidate)
        feedback.error = nil
      } catch {
        feedback.error = error
      }
    }

    private func confirmRemoval(_ item: BrowserExtension, _ store: BrowserExtensionStore) {
      let message: String =
        switch item.record.source {
        case .chrome: "The browser's copy is deleted. Google Chrome keeps its own."
        case .unpacked: "The folder stays where it is."
        }
      BrowserSheets.confirm(
        from: self, title: "Remove \(item.name)?", message: message, destructive: "Remove"
      ) { [weak self] in
        do throws(BrowserError) {
          try store.remove(item.id)
          self?.feedback.error = nil
        } catch {
          self?.feedback.error = error
        }
      }
    }

    private func sourceText(_ source: BrowserExtensionSource, folder: URL) -> String {
      switch source {
      case .unpacked: "Loaded unpacked from \(folder.path)"
      case .chrome(let profile): "Imported from Google Chrome (\(profile))"
      }
    }
  }

  enum BrowserExtensionIcon {
    static func image(at url: URL?) -> NSImage? { url.flatMap { NSImage(contentsOf: $0) } }
  }

  /// Review and installed details share the same permission descriptions.
  final class BrowserExtensionReviewView: BrowserSheetPanel {
    private let details = NativeStack(spacing: 12)
    private lazy var scroll = NativeScrollPane(content: details)
    var sheetHeight: CGFloat {
      let height = details.contentSizeThatFits(width: 400).height + heading.height(for: 400)
      return min(560, max(300, height + 110))
    }

    init(manifest: BrowserExtensionManifest, id: String, source: String, confirm: (() -> Void)?) {
      super.init(
        title: confirm == nil ? manifest.name : "Add “\(manifest.name)”?",
        action: confirm == nil ? "Done" : "Add Extension", cancelable: confirm != nil)
      addSubview(scroll)
      if !manifest.summary.isEmpty {
        details.append(NativeLabel.browser(manifest.summary, secondary: true, lines: 0))
      }
      let warnings = BrowserExtensionPermissions.warnings(for: manifest)
      if !warnings.isEmpty {
        details.append(NativeLabel.browser("It can:", style: .headline))
        let group = NativeStack(spacing: 4)
        for warning in warnings {
          let row = NativeStack(.horizontal, spacing: 6)
          row.append(
            NativeIcon(symbol: "exclamationmark.shield", tintColor: .primaryLabel), fixed: 18)
          row.append(NativeLabel.browser(warning, lines: 0), share: 1)
          group.append(row)
        }
        details.append(group)
      }
      let quiet = BrowserExtensionPermissions.quietPermissions(of: manifest)
      if !quiet.isEmpty { caption("It also uses: \(quiet.joined(separator:", "))") }
      caption(
        "Extensions run in every browser profile's tabs, including tabs agents drive, but "
          + "never in agents' private tabs.")
      caption("Version \(manifest.version) · ID \(id)\n\(source)", selectable: true)
      if let confirm {
        done.identify("settings.extensions.confirm")
        done.onPress = { [weak self] in
          self?.dismissSheet()
          confirm()
        }
      }
    }

    private func caption(_ text: String, selectable: Bool = false) {
      let label = NativeLabel.browser(text, secondary: true, lines: 0, style: .caption1)
      label.isSelectable = selectable
      details.append(label)
    }

    override func arrange(in rect: CGRect) { scroll.place(in: placeSheet(in: rect)) }
  }

  /// Read Chrome's inventory off the main thread. Nothing is installed until permission review.
  final class ChromeExtensionImportView: BrowserSheetPanel {
    private let problems = NativeLabel.browser("", secondary: true, style: .caption1)
    let list = BrowserRowList(rowHeight: 46)
    private let bodyStack = NativeStack(.vertical, spacing: 8)

    init(
      importer: ChromeExtensionImporter = ChromeExtensionImporter(),
      choose: @escaping (ChromeInstalledExtension) -> Void
    ) {
      super.init(title: "Import from Google Chrome", action: "Import…", cancelable: true)
      done.identify("settings.extensions.importChosen")
      done.isEnabled = false
      let empty = NativeLabel.browser(
        "No Chrome Extensions\nGoogle Chrome has no extensions installed in any profile.",
        secondary: true, lines: 0)
      empty.align(.center)
      list.emptyView = NativeStack.centered([empty])
      list.selectionTable.identify("settings.extensions.chromeList")
      bodyStack.append(
        NativeLabel.browser(
          "The extension is copied into Omnigent. Google Chrome's own copy is left alone.",
          secondary: true, lines: 0, style: .callout))
      bodyStack.append(list, share: 1)
      addSubview(bodyStack)
      addSubview(problems)
      Task { [weak self] in
        let listing = await Task.detached(priority: .userInitiated) {
          importer.installedExtensions()
        }.value
        self?.show(listing, choose: choose)
      }
    }

    private func show(
      _ listing: ChromeExtensionListing, choose: @escaping (ChromeInstalledExtension) -> Void
    ) {
      let items = listing.extensions
      if !listing.problems.isEmpty {
        problems.value = "\(listing.problems.count) could not be read."
        problems.setToolTip(listing.problems.joined(separator: "\n"))
      }
      list.selectionChanged = { [weak self] index in
        self?.done.isEnabled = items.indices.contains(index)
      }
      list.show(items, make: ChromeExtensionRow.init) { row, item in row.apply(item) }
      done.onPress = { [weak self] in
        guard let self else { return }
        let index = list.selectionTable.selectedRow
        guard items.indices.contains(index) else { return }
        BrowserSheets.dismiss(from: self) { choose(items[index]) }
      }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      bodyStack.place(in: placeSheet(in: rect, leading: problems))
    }
  }

  private final class ChromeExtensionRow: NativeLayoutView {
    private let icon = NativeIcon()
    private let name = NativeLabel.browser()
    private let detail = NativeLabel.browser(secondary: true, style: .caption1)
    private let row = NativeStack(.horizontal, spacing: 8)

    init() {
      super.init(frame: .zero)
      row.append(icon, fixed: 20)
      row.append(NativeStack(spacing: 2, views: [name, detail]), share: 1)
      addSubview(row)
    }

    func apply(_ item: ChromeInstalledExtension) {
      let url = item.manifest.iconPath.map { item.folder.appending(path: $0) }
      icon.image =
        BrowserExtensionIcon.image(at: url)
        ?? NativeImage.symbol("puzzlepiece.extension", pointSize: 16)
      name.value = item.manifest.name
      detail.value = "\(item.manifest.version) · \(item.profile)"
      row.requestLayout()
    }
  }

  /// Toolbar buttons share the same popup route as extension keyboard commands.
  final class BrowserExtensionButtons: NativeLayoutView, NSPopoverDelegate {
    private let model: BrowserTabModel
    private let environment: BrowserEnvironment
    private let installed = NativeObservation()
    private let requests = NativeObservation()
    private let row = NativeStack(.horizontal, insets: ContentInsets(horizontal: 0, vertical: 4), alignment: .fill)
    private var buttons: [NativeButton] = []
    private var items: [BrowserExtension] = []
    private var popover: NSPopover?
    private var presented: String?

    init(model: BrowserTabModel, environment: BrowserEnvironment) {
      self.model = model
      self.environment = environment
      super.init(frame: .zero)
      addSubview(row)
      installed.bind { model.toolbarExtensions } update: { [weak self] in self?.render($0) }
      attachmentDidChange = { [weak self] mounted in self?.attach(mounted) }
    }

    private func attach(_ mounted: Bool) {
      guard mounted else {
        requests.cancel()
        close()
        return
      }
      let current = model.extensionPopupRequest
      requests.bind { [model] in
        model.extensionPopupRequest
      } update: { [weak self] request in
        guard let request, request != current else { return }
        self?.show(request.extensionID)
      }
    }

    private func render(_ next: [BrowserExtension]) {
      close()
      row.reset()
      items = next
      buttons = next.map { item in
        let button = NativeButton.plain(
          item.manifest?.actionTitle ?? item.name, symbol: "puzzlepiece.extension",
          id: "browser.extension.\(item.id)")
        if let image = BrowserExtensionIcon.image(at: item.iconURL) {
          image.size = CGSize(width: 16, height: 16)
          button.image = image
        }
        button.onPress = { [weak self] in
          guard let self else { return }
          if presented == item.id { close() } else { show(item.id) }
        }
        row.append(button, share: 1)
        return button
      }
      isHidden = items.isEmpty
      invalidateMeasurement()
    }

    private func show(_ id: String) {
      guard isAttachedToWindow, presented != id,
        let index = items.firstIndex(where: { $0.id == id })
      else { return }
      close()
      let button = buttons[index]
      let popup = BrowserExtensionPopup(item: items[index], model: model, environment: environment)
      let popover = NSPopover()
      popover.contentViewController = popup
      popover.behavior = .transient
      popover.delegate = self
      self.popover = popover
      presented = id
      popup.close = { [weak popover] in popover?.close() }
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) { close() }

    private func close() {
      guard let popover else { return }
      self.popover = nil
      presented = nil
      popover.delegate = nil
      (popover.contentViewController as? BrowserExtensionPopup)?.finish()
      popover.close()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: CGFloat(buttons.count) * 26, height: 30)
    }
  }

  /// The extension page lives only for the popover's lifetime.
  final class BrowserExtensionPopup: NSViewController {
    private let item: BrowserExtension
    private let model: BrowserTabModel
    private let environment: BrowserEnvironment
    private let observation = NativeObservation()
    private var tab: (any BrowserTab)?
    private var measurement: Task<Void, Never>?
    var close: (() -> Void)?

    static let minimum = CGSize(width: 25, height: 25)
    static let maximum = CGSize(width: 800, height: 600)

    init(item: BrowserExtension, model: BrowserTabModel, environment: BrowserEnvironment) {
      self.item = item
      self.model = model
      self.environment = environment
      super.init(nibName: nil, bundle: nil)
      preferredContentSize = CGSize(width: 320, height: 200)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let panel = NativeLayoutView(frame: CGRect(origin: .zero, size: preferredContentSize))
      panel.identify("browser.extensionPopup")
      view = panel
      guard let url = item.popupURL else { return }
      do throws(BrowserError) {
        let engine = try environment.provider.engine(for: .chromium)
        let popup = try engine.makeTab(profile: model.browserProfile, initialURL: url)
        popup.delegate = environment.presenter
        tab = popup
        panel.addSubview(BrowserPageContainer(page: popup.platformView))
        observation.observe { [weak self] in
          guard let self else { return }
          if popup.state.isClosed {
            close?()
            return
          }
          if measurement == nil && !popup.state.isLoading && popup.state.url != nil {
            measurement = Task { [weak self] in await self?.fit(popup) }
          }
        }
      } catch {
        let label = NativeLabel.browser(error.localizedDescription, secondary: true, lines: 0)
        label.align(.center)
        panel.addSubview(label)
      }
    }

    func finish() {
      observation.cancel()
      measurement?.cancel()
      measurement = nil
      if let tab, !tab.state.isClosed { tab.close() }
      tab = nil
    }

    /// A second measurement accounts for the page reflowing at its new width.
    private func fit(_ popup: any BrowserTab) async {
      for _ in 0..<2 {
        do throws(BrowserError) {
          guard !Task.isCancelled else { return }
          let value = try await popup.evaluateJavaScript(Self.measure)
          guard !Task.isCancelled, case .array(let sides) = value, sides.count == 2,
            case .number(let width) = sides[0], case .number(let height) = sides[1],
            width.isFinite, height.isFinite
          else { return }
          preferredContentSize = CGSize(
            width: min(max(width, Self.minimum.width), Self.maximum.width),
            height: min(max(height, Self.minimum.height), Self.maximum.height))
        } catch {
          Logger.tabs.error(
            "Sizing \(self.item.name, privacy: .public)'s popup failed: \(error.localizedDescription, privacy: .public)"
          )
          return
        }
      }
    }

    /// The content's shrink-to-fit width and its height at that width, in CSS pixels.
    static let measure = """
      (() => {
        const root = document.documentElement;
        const width = root.style.width;
        root.style.width = 'max-content';
        const size = [Math.ceil(root.getBoundingClientRect().width), Math.ceil(root.scrollHeight)];
        root.style.width = width;
        return size;
      })()
      """
  }

  final class MacExtensionEntry: NativeLayoutView {
    private var item: BrowserExtension?
    weak var owner: MacInstalledExtensions.Controls?
    private let icon = NativeIcon()
    private let labels = NativeLabel("", lines: 0)
    private let more = NativeMenuButton()
    private let toggle = NativeToggle()
    private let row = NativeStack(.horizontal, spacing: 10, alignment: .center)
    private var locale = Locale.current
    private var detailsTitle = ""
    private var removeTitle = ""

    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .group, isElement: true)
      more.show("More", symbol: "ellipsis.circle", iconOnly: true)
      more.items = { [weak self] in
        guard let self, let item else { return [] }
        return [
          NativeMenuItem(title: detailsTitle, isEnabled: item.manifest != nil) { [weak self] in
            self?.owner?.settings?.showDetails(item)
          },
          NativeMenuItem(title: removeTitle, isDestructive: true) { [weak self] in
            self?.owner?.settings?.remove(item)
          },
        ]
      }
      toggle.onChange = { [weak self] enabled in
        if let item = self?.item { self?.owner?.settings?.setEnabled(item.id, enabled) }
      }
      row.append(icon, fixed: 24)
      row.append(labels, share: 1)
      row.append(more)
      row.append(toggle)
      addSubview(row)
      setAccessibilityChildren([labels, more, toggle])
    }

    func apply(_ value: BrowserExtension, in environment: NativeViewContext) {
      let rtl = environment.isRightToLeft
      if item?.iconURL != value.iconURL || item?.manifest?.version != value.manifest?.version
        || item == nil
      {
        icon.image =
          BrowserExtensionIcon.image(at: value.iconURL)
          ?? NativeImage.symbol("puzzlepiece.extension", pointSize: 16)
      }
      if item?.name != value.name || item?.manifest?.version != value.manifest?.version
        || item?.record.source != value.record.source || item?.problem != value.problem
        || (labels.alignment == .right) != rtl
      {
        configureLabel(value, rtl: rtl)
      }
      if item?.id != value.id {
        let prefix = "settings.extensions." + value.id
        identify(prefix)
        more.identify(prefix + ".more")
        more.cell?.setAccessibilityIdentifier(prefix + ".more")
        toggle.identify(prefix + ".enabled")
        toggle.cell?.setAccessibilityIdentifier(prefix + ".enabled")
      }
      if item?.name != value.name || locale != environment.locale {
        locale = environment.locale
        let title = String(localized: "More", locale: locale)
        more.show(title, symbol: "ellipsis.circle", iconOnly: true)
        more.configureAccessibility(help: value.name)
        toggle.configureAccessibility(
          label: String(localized: "Enabled", locale: locale), help: value.name)
        detailsTitle = String(localized: "Details…", locale: locale)
        removeTitle = String(localized: "Remove…", locale: locale)
      }
      item = value
      userInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      toggle.isEnabled = environment.isEnabled && (value.manifest != nil)
      toggle.isOn = value.record.enabled
      more.isEnabled = environment.isEnabled
    }

    private func configureLabel(_ value: BrowserExtension, rtl: Bool) {
      let text = NSMutableAttributedString(
        string: value.name,
        attributes: [
          .font: NativeFont.preferredFont(forTextStyle: .body),
          .foregroundColor: NativeColor.primaryLabel,
        ])
      let caption = NativeFont.preferredFont(forTextStyle: .caption1)
      text.append(
        NSAttributedString(
          string: "\n" + Self.subtitle(value),
          attributes: [.font: caption, .foregroundColor: NativeColor.secondaryLabel]))
      if let problem = value.problem {
        text.append(
          NSAttributedString(
            string: "\n" + problem,
            attributes: [.font: caption, .foregroundColor: NativeColor.systemRed]))
      }
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rtl ? .right : .left
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.paragraphSpacing = 2
      text.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      labels.attributedText = text
      labels.align(paragraph.alignment)
      invalidateMeasurement()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let measured = row.contentSizeThatFits(width: limit.width)
      return CGSize(width: limit.width ?? measured.width, height: max(24, measured.height))
    }

    private static func subtitle(_ item: BrowserExtension) -> String {
      let version = item.manifest.map { "Version \($0.version)" } ?? "Unavailable"
      switch item.record.source {
      case .unpacked: return "\(version) · Unpacked"
      case .chrome(let profile): return "\(version) · From Google Chrome (\(profile))"
      }
    }
  }

  struct MacInstalledExtensions {
    let items: [BrowserExtension]
    let showDetails: (BrowserExtension) -> Void
    let remove: (BrowserExtension) -> Void
    let setEnabled: (String, Bool) -> Void

    final class Controls: NativeLayoutView {
      private(set) var settings: MacInstalledExtensions?
      private var locale: Locale?
      private var direction = false
      private var enabled = true
      private var entries: [String: MacExtensionEntry] = [:]
      private let stack = NativeStack(.vertical, spacing: 10)

      init() {
        super.init(frame: .zero)
        addSubview(stack)
      }

      func apply(_ model: MacInstalledExtensions, in environment: NativeViewContext) {
        let previous = settings
        settings = model
        guard
          previous?.items != model.items || locale != environment.locale
            || direction != environment.isRightToLeft || enabled != environment.isEnabled
        else { return }
        locale = environment.locale
        direction = environment.isRightToLeft
        enabled = environment.isEnabled
        var retained: [String: MacExtensionEntry] = [:]
        let ordered = model.items.map { item -> MacExtensionEntry in
          let row = entries.removeValue(forKey: item.id) ?? makeEntry()
          row.apply(item, in: environment)
          retained[item.id] = row
          return row
        }
        entries = retained
        stack.reset()
        for (index, row) in ordered.enumerated() {
          if index > 0 { stack.append(NativeRule(.horizontal)) }
          stack.append(row)
        }
        setAccessibilityChildren(ordered)
        invalidateMeasurement()
      }

      private func makeEntry() -> MacExtensionEntry {
        let row = MacExtensionEntry()
        row.owner = self
        return row
      }

      override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
        stack.contentSizeThatFits(width: limit.width, height: limit.height)
      }
    }
  }
#endif
