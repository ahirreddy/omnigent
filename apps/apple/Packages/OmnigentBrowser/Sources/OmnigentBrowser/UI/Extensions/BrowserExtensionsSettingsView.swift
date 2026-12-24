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
    private let empty = BrowserLabel.browserLabel(
      "No extensions. Add one unpacked or import it from Google Chrome.", secondary: true, lines: 0)
    private let installed = MacInstalledExtensions.Controls()
    private let load = BrowserButton(
      "Load Unpacked…", identifier: "settings.extensions.loadUnpacked")
    private let importChrome = BrowserButton(
      "Import from Google Chrome…", identifier: "settings.extensions.importChrome")
    private let restart = BrowserButton(
      "Restart Browser", identifier: "settings.extensions.restart")
    private lazy var restartRow = BrowsingControlRow(control: restart)
    private let agents = BrowsingControlRow(control: NSSwitch())
    private let message = BrowserLabel.browserLabel("", lines: 0)
    private let feedback = ExtensionFeedback()
    private var rightToLeft = false
    private var environment: BrowserEnvironment?

    init() {
      super.init(frame: .zero)
      message.textColor = .systemRed
      message.font = .preferredFont(forTextStyle: .caption1)
      agents.label(
        "Let agents use extensions",
        detail:
          "Off: agents driving a tab cannot open an extension's pages or reach its frames and "
          + "scripts. Extensions still run on the pages themselves, and never in agents' private tabs."
      )
      agents.control.browserID("settings.extensions.agents")
      agents.control.target = self
      agents.control.action = #selector(changeAgents)
      restartRow.label("Restart the browser to apply your changes.")
      restart.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
      restart.imagePosition = .imageLeading
      restart.setAccessibilityLabel("Restart Browser")
      for view in [empty, load, importChrome, restartRow, agents, message] as [NSView] {
        addSubview(view)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(_ browser: BrowserEnvironment, in context: NativeViewContext) {
      if environment !== browser { feedback.error = nil }
      environment = browser
      isHidden = browser.extensions == nil
      guard let store = browser.extensions else { return }
      rightToLeft = context.isRightToLeft
      if store.extensions.isEmpty {
        installed.removeFromSuperview()
        empty.isHidden = false
      } else {
        empty.isHidden = true
        if installed.superview == nil {
          addSubview(installed, positioned: .below, relativeTo: empty)
        }
        let settings = MacInstalledExtensions(
          items: store.extensions,
          showDetails: { [weak self] in self?.details($0) },
          remove: { [weak self] in self?.confirmRemoval($0, store) },
          setEnabled: { store.setEnabled($0, $1) })
        installed.apply(settings, in: context)
      }
      load.pressed = { [weak self] in self?.loadUnpacked(store) }
      importChrome.pressed = { [weak self] in self?.showImport(store) }
      _ = feedback.restartCount
      restartRow.isHidden = !needsRestart(store)
      restart.pressed = { [weak self] in
        browser.provider.runningExtensionEngine?.restart(loadingExtensions: store.enabledFolders)
        self?.feedback.restartCount += 1
      }
      agents.setOn(store.agentsMayUseExtensions)
      for control in [load, importChrome, restart, agents.control] {
        control.isEnabled = context.isEnabled
      }
      let issue = feedback.error ?? store.lastError
      message.stringValue = issue?.localizedDescription ?? ""
      message.isHidden = issue == nil
      requestLayout()
    }

    func height(at width: CGFloat, place: Bool = false) -> CGFloat {
      guard !isHidden else { return 0 }
      var offset: CGFloat = 0
      func position(_ view: NSView, _ height: CGFloat) {
        if place { view.frame = CGRect(x: 0, y: offset, width: width, height: height) }
        offset += height + 16
      }
      if empty.isHidden {
        position(installed, installed.height(at: width))
      } else {
        position(empty, empty.contentSizeThatFits(width: width).height)
      }
      let first = min(width, ceil(load.intrinsicContentSize.width))
      let second = min(width, ceil(importChrome.intrinsicContentSize.width))
      let wraps = first + second + 8 > width
      if place {
        load.frame = CGRect(x: rightToLeft ? width - first : 0, y: offset, width: first, height: 26)
        let start = wraps ? 0 : first + 8
        importChrome.frame = CGRect(
          x: rightToLeft ? width - start - second : start,
          y: offset + (wraps ? 32 : 0), width: second, height: 26)
      }
      offset += wraps ? 74 : 42
      for row in [restartRow, agents] where !row.isHidden {
        position(row, row.height(at: width))
        if place { row.place(rtl: rightToLeft) }
      }
      if !message.isHidden { position(message, message.contentSizeThatFits(width: width).height) }
      return offset - 16
    }

    override func arrange(in rect: CGRect) { _ = height(at: rect.width, place: true) }

    @objc private func changeAgents(_ sender: NSSwitch) {
      let enabled = sender.state == .on
      environment?.extensions?.agentsMayUseExtensions = enabled
      environment?.provider.runningExtensionEngine?.setAgentsMayUseExtensions(enabled)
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
        ) { [weak self] in
          self?.install(candidate, store)
        }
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
      let message: String
      switch item.record.source {
      case .chrome: message = "The browser's copy is deleted. Google Chrome keeps its own."
      case .unpacked: message = "The folder stays where it is."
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
      let height =
        details.contentSizeThatFits(width: 400).height
        + heading.contentSizeThatFits(width: 400).height
      return min(560, max(300, height + 110))
    }

    init(manifest: BrowserExtensionManifest, id: String, source: String, confirm: (() -> Void)?) {
      super.init(
        title: confirm == nil ? manifest.name : "Add “\(manifest.name)”?",
        action: confirm == nil ? "Done" : "Add Extension", cancelable: confirm != nil)
      addSubview(scroll)
      if !manifest.summary.isEmpty {
        details.append(BrowserLabel.browserLabel(manifest.summary, secondary: true, lines: 0))
      }
      let warnings = BrowserExtensionPermissions.warnings(for: manifest)
      if !warnings.isEmpty {
        let title = BrowserLabel.browserLabel("It can:")
        title.font = .preferredFont(forTextStyle: .headline)
        details.append(title)
        let group = NativeStack(spacing: 4)
        for warning in warnings {
          let row = NativeStack(.horizontal, spacing: 6)
          let icon = NSImageView()
          icon.image = NSImage(
            systemSymbolName: "exclamationmark.shield", accessibilityDescription: nil)
          row.append(icon, fixed: 18)
          row.append(BrowserLabel.browserLabel(warning, lines: 0), share: 1)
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
        done.browserID("settings.extensions.confirm")
        done.pressed = { [weak self] in
          self?.dismissSheet()
          confirm()
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func caption(_ text: String, selectable: Bool = false) {
      let label = BrowserLabel.browserLabel(text, secondary: true, lines: 0)
      label.font = .preferredFont(forTextStyle: .caption1)
      label.isSelectable = selectable
      details.append(label)
    }

    override func arrange(in rect: CGRect) { scroll.place(in: placeSheet(in: rect)) }
  }

  /// Read Chrome's inventory off the main thread. Nothing is installed until permission review.
  final class ChromeExtensionImportView: BrowserSheetPanel {
    private let explanation = BrowserLabel.browserLabel(
      "The extension is copied into Omnigent. Google Chrome's own copy is left alone.",
      secondary: true, lines: 0)
    private let problems = BrowserLabel.browserLabel("", secondary: true)
    private let empty = BrowserLabel.browserLabel(
      "No Chrome Extensions\nGoogle Chrome has no extensions installed in any profile.",
      secondary: true, lines: 0)
    let list = BrowserRowList(rowHeight: 46)

    init(
      importer: ChromeExtensionImporter = ChromeExtensionImporter(),
      choose: @escaping (ChromeInstalledExtension) -> Void
    ) {
      super.init(title: "Import from Google Chrome", action: "Import…", cancelable: true)
      done.browserID("settings.extensions.importChosen")
      done.isEnabled = false
      problems.font = .preferredFont(forTextStyle: .caption1)
      explanation.font = .preferredFont(forTextStyle: .callout)
      empty.alignment = .center
      empty.isHidden = true
      list.selectionTable.browserID("settings.extensions.chromeList")
      for child in [explanation, list, empty, problems] as [NSView] { addSubview(child) }
      Task { [weak self] in
        let listing = await Task.detached(priority: .userInitiated) {
          importer.installedExtensions()
        }.value
        self?.show(listing, choose: choose)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func show(
      _ listing: ChromeExtensionListing, choose: @escaping (ChromeInstalledExtension) -> Void
    ) {
      let items = listing.extensions
      list.isHidden = items.isEmpty
      empty.isHidden = !items.isEmpty
      if !listing.problems.isEmpty {
        problems.stringValue = "\(listing.problems.count) could not be read."
        problems.toolTip = listing.problems.joined(separator: "\n")
      }
      list.selectionChanged = { [weak self] index in
        self?.done.isEnabled = items.indices.contains(index)
      }
      list.show(items) {
        ChromeExtensionRow()
      } update: { row, item in
        row.apply(item)
      }
      done.pressed = { [weak self] in
        guard let self else { return }
        let index = list.selectionTable.selectedRow
        guard items.indices.contains(index) else { return }
        BrowserSheets.dismiss(from: self) { choose(items[index]) }
      }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let frame = placeSheet(in: rect, leading: problems)
      let height = explanation.contentSizeThatFits(width: frame.width).height
      explanation.place(
        in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height))
      let table = CGRect(
        x: frame.minX, y: explanation.frame.maxY + 8, width: frame.width,
        height: max(0, frame.height - height - 8))
      list.place(in: table)
      let labelHeight = empty.contentSizeThatFits(width: frame.width).height
      empty.place(
        in: CGRect(
          x: table.minX, y: table.midY - labelHeight / 2, width: table.width, height: labelHeight))
    }
  }

  private final class ChromeExtensionRow: NativeLayoutView {
    private let icon = NSImageView()
    private let name = BrowserLabel.browserLabel("")
    private let detail = BrowserLabel.browserLabel("", secondary: true)
    private let row = NativeStack(.horizontal, spacing: 8)

    init() {
      super.init(frame: .zero)
      detail.font = .preferredFont(forTextStyle: .caption1)
      icon.imageScaling = .scaleProportionallyUpOrDown
      row.append(icon, fixed: 20)
      row.append(NativeStack(spacing: 2, views: [name, detail]), share: 1)
      addSubview(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(_ item: ChromeInstalledExtension) {
      let url = item.manifest.iconPath.map { item.folder.appending(path: $0) }
      icon.image =
        BrowserExtensionIcon.image(at: url)
        ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
      name.stringValue = item.manifest.name
      detail.stringValue = "\(item.manifest.version) · \(item.profile)"
      row.requestLayout()
    }
  }

  /// Toolbar buttons share the same popup route as extension keyboard commands.
  final class BrowserExtensionButtons: NativeLayoutView, NSPopoverDelegate {
    private let model: BrowserTabModel
    private let environment: BrowserEnvironment
    private let installed = NativeObservation()
    private let requests = NativeObservation()
    private var buttons: [BrowserButton] = []
    private var items: [BrowserExtension] = []
    private var popover: NSPopover?
    private var presented: String?

    init(model: BrowserTabModel, environment: BrowserEnvironment) {
      self.model = model
      self.environment = environment
      super.init(frame: .zero)
      installed.bind {
        model.toolbarExtensions
      } update: { [weak self] in
        self?.render($0)
      }
      attachmentDidChange = { [weak self] mounted in self?.attach(mounted) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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
      for button in buttons { button.removeFromSuperview() }
      items = next
      buttons = next.map { item in
        let button = BrowserButton(
          item.manifest?.actionTitle ?? item.name, icon: "puzzlepiece.extension",
          identifier: "browser.extension.\(item.id)", style: .plain)
        if let image = BrowserExtensionIcon.image(at: item.iconURL) {
          image.size = CGSize(width: 16, height: 16)
          button.image = image
        }
        button.pressed = { [weak self] in
          guard let self else { return }
          if presented == item.id { close() } else { show(item.id) }
        }
        addSubview(button)
        return button
      }
      isHidden = items.isEmpty
      invalidateMeasurement()
    }

    private func show(_ id: String) {
      guard window != nil, presented != id, let index = items.firstIndex(where: { $0.id == id })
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

    override func arrange(in rect: CGRect) {
      let width = rect.width / CGFloat(max(buttons.count, 1))
      for (index, button) in buttons.enumerated() {
        let position = isLayoutRightToLeft ? buttons.count - 1 - index : index
        button.frame = CGRect(x: CGFloat(position) * width, y: 4, width: width, height: 22)
      }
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
        let label = BrowserLabel.browserLabel(error.localizedDescription, secondary: true, lines: 0)
        label.alignment = .center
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
            case .number(let width) = sides[0], case .number(let height) = sides[1]
          else { return }
          guard width.isFinite, height.isFinite else { return }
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

  final class MacExtensionEntry: NSView, NSMenuDelegate {
    private var item: BrowserExtension?
    weak var owner: MacInstalledExtensions.Controls?
    private let icon = NSImageView()
    private let labels = NSTextField(wrappingLabelWithString: "")
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let toggle = NSSwitch()
    private lazy var moreSize = more.intrinsicContentSize
    private lazy var toggleSize = toggle.intrinsicContentSize
    private var measured: (width: CGFloat, height: CGFloat)?
    private var locale = Locale.current
    private var detailsTitle = ""
    private var removeTitle = ""

    init() {
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
      icon.imageScaling = .scaleProportionallyUpOrDown
      icon.setAccessibilityElement(false)
      labels.lineBreakMode = .byWordWrapping
      addSubview(icon)
      addSubview(labels)
      more.isBordered = false
      (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      more.imagePosition = .imageOnly
      more.addItem(withTitle: "")
      let icon = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.item(at: 0)?.image = icon
      more.image = icon
      more.menu?.autoenablesItems = false
      more.menu?.delegate = self
      toggle.target = self
      toggle.action = #selector(toggleEnabled)
      addSubview(more)
      addSubview(toggle)
      setAccessibilityChildren([labels, more, toggle])
    }
    required init?(coder: NSCoder) { nil }

    func apply(_ value: BrowserExtension, in environment: NativeViewContext) {
      let rtl = environment.isRightToLeft
      if item?.iconURL != value.iconURL || item?.manifest?.version != value.manifest?.version
        || item == nil
      {
        icon.image =
          BrowserExtensionIcon.image(at: value.iconURL)
          ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
      }
      if item?.name != value.name || item?.manifest?.version != value.manifest?.version
        || item?.record.source != value.record.source || item?.problem != value.problem
        || (labels.alignment == .right) != rtl
      {
        configureLabel(value, rtl: rtl)
      }
      if item?.id != value.id {
        let prefix = "settings.extensions." + value.id
        setAccessibilityIdentifier(prefix)
        more.setAccessibilityIdentifier(prefix + ".more")
        more.cell?.setAccessibilityIdentifier(prefix + ".more")
        toggle.setAccessibilityIdentifier(prefix + ".enabled")
        toggle.cell?.setAccessibilityIdentifier(prefix + ".enabled")
      }
      if item?.name != value.name || locale != environment.locale {
        locale = environment.locale
        let title = String(localized: "More", locale: locale)
        more.setAccessibilityLabel(title)
        more.cell?.setAccessibilityLabel(title)
        more.toolTip = title
        let enabledTitle = String(localized: "Enabled", locale: locale)
        toggle.setAccessibilityLabel(enabledTitle)
        toggle.setAccessibilityHelp(value.name)
        more.setAccessibilityHelp(value.name)
        more.cell?.setAccessibilityHelp(value.name)
        detailsTitle = String(localized: "Details…", locale: locale)
        removeTitle = String(localized: "Remove…", locale: locale)
      }
      item = value
      let direction: NSUserInterfaceLayoutDirection =
        environment.isRightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      let enabled = environment.isEnabled && (value.manifest != nil)
      if toggle.isEnabled != enabled { toggle.isEnabled = enabled }
      if (toggle.state == .on) != value.record.enabled {
        toggle.state = value.record.enabled ? .on : .off
      }
      if more.isEnabled != environment.isEnabled { more.isEnabled = environment.isEnabled }
    }

    private func configureLabel(_ value: BrowserExtension, rtl: Bool) {
      let text = NSMutableAttributedString(
        string: value.name,
        attributes: [
          .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
        ])
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      text.append(
        NSAttributedString(
          string: "\n" + Self.subtitle(value),
          attributes: [.font: caption, .foregroundColor: NSColor.secondaryLabelColor]))
      if let problem = value.problem {
        text.append(
          NSAttributedString(
            string: "\n" + problem,
            attributes: [.font: caption, .foregroundColor: NSColor.systemRed]))
      }
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rtl ? .right : .left
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.paragraphSpacing = 2
      text.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      labels.attributedStringValue = text
      labels.alignment = paragraph.alignment
      measured = nil
      needsLayout = true
    }

    private func labelWidth(at width: CGFloat) -> CGFloat {
      max(1, width - 24 - 30 - moreSize.width - toggleSize.width)
    }

    func height(at width: CGFloat) -> CGFloat {
      if let measured, measured.width == width { return measured.height }
      let labelSize = labels.cell?.cellSize(
        forBounds: NSRect(
          x: 0, y: 0, width: labelWidth(at: width), height: .greatestFiniteMagnitude))
      let height = max(24, ceil(labelSize?.height ?? 0), toggleSize.height)
      measured = (width, height)
      return height
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = NSRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: width, height: height)
      }
      let width = labelWidth(at: bounds.width)
      place(icon, leading: 0, width: 24, height: 24)
      place(labels, leading: 34, width: width, height: bounds.height)
      place(
        more, leading: bounds.width - toggleSize.width - 10 - moreSize.width, width: moreSize.width,
        height: moreSize.height)
      place(
        toggle, leading: bounds.width - toggleSize.width, width: toggleSize.width,
        height: toggleSize.height)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      if menu.numberOfItems == 1 {
        let details = menu.addItem(
          withTitle: detailsTitle, action: #selector(openDetails), keyEquivalent: "")
        let remove = menu.addItem(
          withTitle: removeTitle, action: #selector(removeExtension), keyEquivalent: "")
        details.target = self
        remove.target = self
      }
      menu.item(at: 1)?.title = detailsTitle
      menu.item(at: 1)?.isEnabled = item?.manifest != nil
      menu.item(at: 2)?.title = removeTitle
      menu.item(at: 2)?.attributedTitle = NSAttributedString(
        string: removeTitle, attributes: [.foregroundColor: NSColor.systemRed])
    }

    @objc private func toggleEnabled() {
      if let item { owner?.settings?.setEnabled(item.id, toggle.state == .on) }
    }
    @objc private func openDetails() { if let item { owner?.settings?.showDetails(item) } }
    @objc private func removeExtension() { if let item { owner?.settings?.remove(item) } }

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

    final class Controls: NSView {
      private(set) var settings: MacInstalledExtensions?
      private var locale: Locale?
      private var direction = false
      private var enabled = true
      private var entries: [String: MacExtensionEntry] = [:]
      private var ordered: [MacExtensionEntry] = []
      override var isFlipped: Bool { true }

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
        ordered = model.items.map { item in
          let row = entries.removeValue(forKey: item.id) ?? makeEntry()
          row.apply(item, in: environment)
          retained[item.id] = row
          return row
        }
        for row in entries.values { row.removeFromSuperview() }
        entries = retained
        setAccessibilityChildren(ordered)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
      }

      private func makeEntry() -> MacExtensionEntry {
        let row = MacExtensionEntry()
        row.owner = self
        addSubview(row)
        return row
      }

      func height(at width: CGFloat, placing: Bool = false) -> CGFloat {
        var offset: CGFloat = 0
        for row in ordered {
          let height = row.height(at: width)
          if placing { row.frame = CGRect(x: 0, y: offset, width: width, height: height) }
          offset += height + 21
        }
        return max(0, offset - 21)
      }

      override func layout() {
        super.layout()
        _ = height(at: bounds.width, placing: true)
      }

      override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.15).setFill()
        for row in ordered.dropLast() {
          NSRect(x: 0, y: row.frame.maxY + 10, width: bounds.width, height: 1).fill()
        }
      }
    }
  }
#endif
