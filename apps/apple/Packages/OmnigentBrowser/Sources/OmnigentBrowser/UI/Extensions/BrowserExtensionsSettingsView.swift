#if os(macOS)
  import AppKit
  import Observation
  public import OmnigentPlatform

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
#endif
