#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
