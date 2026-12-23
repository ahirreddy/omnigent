#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInspectorDocumentsScrollView: NSScrollView, NSCollectionViewDataSource,
    NSCollectionViewDelegateFlowLayout
  {
    private let fade = MacTabOverflowFade(width: 16)
    private let collection = DocumentCollection()
    private var documents: InspectorDocuments?
    private var environment = NativeViewContext()
    private var pendingReveal: String?
    private var viewportWidth: CGFloat = 0
    private var tabLimit: CGFloat = DocumentChip.maximumWidth

    // NSCollectionView enables a scroller when its document grows. Its overlay would
    // cover the controls in this single, 24-point row.
    override var hasHorizontalScroller: Bool {
      get { false }
      set {}
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      wantsLayer = true
      horizontalScrollElasticity = .automatic
      verticalScrollElasticity = .none
      let flow = NSCollectionViewFlowLayout()
      flow.scrollDirection = .horizontal
      flow.minimumLineSpacing = Theme.Spacing.tiny
      flow.minimumInteritemSpacing = 0
      collection.collectionViewLayout = flow
      collection.backgroundColors = [.clear]
      collection.autoresizingMask = [.height]
      collection.dataSource = self
      collection.delegate = self
      collection.didLayout = { [weak self] in
        guard self?.pendingReveal != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.revealSelection() }
      }
      collection.register(DocumentItem.self, forItemWithIdentifier: DocumentItem.reuseID)
      collection.setAccessibilityLabel("Open files")
      collection.setAccessibilityIdentifier("inspector-open-files")
      documentView = collection
      hasVerticalScroller = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ next: InspectorDocuments, environment: NativeViewContext) {
      let previous = documents
      let appearanceChanged =
        self.environment.colorScheme != environment.colorScheme
        || self.environment.colorSchemeContrast != environment.colorSchemeContrast
        || self.environment.omnigentTheme != environment.omnigentTheme
      documents = next
      self.environment = environment
      let contentsChanged = previous?.tabs != next.tabs
      guard contentsChanged || previous?.selected != next.selected || appearanceChanged else {
        return
      }
      if contentsChanged {
        tabLimit = widthLimit(for: viewportWidth)
        collection.reloadData()
      } else {
        if previous?.selected != next.selected, tabLimit < DocumentChip.minimumWidth {
          collection.collectionViewLayout?.invalidateLayout()
        }
        for case let item as DocumentItem in collection.visibleItems() {
          if let index = collection.indexPath(for: item)?.item { configure(item, index) }
        }
      }
      if contentsChanged || previous?.selected != next.selected {
        pendingReveal = next.selected
        needsLayout = true
      }
    }

    // Leave room to read two filenames when the panel icons reappear.
    var minimumLabelWidth: CGFloat {
      (documents?.tabs.count ?? 0) > 1
        ? 2 * DocumentChip.minimumWidth + Theme.Spacing.tiny : DocumentChip.minimumWidth
    }

    private func widthLimit(for width: CGFloat) -> CGFloat {
      let count = CGFloat(documents?.tabs.count ?? 0)
      guard width > 0, count > 0 else { return DocumentChip.maximumWidth }
      let share = floor((width - (count - 1) * Theme.Spacing.tiny) / count)
      return share < DocumentChip.minimumWidth ? 0 : min(DocumentChip.maximumWidth, share)
    }

    override func layout() {
      super.layout()
      // Reflow only when the space per tab changes. Icon-only tabs have stable widths.
      if contentSize.width != viewportWidth {
        viewportWidth = contentSize.width
        let limit = widthLimit(for: viewportWidth)
        if limit != tabLimit {
          tabLimit = limit
          collection.collectionViewLayout?.invalidateLayout()
        }
        pendingReveal = documents?.selected
      }
      revealSelection()
      fade.update(self)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      fade.update(self)
    }

    private func revealSelection() {
      guard let pendingReveal else { return }
      guard let index = documents?.tabs.firstIndex(where: { $0.id == pendingReveal }) else {
        self.pendingReveal = nil
        return
      }
      guard contentSize.width > 0, index < collection.numberOfItems(inSection: 0),
        let frame = collection.collectionViewLayout?.layoutAttributesForItem(
          at: IndexPath(item: index, section: 0))?.frame, !frame.isEmpty,
        collection.bounds.contains(frame)
      else { return }
      self.pendingReveal = nil
      collection.scrollToVisible(frame)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      documents?.tabs.count ?? 0
    }

    func collectionView(
      _ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath
    ) -> NSCollectionViewItem {
      let item = collectionView.makeItem(withIdentifier: DocumentItem.reuseID, for: path)
      if let item = item as? DocumentItem { configure(item, path.item) }
      return item
    }

    func collectionView(
      _ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
      sizeForItemAt path: IndexPath
    ) -> NSSize {
      // AppKit may still be measuring an outgoing item while a group of tabs closes.
      guard let documents, documents.tabs.indices.contains(path.item) else { return .zero }
      let tab = documents.tabs[path.item]
      let width: CGFloat
      if tabLimit < DocumentChip.minimumWidth {
        width = tab.id == documents.selected ? 46 : 32
      } else {
        let title = tab.title.size(withAttributes: [.font: DocumentChip.font])
        width = min(
          tabLimit, max(DocumentChip.minimumWidth, ceil(title.width) + DocumentChip.chromeWidth))
      }
      return CGSize(width: width, height: MacWorkspaceInspectorHeader.controlSize)
    }

    private func configure(_ item: DocumentItem, _ index: Int) {
      guard let documents, documents.tabs.indices.contains(index),
        let chip = item.view as? DocumentChip
      else { return }
      let tab = documents.tabs[index]
      chip.show(tab, selected: documents.selected == tab.id, environment: environment)
      chip.open = { [weak self] in self?.documents?.select(tab.id) }
      chip.close = { [weak self] in self?.documents?.close(tab.id) }
      chip.makeMenu = { [weak self] in self?.menu(for: tab.id) }
    }

    private func menu(for id: String) -> NSMenu? {
      guard let documents else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      func append(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return item
      }
      _ = append("Close Tab", #selector(closeOne))
      if documents.closeGroup != nil {
        append("Close Other Tabs", #selector(closeOthers)).isEnabled = documents.tabs.count > 1
        _ = append("Close All Tabs", #selector(closeAll))
      }
      return menu
    }

    @objc private func closeOne(_ sender: NSMenuItem) {
      if let id = sender.representedObject as? String { documents?.close(id) }
    }

    @objc private func closeOthers(_ sender: NSMenuItem) {
      if let id = sender.representedObject as? String { documents?.closeGroup?(id) }
    }

    @objc private func closeAll(_ sender: NSMenuItem) { documents?.closeGroup?(nil) }
  }

  private final class DocumentCollection: NSCollectionView {
    var didLayout: (() -> Void)?

    override func layout() {
      super.layout()
      didLayout?()
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is InspectorMenuButton { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

  private final class DocumentItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("inspector-document")
    override func loadView() { view = DocumentChip() }
  }

  private final class DocumentChip: NSView {
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    static let minimumWidth: CGFloat = 64
    static let maximumWidth: CGFloat = 320
    static let chromeWidth = 2 * Theme.Spacing.small + 22 + Theme.Spacing.extraSmall + 14
    var open: (() -> Void)?
    var close: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    private let name = InspectorMenuButton()
    private let cross = InspectorMenuButton()
    private var tab: InspectorDocumentTab?
    private var selected = false
    private var hover = NSColor.clear
    private var hovered = false {
      didSet {
        guard hovered != oldValue else { return }
        needsDisplay = true
        needsLayout = true
      }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = Self.font
      name.lineBreakMode = .byTruncatingTail
      name.imagePosition = .imageLeading
      name.alignment = .natural
      name.action = #selector(selectTab)
      cross.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(
          .init(
            pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold))
      cross.imagePosition = .imageOnly
      cross.action = #selector(closeTab)
      for button in [name, cross] {
        button.target = self
        button.isBordered = false
        button.menuProvider = { [weak self] in self?.makeMenu?() }
        addSubview(button)
      }
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ tab: InspectorDocumentTab, selected: Bool, environment: NativeViewContext) {
      if self.tab != tab {
        if self.tab?.id != tab.id { hovered = false }
        self.tab = tab
        toolTip = tab.detail
        name.title = tab.title
        name.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil)
        name.setAccessibilityLabel(tab.title)
        name.setAccessibilityIdentifier("inspector-document-\(tab.id)")
        cross.toolTip = "Close \(tab.title)"
        cross.setAccessibilityLabel("Close \(tab.title)")
        cross.setAccessibilityIdentifier("inspector-close-document-\(tab.id)")
      }
      if self.selected != selected {
        self.selected = selected
        needsLayout = true
      }
      name.setAccessibilitySelected(selected)
      let foreground = (selected ? ThemeColor.primary : ThemeColor.mutedText).resolve(
        in: environment)
      name.contentTintColor = foreground
      cross.contentTintColor = foreground
      hover = (selected ? ThemeColor.primary.opacity(0.11) : ThemeColor.hover).resolve(
        in: environment)
      needsDisplay = true
    }

    override func layout() {
      super.layout()
      let compact = bounds.width < Self.minimumWidth
      let narrow = bounds.width < 96
      let position: NSControl.ImagePosition =
        compact ? .imageOnly : narrow ? .noImage : .imageLeading
      if name.imagePosition != position { name.imagePosition = position }
      cross.isHidden = !selected && (compact || (narrow && !hovered))
      let inset: CGFloat = compact ? 4 : narrow ? 6 : Theme.Spacing.small
      let reserved: CGFloat = cross.isHidden ? 0 : 14 + Theme.Spacing.extraSmall
      let width = max(0, bounds.width - 2 * inset - reserved)
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      name.place(
        in: CGRect(
          x: rtl ? bounds.width - inset - width : inset, y: 0, width: width, height: bounds.height))
      cross.place(
        in: CGRect(
          x: rtl ? inset : bounds.width - inset - 14, y: floor((bounds.height - 14) / 2),
          width: 14, height: 14))
    }

    override func draw(_ dirtyRect: NSRect) {
      guard hovered || selected else { return }
      hover.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        .fill()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    @objc private func selectTab() { open?() }
    @objc private func closeTab() { close?() }
  }

#endif
