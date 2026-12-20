#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInspectorDocumentsScrollView: NSScrollView, NSCollectionViewDataSource,
    NSCollectionViewDelegateFlowLayout
  {
    private let collection = DocumentCollection()
    private var documents: InspectorDocuments?
    private var environment = NativeViewContext()
    private var pendingReveal: String?
    private var viewportWidth: CGFloat = 0

    // NSCollectionView enables a scroller when its document grows. Its overlay would
    // cover the controls in this single, 24-point row.
    override var hasHorizontalScroller: Bool {
      get { false }
      set {}
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      horizontalScrollElasticity = .automatic
      verticalScrollElasticity = .none
      let flow = NSCollectionViewFlowLayout()
      flow.scrollDirection = .horizontal
      flow.minimumLineSpacing = Theme.Spacing.extraSmall
      flow.minimumInteritemSpacing = 0
      flow.sectionInset = NSEdgeInsets(
        top: 0, left: Theme.Spacing.small, bottom: 0, right: Theme.Spacing.small)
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
      documents = next
      self.environment = environment
      let contentsChanged = previous?.tabs != next.tabs
      if contentsChanged {
        collection.reloadData()
      } else {
        for case let item as DocumentItem in collection.visibleItems() {
          if let index = collection.indexPath(for: item)?.item { configure(item, index) }
        }
      }
      if contentsChanged || previous?.selected != next.selected {
        pendingReveal = next.selected
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      // The collection can still have the previous viewport when its model changes.
      if contentSize.width != viewportWidth {
        viewportWidth = contentSize.width
        pendingReveal = documents?.selected
      }
      revealSelection()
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
      let title = documents.tabs[path.item].title
      let titleWidth = title.size(withAttributes: [.font: DocumentChip.font]).width
      let labelWidth = min(160, ceil(titleWidth) + 22)
      return CGSize(
        width: 2 * Theme.Spacing.small + labelWidth + Theme.Spacing.extraSmall + 14, height: 24)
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
    static let font = NSFont.preferredFont(forTextStyle: .callout)
    var open: (() -> Void)?
    var close: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    private let name = InspectorMenuButton()
    private let cross = InspectorMenuButton()
    private var tab: InspectorDocumentTab?
    private var selected = false
    private var hover = NSColor.clear
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = Self.font
      name.lineBreakMode = .byTruncatingMiddle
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
      self.selected = selected
      name.setAccessibilitySelected(selected)
      let foreground = (selected ? ThemeColor.primary : ThemeColor.mutedText).resolve(
        in: environment)
      name.contentTintColor = foreground
      cross.contentTintColor = foreground
      hover = ThemeColor.hover.resolve(in: environment)
      needsDisplay = true
    }

    override func layout() {
      super.layout()
      let leading = Theme.Spacing.small
      let width = max(0, bounds.width - 2 * leading - 14 - Theme.Spacing.extraSmall)
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      name.frame = CGRect(
        x: rtl ? bounds.width - leading - width : leading, y: 0, width: width, height: bounds.height
      )
      cross.frame = CGRect(
        x: rtl ? leading : bounds.width - leading - 14, y: floor((bounds.height - 14) / 2),
        width: 14, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard hovered || selected else { return }
      hover.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    @objc private func selectTab() { open?() }
    @objc private func closeTab() { close?() }
  }

#endif
