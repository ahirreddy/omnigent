#if os(macOS)
  internal import AppKit
  internal import Observation
  public import OmnigentPlatform
  internal import os
  extension BrowserSettingsSections {
    /// Installed extensions, installation, restart and agent access for the browser.
    public static func extensions(environment: BrowserEnvironment) -> NativeSettingsContent {
      NativeSettingsContent(reuseID: "settings.extensions", makeView: { BrowserExtensionsSettingsView() }, update: { $0.apply(environment, in: $1) }, height: { $0.height(at: $1) })
    }
  }
  @Observable private final class ExtensionFeedback {
    var error: BrowserError?
    var restartCount = 0
  }
  final class BrowserExtensionsSettingsView: NativeLayoutView {
    private let empty = NativeLabel.browser("No extensions. Add one unpacked or import it from Google Chrome.", secondary: true, lines: 0), installed = InstalledExtensionsList(), load = NativeButton.bordered("Load Unpacked…", id: "settings.extensions.loadUnpacked"), importChrome = NativeButton.bordered("Import from Google Chrome…", id: "settings.extensions.importChrome"), restart = NativeButton.bordered("Restart Browser", symbol: "arrow.clockwise", id: "settings.extensions.restart"), agentsToggle = NativeToggle(id: "settings.extensions.agents"), message = NativeLabel.browser("", lines: 0, style: .caption1), stack = NativeStack(.vertical, spacing: 16), feedback = ExtensionFeedback()
    private lazy var restartRow = BrowsingControlRow(control: restart)
    private lazy var agents = BrowsingControlRow(control: agentsToggle)
    private var environment: BrowserEnvironment?
    init() {
      super.init(frame: .zero)
      (message.textColor, message.isHidden) = (.systemRed, true)
      agents.label("Let agents use extensions", detail: "Off: agents driving a tab cannot open an extension's pages or reach its frames and scripts. Extensions still run on the pages themselves, and never in agents' private tabs.")
      agentsToggle.onChange = { [weak self] enabled in
        self?.environment?.extensions?.agentsMayUseExtensions = enabled
        self?.environment?.provider.runningExtensionEngine?.setAgentsMayUseExtensions(enabled)
      }
      restartRow.label("Restart the browser to apply your changes.")
      stack.setViews([empty, installed, NativeWrapRow(spacing: 8, views: [load, importChrome]), restartRow, agents, message])
      addSubview(stack)
    }
    func apply(_ browser: BrowserEnvironment, in context: NativeViewContext) {
      if environment !== browser { feedback.error = nil }
      (environment, isHidden) = (browser, browser.extensions == nil)
      guard let store = browser.extensions else { return }
      applyLayoutDirection(context.layoutDirection)
      let hasExtensions = !store.extensions.isEmpty
      (empty.isHidden, installed.isHidden) = (hasExtensions, !hasExtensions)
      if hasExtensions { installed.apply(items: store.extensions, in: context, showDetails: { [weak self] in self?.details($0) }, remove: { [weak self] in self?.confirmRemoval($0, store) }, setEnabled: { store.setEnabled($0, $1) }) }
      load.onPress = { [weak self] in self?.loadUnpacked(store) }
      importChrome.onPress = { [weak self] in self?.showImport(store) }
      _ = feedback.restartCount
      restartRow.isHidden = environment?.provider.runningExtensionEngine.map { $0.loadedExtensionFolders.map(\.path) != store.enabledFolders.map(\.path) } != true
      restart.onPress = { [weak self] in
        browser.provider.runningExtensionEngine?.restart(loadingExtensions: store.enabledFolders)
        self?.feedback.restartCount += 1
      }
      agentsToggle.isOn = store.agentsMayUseExtensions
      ([load, importChrome, restart, agentsToggle] as [NSControl]).forEach { $0.isEnabled = context.isEnabled }
      [restartRow, agents].forEach { $0.place(rtl: context.isRightToLeft) }
      let issue = feedback.error ?? store.lastError
      (message.value, message.isHidden) = (issue?.localizedDescription ?? "", issue == nil)
      invalidateMeasurement()
    }
    func height(at width: CGFloat) -> CGFloat { isHidden ? 0 : stack.contentSizeThatFits(width: width).height }
    private func loadUnpacked(_ store: BrowserExtensionStore) {
      guard let window else { return }
      let panel = NSOpenPanel()
      (panel.canChooseDirectories, panel.canChooseFiles, panel.prompt, panel.message) = (true, false, "Select", "Choose an extension's folder, the one with manifest.json.")
      panel.beginSheetModal(for: window) { [weak self] in if $0 == .OK, let url = panel.url { self?.inspect(url, source: .unpacked, store) } }
    }
    private func showImport(_ store: BrowserExtensionStore) {
      let panel = ChromeExtensionImportView { [weak self] in self?.inspect($0.folder, source: .chrome(profile: $0.profile), store) }
      BrowserSheets.present(panel, from: self, width: 480, height: 420, initialFocus: panel.list.list.tableView)
    }
    private func run(_ work: () throws(BrowserError) -> Void) {
      do throws(BrowserError) {
        try work()
        feedback.error = nil
      } catch { feedback.error = error }
    }
    private func presentReview(manifest: BrowserExtensionManifest, id: String, source: BrowserExtensionSource, folder: URL, confirm: (() -> Void)?) {
      let text = if case .chrome(let profile) = source { "Imported from Google Chrome (\(profile))" } else { "Loaded unpacked from \(folder.path)" }
      let panel = BrowserExtensionReviewView(manifest: manifest, id: id, source: text, confirm: confirm)
      BrowserSheets.present(panel, from: self, width: 440, height: panel.sheetHeight)
    }
    private func inspect(_ folder: URL, source: BrowserExtensionSource, _ store: BrowserExtensionStore) {
      run { () throws(BrowserError) in
        let candidate = try store.inspect(folder: folder, source: source)
        presentReview(manifest: candidate.manifest, id: candidate.id, source: candidate.source, folder: candidate.folder) { [weak self] in self?.run { () throws(BrowserError) in try store.install(candidate) } }
      }
    }
    private func details(_ item: BrowserExtension) { if let manifest = item.manifest { presentReview(manifest: manifest, id: item.id, source: item.record.source, folder: item.folder, confirm: nil) } }
    private func confirmRemoval(_ item: BrowserExtension, _ store: BrowserExtensionStore) {
      let detail = if case .chrome = item.record.source { "The browser's copy is deleted. Google Chrome keeps its own." } else { "The folder stays where it is." }
      BrowserSheets.confirm(from: self, title: "Remove \(item.name)?", message: detail, destructive: "Remove") { [weak self] in self?.run { () throws(BrowserError) in try store.remove(item.id) } }
    }
  }
  private func extensionIcon(at url: URL?, fallbackSize: CGFloat = 16) -> NSImage? { url.flatMap { NSImage(contentsOf: $0) } ?? NativeImage.symbol("puzzlepiece.extension", pointSize: fallbackSize) }
  final class BrowserExtensionReviewView: BrowserSheetPanel {
    private let details = NativeStack(spacing: 12)
    private lazy var scroll = NativeScrollPane(content: details)
    var sheetHeight: CGFloat { min(560, max(300, details.contentSizeThatFits(width: 400).height + heading.height(for: 400) + 110)) }
    init(manifest: BrowserExtensionManifest, id: String, source: String, confirm: (() -> Void)?) {
      super.init(title: confirm == nil ? manifest.name : "Add “\(manifest.name)”?", action: confirm == nil ? "Done" : "Add Extension", cancelable: confirm != nil)
      setBody(scroll)
      if !manifest.summary.isEmpty { details.append(NativeLabel.browser(manifest.summary, secondary: true, lines: 0)) }
      let warnings = BrowserExtensionPermissions.warnings(for: manifest)
      if !warnings.isEmpty {
        details.with(NativeLabel.browser("It can:", style: .headline)).with(NativeStack(spacing: 4, views: warnings.map {
          NativeStack(.horizontal, spacing: 6).with(NativeIcon(symbol: "exclamationmark.shield", tintColor: .primaryLabel), fixed: 18).with(NativeLabel.browser($0, lines: 0), share: 1)
        }))
      }
      let quiet = BrowserExtensionPermissions.quietPermissions(of: manifest)
      if !quiet.isEmpty { caption("It also uses: \(quiet.joined(separator: ", "))") }
      caption("Extensions run in every browser profile's tabs, including tabs agents drive, but never in agents' private tabs.")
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
  }
  final class ChromeExtensionImportView: BrowserSheetPanel {
    private let problems = NativeLabel.browser("", secondary: true, style: .caption1)
    let list = BrowserRowList(rowHeight: 46)
    init(importer: ChromeExtensionImporter = ChromeExtensionImporter(), choose: @escaping (ChromeInstalledExtension) -> Void) {
      super.init(title: "Import from Google Chrome", action: "Import…", cancelable: true)
      done.identify("settings.extensions.importChosen")
      done.isEnabled = false
      list.setEmpty("No Chrome Extensions\nGoogle Chrome has no extensions installed in any profile.", secondary: true)
      list.list.tableView.identify("settings.extensions.chromeList")
      setBody(NativeStack(.vertical, spacing: 8).with(NativeLabel.browser("The extension is copied into Omnigent. Google Chrome's own copy is left alone.", secondary: true, lines: 0, style: .callout)).with(list, share: 1), leading: problems)
      Task { [weak self] in
        let listing = await Task.detached(priority: .userInitiated) { importer.installedExtensions() }.value
        self?.show(listing, choose: choose)
      }
    }
    private func show(_ listing: ChromeExtensionListing, choose: @escaping (ChromeInstalledExtension) -> Void) {
      let items = listing.extensions
      if !listing.problems.isEmpty {
        problems.value = "\(listing.problems.count) could not be read."
        problems.setToolTip(listing.problems.joined(separator: "\n"))
      }
      list.selectionChanged = { [weak self] in self?.done.isEnabled = items.indices.contains($0) }
      list.show(items, make: ChromeExtensionRow.init) { $0.apply($1) }
      done.onPress = { [weak self] in
        guard let self, items.indices.contains(list.list.tableView.selectedRow) else { return }
        let selected = items[list.list.tableView.selectedRow]
        BrowserSheets.dismiss(from: self) { choose(selected) }
      }
      requestLayout()
    }
  }
  private final class ChromeExtensionRow: NativeLayoutView {
    private let icon = NativeIcon(), name = NativeLabel.browser(), detail = NativeLabel.browser(secondary: true, style: .caption1), row = NativeStack(.horizontal, spacing: 8)
    init() {
      super.init(frame: .zero)
      addSubview(row.with(icon, fixed: 20).with(NativeStack(spacing: 2, views: [name, detail]), share: 1))
    }
    func apply(_ item: ChromeInstalledExtension) {
      (icon.image, name.value, detail.value) = (extensionIcon(at: item.manifest.iconPath.map { item.folder.appending(path: $0) }), item.manifest.name, "\(item.manifest.version) · \(item.profile)")
      row.requestLayout()
    }
  }
  final class BrowserExtensionButtons: NativeLayoutView, NSPopoverDelegate {
    private let model: BrowserTabModel, environment: BrowserEnvironment, installed = NativeObservation(), requests = NativeObservation(), row = NativeStack(.horizontal, insets: ContentInsets(horizontal: 0, vertical: 4), alignment: .fill)
    private var buttons: [NativeButton] = [], items: [BrowserExtension] = [], popover: NSPopover?, presented: String?
    init(model: BrowserTabModel, environment: BrowserEnvironment) {
      (self.model, self.environment) = (model, environment)
      super.init(frame: .zero)
      addSubview(row)
      installed.bind { model.toolbarExtensions } update: { [weak self] in self?.render($0) }
      attachmentDidChange = { [weak self] in self?.attach($0) }
    }
    private func attach(_ mounted: Bool) {
      guard mounted else {
        requests.cancel()
        close()
        return
      }
      let current = model.extensionPopupRequest
      requests.bind { [model] in model.extensionPopupRequest } update: { [weak self] request in if let request, request != current { self?.show(request.extensionID) } }
    }
    private func render(_ next: [BrowserExtension]) {
      close()
      row.reset()
      items = next
      buttons = next.map { item in
        let button = NativeButton.plain(item.manifest?.actionTitle ?? item.name, symbol: "puzzlepiece.extension", id: "browser.extension.\(item.id)")
        if let image = item.iconURL.flatMap({ NSImage(contentsOf: $0) }) { (image.size, button.image) = (CGSize(width: 16, height: 16), image) }
        button.onPress = { [weak self] in if let self { if presented == item.id { close() } else { show(item.id) } } }
        row.append(button, share: 1)
        return button
      }
      isHidden = items.isEmpty
      invalidateMeasurement()
    }
    private func show(_ id: String) {
      guard isAttachedToWindow, presented != id, let index = items.firstIndex(where: { $0.id == id }) else { return }
      close()
      let (button, popup, popover) = (buttons[index], BrowserExtensionPopup(item: items[index], model: model, environment: environment), NSPopover())
      (popover.contentViewController, popover.behavior, popover.delegate, self.popover, presented) = (popup, .transient, self, popover, id)
      popup.close = { [weak popover] in popover?.close() }
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
    func popoverDidClose(_ notification: Notification) { close() }
    private func close() {
      guard let popover else { return }
      (self.popover, presented, popover.delegate) = (nil, nil, nil)
      (popover.contentViewController as? BrowserExtensionPopup)?.finish()
      popover.close()
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: CGFloat(buttons.count) * 26, height: 30) }
  }
  final class BrowserExtensionPopup: NSViewController {
    private let item: BrowserExtension, model: BrowserTabModel, environment: BrowserEnvironment, observation = NativeObservation()
    private var tab: (any BrowserTab)?, measurement: Task<Void, Never>?
    var close: (() -> Void)?
    init(item: BrowserExtension, model: BrowserTabModel, environment: BrowserEnvironment) {
      (self.item, self.model, self.environment) = (item, model, environment)
      super.init(nibName: nil, bundle: nil)
      preferredContentSize = CGSize(width: 320, height: 200)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func loadView() {
      let panel = NativeLayoutView(frame: CGRect(origin: .zero, size: preferredContentSize))
      panel.identify("browser.extensionPopup")
      view = panel
      guard let url = item.popupURL else { return }
      do throws(BrowserError) {
        let popup = try environment.provider.engine(for: .chromium).makeTab(profile: model.browserProfile, initialURL: url)
        (popup.delegate, tab) = (environment.presenter, popup)
        panel.addSubview(BrowserPageContainer(page: popup.platformView))
        observation.observe { [weak self] in
          guard let self else { return }
          if popup.state.isClosed { close?() }
          else if measurement == nil && !popup.state.isLoading && popup.state.url != nil { measurement = Task { [weak self] in await self?.fit(popup) } }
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
      if let tab, !tab.state.isClosed { tab.close() }
      (measurement, tab) = (nil, nil)
    }
    private func fit(_ popup: any BrowserTab) async {
      for _ in 0..<2 {
        do throws(BrowserError) {
          guard !Task.isCancelled else { return }
          let value = try await popup.evaluateJavaScript(Self.measure)
          guard !Task.isCancelled, case .array(let sides) = value, sides.count == 2, case .number(let width) = sides[0], case .number(let height) = sides[1], width.isFinite, height.isFinite else { return }
          preferredContentSize = CGSize(width: min(max(width, 25), 800), height: min(max(height, 25), 600))
        } catch {
          Logger.tabs.error("Sizing \(self.item.name, privacy: .public)'s popup failed: \(error.localizedDescription, privacy: .public)")
          return
        }
      }
    }
    static let measure = "(() => { const root = document.documentElement, width = root.style.width; root.style.width = 'max-content'; const size = [Math.ceil(root.getBoundingClientRect().width), Math.ceil(root.scrollHeight)]; root.style.width = width; return size; })()"
  }
  final class MacExtensionEntry: NativeLayoutView {
    private var item: BrowserExtension?, locale = Locale.current, detailsTitle = "", removeTitle = ""
    var showDetails, remove: ((BrowserExtension) -> Void)?
    var setEnabled: ((String, Bool) -> Void)?
    private let icon = NativeIcon(), labels = NativeLabel("", lines: 0), more = NativeMenuButton(), toggle = NativeToggle(), row = NativeStack(.horizontal, spacing: 10)
    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .group, isElement: true)
      more.show("More", symbol: "ellipsis.circle", iconOnly: true)
      more.items = { [weak self] in
        guard let self, let item else { return [] }
        return [NativeMenuItem(title: detailsTitle, isEnabled: item.manifest != nil) { [weak self] in self?.showDetails?(item) },
          NativeMenuItem(title: removeTitle, isDestructive: true) { [weak self] in self?.remove?(item) }]
      }
      toggle.onChange = { [weak self] enabled in if let item = self?.item { self?.setEnabled?(item.id, enabled) } }
      addSubview(row.with(icon, fixed: 24).with(labels, share: 1).with([more, toggle]))
      setAccessibilityChildren([labels, more, toggle])
    }
    func apply(_ value: BrowserExtension, in environment: NativeViewContext) {
      let rtl = environment.isRightToLeft
      if item?.iconURL != value.iconURL || item?.manifest?.version != value.manifest?.version || item == nil { icon.image = extensionIcon(at: value.iconURL) }
      if item?.name != value.name || item?.manifest?.version != value.manifest?.version || item?.record.source != value.record.source || item?.problem != value.problem || (labels.alignment == .right) != rtl {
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
        more.show(String(localized: "More", locale: locale), symbol: "ellipsis.circle", iconOnly: true)
        more.configureAccessibility(help: value.name)
        toggle.configureAccessibility(label: String(localized: "Enabled", locale: locale), help: value.name)
        (detailsTitle, removeTitle) = (String(localized: "Details…", locale: locale), String(localized: "Remove…", locale: locale))
      }
      item = value
      applyLayoutDirection(environment.layoutDirection)
      (toggle.isEnabled, toggle.isOn, more.isEnabled) = (environment.isEnabled && value.manifest != nil, value.record.enabled, environment.isEnabled)
    }
    private func configureLabel(_ value: BrowserExtension, rtl: Bool) {
      let (caption, text) = (NativeFont.preferredFont(forTextStyle: .caption1), NSMutableAttributedString(attributedString: .styled(value.name)))
      let version = value.manifest.map { "Version \($0.version)" } ?? "Unavailable"
      let source = if case .chrome(let profile) = value.record.source { "From Google Chrome (\(profile))" } else { "Unpacked" }
      text.append(.styled("\n\(version) · \(source)", font: caption, color: .secondaryLabel))
      if let problem = value.problem { text.append(.styled("\n" + problem, font: caption, color: .systemRed)) }
      let paragraph = NSMutableParagraphStyle()
      (paragraph.alignment, paragraph.lineBreakMode, paragraph.paragraphSpacing) = (rtl ? .right : .left, .byWordWrapping, 2)
      text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      labels.attributedText = text
      labels.align(paragraph.alignment)
      invalidateMeasurement()
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let measured = row.contentSizeThatFits(width: limit.width)
      return CGSize(width: limit.width ?? measured.width, height: max(24, measured.height))
    }
  }
  final class InstalledExtensionsList: NativeLayoutView {
    private var items: [BrowserExtension] = [], locale: Locale?, direction = false, enabled = true, entries: [String: MacExtensionEntry] = [:]
    private let stack = NativeStack(.vertical, spacing: 10)
    init() {
      super.init(frame: .zero)
      addSubview(stack)
    }
    func apply(items next: [BrowserExtension], in environment: NativeViewContext, showDetails: @escaping (BrowserExtension) -> Void, remove: @escaping (BrowserExtension) -> Void, setEnabled: @escaping (String, Bool) -> Void) {
      guard items != next || locale != environment.locale || direction != environment.isRightToLeft || enabled != environment.isEnabled else { return }
      (items, locale, direction, enabled) = (next, environment.locale, environment.isRightToLeft, environment.isEnabled)
      var retained: [String: MacExtensionEntry] = [:]
      let ordered = next.map { item -> MacExtensionEntry in
        let row = entries.removeValue(forKey: item.id) ?? MacExtensionEntry()
        (row.showDetails, row.remove, row.setEnabled) = (showDetails, remove, setEnabled)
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
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize { stack.contentSizeThatFits(width: limit.width, height: limit.height) }
  }
#endif
