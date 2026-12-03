#if os(macOS)
  import AppKit

  final class MacFileTreeCell: NSTableCellView {
    private(set) var disclosure: NSButton?
    private(set) var downloadButton: NSButton?
    private let icon = NSImageView()
    private let name = NSTextFieldCell(textCell: "")
    private var nameFrame = NSRect.zero
    private let detail = NSTextFieldCell(textCell: "")
    private var detailFrame = NSRect.zero
    private(set) var row: FileTreeModel.Row?
    var open: ((WorkspaceEntry) -> Void)?
    var toggle: ((String) -> Void)?
    private var download: ((String) -> Void)?
    private var iconSymbol: String?
    private var showsMatchStyle = false
    private var expandedFolder = false
    private var disclosureTitle: String?

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.setAccessibilityElement(false)
      addSubview(icon)
      name.font = .systemFont(ofSize: 12)
      name.textColor = .labelColor
      detail.textColor = .tertiaryLabelColor
      for label in [name, detail] {
        label.isBordered = false
        label.drawsBackground = false
        label.usesSingleLineMode = true
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func makeButton(action: Selector) -> NSButton {
      let button = NSButton()
      button.title = ""
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.target = self
      button.action = action
      addSubview(button)
      return button
    }

    func show(_ entry: WorkspaceEntry, row: FileTreeModel.Row, download: ((String) -> Void)?) {
      self.download = download
      let showsDownload = download != nil && !entry.kind.isDirectory
      let downloadChanged = (downloadButton?.isHidden == false) != showsDownload
      guard self.row != row || downloadChanged else { return }
      let oldRow = self.row
      self.row = row
      updateDownload(entry, visible: showsDownload, changed: downloadChanged)
      let isMatch: Bool
      let expanded: Bool
      if case .entry(_, let isExpanded) = row.content {
        isMatch = false
        expanded = isExpanded
      } else {
        isMatch = true
        expanded = false
      }
      let styleChanged = oldRow == nil || showsMatchStyle != isMatch
      if styleChanged {
        updateTextStyle(isMatch: isMatch)
      }
      name.stringValue = entry.name
      if isMatch {
        detail.stringValue = row.directory
      } else if oldRow?.entry?.size != entry.size || oldRow?.entry?.kind != entry.kind
        || styleChanged
      {
        detail.stringValue = row.sizeLabel ?? ""
      }
      updateIcon(entry, expanded: expanded)
      updateDisclosure(
        entry, isMatch: isMatch, expanded: expanded,
        downloadChanged: oldRow == nil || downloadChanged)
      setAccessibilityIdentifier("workspace.tree.row." + entry.path)
      setAccessibilityLabel(entry.name)
      let value = [
        detail.stringValue,
        disclosure?.isHidden == false ? (expanded ? "Expanded" : "Collapsed") : "",
      ]
      .filter { !$0.isEmpty }.joined(separator: ", ")
      setAccessibilityValue(value)
      needsDisplay = true
      needsLayout = true
    }

    private func updateDownload(_ entry: WorkspaceEntry, visible: Bool, changed: Bool) {
      if visible, downloadButton == nil {
        let button = makeButton(action: #selector(downloadFile))
        button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        downloadButton = button
      }
      if changed { downloadButton?.isHidden = !visible }
      if visible, let downloadButton {
        downloadButton.toolTip = "Download " + entry.name
        downloadButton.setAccessibilityLabel("Download " + entry.name)
        downloadButton.setAccessibilityIdentifier("workspace.row.download." + entry.path)
      }
    }

    private func updateIcon(_ entry: WorkspaceEntry, expanded: Bool) {
      let symbol = entry.treeSymbol(expanded: expanded)
      guard symbol != iconSymbol else { return }
      iconSymbol = symbol
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = entry.kind.isDirectory ? .controlAccentColor : .secondaryLabelColor
    }

    private func updateDisclosure(
      _ entry: WorkspaceEntry, isMatch: Bool, expanded: Bool, downloadChanged: Bool
    ) {
      let showsFolder = entry.kind.isDirectory && !isMatch
      let wasHidden = disclosure?.isHidden != false
      if showsFolder, disclosure == nil {
        let button = makeButton(action: #selector(toggleFolder))
        button.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        disclosure = button
      }
      if wasHidden == showsFolder { disclosure?.isHidden = !showsFolder }
      if showsFolder, wasHidden || expandedFolder != expanded {
        expandedFolder = expanded
        disclosure?.image = NSImage(
          systemSymbolName: expanded ? "chevron.down" : "chevron.forward",
          accessibilityDescription: nil)
      }
      let title = showsFolder ? (expanded ? "Collapse " : "Expand ") + entry.name : nil
      if title != disclosureTitle || downloadChanged {
        disclosureTitle = title
        disclosure?.setAccessibilityLabel(title)
        setActions(disclosureTitle: title)
      }
    }

    private func updateTextStyle(isMatch: Bool) {
      showsMatchStyle = isMatch
      name.lineBreakMode = isMatch ? .byTruncatingTail : .byTruncatingMiddle
      detail.font =
        isMatch ? .systemFont(ofSize: 10) : .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      detail.textColor = isMatch ? .secondaryLabelColor : .tertiaryLabelColor
      detail.alignment = isMatch ? .natural : .right
      detail.lineBreakMode = isMatch ? .byTruncatingHead : .byClipping
    }

    private func setActions(disclosureTitle: String?) {
      var actions: [NSAccessibilityCustomAction] = []
      if let disclosureTitle {
        actions.append(
          NSAccessibilityCustomAction(name: disclosureTitle) { [weak self] in
            guard let self else { return false }
            toggleFolder()
            return true
          })
      }
      if downloadButton?.isHidden == false {
        actions.append(
          NSAccessibilityCustomAction(name: "Download") { [weak self] in
            guard let self else { return false }
            downloadFile()
            return true
          })
      }
      setAccessibilityCustomActions(actions)
    }

    override func accessibilityPerformPress() -> Bool {
      guard let entry = row?.entry, let open else { return false }
      open(entry)
      return true
    }

    @objc private func toggleFolder() {
      if let path = row?.entry?.path { toggle?(path) }
    }

    @objc private func downloadFile() {
      if let entry = row?.entry, !entry.kind.isDirectory { download?(entry.path) }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
      didSet {
        name.backgroundStyle = backgroundStyle
        detail.backgroundStyle = backgroundStyle
        needsDisplay = true
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if nameFrame.intersects(dirtyRect) { name.drawInterior(withFrame: nameFrame, in: self) }
      if detailFrame.intersects(dirtyRect) { detail.drawInterior(withFrame: detailFrame, in: self) }
    }

    override func layout() {
      super.layout()
      guard let row else { return }
      func frame(leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: userInterfaceLayoutDirection == .rightToLeft
            ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2), width: max(0, width), height: height)
      }
      let indent = min(CGFloat(row.depth) * 14 + 8, max(8, bounds.width - 52))
      disclosure?.frame = frame(leading: indent, width: 12, height: 21)
      icon.frame = frame(leading: indent + 16, width: 16, height: 16)
      let leading = indent + 36
      let end = bounds.width - (downloadButton?.isHidden == false ? 28 : 10)
      downloadButton?.frame = frame(leading: bounds.width - 22, width: 20, height: 20)
      let available = max(0, end - leading)
      let measured = ceil(detail.cellSize.width)
      if case .match = row.content {
        let title = min(available, ceil(name.cellSize.width))
        nameFrame = frame(leading: leading, width: title, height: 17)
        detailFrame = frame(leading: leading + title + 4, width: available - title - 4, height: 15)
      } else {
        let detailWidth = min(measured, available)
        nameFrame = frame(leading: leading, width: available - detailWidth - 4, height: 17)
        detailFrame = frame(leading: end - detailWidth, width: detailWidth, height: 15)
      }
    }
  }
#endif
