#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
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

  // MARK: - MacInspectorResourceCell

  struct MacInspectorResourceGeometry: Equatable {
    static let font = NSFont.preferredFont(forTextStyle: .body)
    let title: CGRect
    let summary: CGRect
    let disclosure: CGRect
    let symbol: CGRect
    let height: CGFloat

    init(_ header: MacInspectorResourceHeader, width: CGFloat, rtl: Bool) {
      let inset = Theme.Spacing.small
      let glyph: CGFloat = header.action.hasButton ? 13 : 0
      let symbolStart = inset + (glyph == 0 ? 0 : glyph + Theme.Spacing.extraSmall)
      let symbolWidth: CGFloat = header.activitySymbol == nil ? 0 : ceil(header.font.pointSize) + 2
      let start = symbolStart + (symbolWidth == 0 ? 0 : symbolWidth + Theme.Spacing.extraSmall)
      let available = max(1, width - start - inset)
      let gap = Theme.Spacing.small
      let titleWidth = min(
        ceil(header.title.size(withAttributes: [.font: header.font]).width) + 4,
        header.summary.isEmpty ? available : max(1, floor(available * 0.55)))
      let summaryWidth = max(1, available - titleWidth - gap)
      func measured(_ string: String, width: CGFloat) -> CGFloat {
        let rect = string.boundingRect(
          with: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: header.font])
        return ceil(max(rect.height, header.font.ascender - header.font.descender)) + 1
      }
      let titleHeight = measured(header.title, width: titleWidth)
      let summaryHeight = measured(header.summary, width: summaryWidth)
      let content = max(titleHeight, summaryHeight)
      let rowHeight: CGFloat
      if case .session = header.action {
        rowHeight = max(37, content + 2 * inset)
      } else {
        rowHeight = content + 2 * inset
      }
      height = rowHeight
      func frame(_ left: CGFloat, _ column: CGFloat, _ textHeight: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? width - left - column : left, y: floor((rowHeight - textHeight) / 2),
          width: column, height: textHeight)
      }
      title = frame(start, titleWidth, titleHeight)
      summary = frame(start + titleWidth + gap, summaryWidth, summaryHeight)
      disclosure = frame(inset, glyph, content)
      symbol = frame(symbolStart, symbolWidth, content)
    }
  }

  final class MacInspectorResourceCell: NSView {
    private let titleField = NSTextFieldCell(textCell: "")
    private let summaryField = NSTextFieldCell(textCell: "")
    private let activityIcon = NSImageCell(imageCell: nil)
    private let chevron = NSImageCell(imageCell: nil)
    private var header: MacInspectorResourceHeader?
    private var rtl = false
    private var activate: ((String) -> Void)?
    private static var symbols: [String: NSImage] = [:]
    let button = MacInspectorResourceButton()
    var showsSeparator = false {
      didSet { if showsSeparator != oldValue { needsDisplay = true } }
    }
    var geometry: MacInspectorResourceGeometry? {
      didSet { if geometry != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      for field in [titleField, summaryField] {
        field.wraps = true
        field.lineBreakMode = .byWordWrapping
      }
      titleField.textColor = .labelColor
      summaryField.textColor = .secondaryLabelColor
      activityIcon.imageScaling = .scaleProportionallyDown
      chevron.imageScaling = .scaleProportionallyDown
      button.title = ""
      button.isBordered = false
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.button)
      button.target = self
      button.action = #selector(pressed)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: MacInspectorResourceHeader, rtl: Bool, activate: @escaping (String) -> Void) {
      self.activate = activate
      guard header != next || self.rtl != rtl else { return }
      button.cancelPress()
      header = next
      self.rtl = rtl
      titleField.font = next.font
      summaryField.font = next.font
      titleField.stringValue = next.title
      summaryField.stringValue = next.summary
      titleField.alignment = rtl ? .right : .left
      summaryField.alignment = rtl ? .left : .right
      let label = [next.title, next.summary].filter { !$0.isEmpty }.joined(separator: ", ")
      let disabledLink = next.action.hasButton && !next.action.isEnabled
      titleField.textColor = disabledLink ? .disabledControlTextColor : .labelColor
      summaryField.textColor = disabledLink ? .disabledControlTextColor : .secondaryLabelColor
      activityIcon.image = next.activitySymbol.flatMap { Self.image(named: $0) }
      setAccessibilityIdentifier(next.activitySymbol == nil ? "" : "activity-\(next.id)")
      configureButton(next, label: label, rtl: rtl)
      needsDisplay = true
    }

    private func configureButton(_ next: MacInspectorResourceHeader, label: String, rtl: Bool) {
      var symbol: String?
      var disclosureValue: String?
      var hint: String?
      switch next.action {
      case .none: break
      case .disclosure(let expanded):
        disclosureValue = expanded ? "Expanded" : "Collapsed"
        symbol = expanded ? "chevron.down" : rtl ? "chevron.left" : "chevron.right"
      case .session:
        symbol = "arrow.triangle.branch"
        hint = "Opens the subagent session"
      }
      chevron.image = symbol.flatMap { Self.image(named: $0) }
      let enabled = next.action.isEnabled
      if next.action.hasButton {
        button.rowAction = next.action
        button.rtl = rtl
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(disclosureValue)
        button.setAccessibilityHelp(hint)
        let identifier =
          next.activitySymbol == nil ? "inspector-section-\(next.id)" : "activity-toggle-\(next.id)"
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityLabel(label)
        button.cell?.setAccessibilityValue(disclosureValue)
        if !subviews.contains(button) { addSubview(button) }
      } else {
        button.removeFromSuperview()
      }
      button.isEnabled = enabled
      setAccessibilityElement(!next.action.hasButton)
      setAccessibilityRole(next.action.hasButton ? .group : .staticText)
      setAccessibilityLabel(next.action.hasButton ? nil : label)
    }

    private static func image(named name: String) -> NSImage? {
      if let cached = symbols[name] { return cached }
      let isChevron = name.hasPrefix("chevron.")
      let config = NSImage.SymbolConfiguration(
        pointSize: isChevron ? 9 : MacInspectorResourceGeometry.font.pointSize,
        weight: isChevron ? .semibold : .regular
      ).applying(.init(paletteColors: [.secondaryLabelColor]))
      let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
      symbols[name] = image
      return image
    }

    @objc private func pressed() {
      guard let header, header.action.isEnabled else { return }
      switch header.action {
      case .disclosure: activate?(header.id)
      case .session(let destination, _):
        if let destination { activate?(destination) }
      case .none: break
      }
    }

    override func layout() {
      super.layout()
      button.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let geometry else { return }
      titleField.draw(withFrame: geometry.title, in: self)
      summaryField.draw(withFrame: geometry.summary, in: self)
      if activityIcon.image != nil { activityIcon.draw(withFrame: geometry.symbol, in: self) }
      if chevron.image != nil { chevron.draw(withFrame: geometry.disclosure, in: self) }
      if showsSeparator {
        let line = convertFromBacking(NSSize(width: 1, height: 1)).height
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(CGRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line))
      }
    }
  }

  final class MacInspectorResourceButton: MacPressButton {
    var rowAction = MacInspectorResourceHeader.Action.none
    var rtl = false

    override func keyDown(with event: NSEvent) {
      guard case .disclosure(let open) = rowAction,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.keyCode == 123 || event.keyCode == 124
      else {
        super.keyDown(with: event)
        return
      }
      if open != (event.keyCode == (rtl ? 123 : 124)) { performClick(nil) }
    }
  }

  // MARK: - MacInspectorResourceColumn

  /// The form owns scrolling. Resource changes update the affected header and keep its button.
  final class MacInspectorResourceColumn: NSView {
    private var headers: [MacInspectorResourceHeader] = []
    private var cells: [MacInspectorResourceCell] = []
    private var direction: InterfaceDirection = .leftToRight
    private var activate: ((String) -> Void)?
    private var measured: [CGFloat: Layout] = [:]
    private struct Layout {
      var rows: [MacInspectorResourceGeometry]
      var height: CGFloat
    }
    override var isFlipped: Bool { true }

    func show(
      _ next: [MacInspectorResourceHeader], direction: InterfaceDirection,
      activate: @escaping (String) -> Void
    ) {
      self.activate = activate
      guard headers != next || self.direction != direction else { return }
      if self.direction == direction, headers.count == next.count,
        zip(headers, next).allSatisfy({
          $0.id == $1.id && $0.action.hasButton == $1.action.hasButton
        })
      {
        for index in next.indices where next[index] != headers[index] {
          let header = next[index]
          cells[index].show(header, rtl: direction == .rightToLeft) { [weak self] id in
            self?.activate?(id)
          }
          for cacheIndex in measured.indices {
            let width = measured.keys[cacheIndex]
            let row = MacInspectorResourceGeometry(
              header, width: width, rtl: direction == .rightToLeft)
            let difference = row.height - measured.values[cacheIndex].rows[index].height
            measured.values[cacheIndex].rows[index] = row
            measured.values[cacheIndex].height += difference
          }
        }
        headers = next
        needsLayout = true
        return
      }
      self.direction = direction
      var previous = Dictionary(
        zip(headers.map(\.id), cells), uniquingKeysWith: { first, _ in first })
      headers = next
      let rows = next.enumerated().map { index, header in
        let existing = previous.removeValue(forKey: header.id)
        let cell = existing ?? MacInspectorResourceCell()
        cell.showsSeparator = index + 1 < next.count
        cell.show(header, rtl: direction == .rightToLeft) { [weak self] id in self?.activate?(id) }
        if existing == nil { addSubview(cell) }
        return cell
      }
      for cell in previous.values { cell.removeFromSuperview() }
      cells = rows
      let accessible: [NSView] = zip(headers, cells).map { $0.action.hasButton ? $1.button : $1 }
      setAccessibilityChildren(accessible)
      setAccessibilityChildrenInNavigationOrder(accessible)
      measured.removeAll(keepingCapacity: true)
      needsLayout = true
    }

    func height(at width: CGFloat) -> CGFloat { layout(at: width).height }

    private func layout(at width: CGFloat) -> Layout {
      if let cached = measured[width] { return cached }
      let rows = headers.map {
        MacInspectorResourceGeometry($0, width: width, rtl: direction == .rightToLeft)
      }
      let result = Layout(rows: rows, height: rows.reduce(0) { $0 + $1.height })
      if measured.count >= 3 { measured.removeAll(keepingCapacity: true) }
      measured[width] = result
      return result
    }

    override func layout() {
      super.layout()
      let layout = layout(at: bounds.width)
      var top: CGFloat = 0
      for (cell, row) in zip(cells, layout.rows) {
        cell.frame = CGRect(x: 0, y: top, width: bounds.width, height: row.height)
        cell.geometry = row
        top += row.height
      }
    }
  }

  // MARK: - MacInspectorResourceList

  struct MacInspectorResourceList {
    let sections: [SessionInspectorResource]
    let expanded: Set<String>
    let font: NSFont

    enum Block {
      case headers(String?, [MacInspectorResourceHeader])
      case details(EventSection)
    }

    /// A header keeps its native button when it opens. Only the rows after it move below its detail view.
    var blocks: [Block] {
      var result: [Block] = []
      var headers: [MacInspectorResourceHeader] = []
      var previous: String?
      for resource in sections {
        let section = resource.section
        let open = !section.details.isEmpty && expanded.contains(section.id)
        headers.append(
          .init(
            id: section.id, title: section.title, summary: section.summary,
            action: section.details.isEmpty ? .none : .disclosure(expanded: open), font: font,
            activitySymbol: resource.activitySymbol))
        if open {
          result.append(.headers(previous, headers))
          result.append(.details(section))
          headers = []
          previous = section.id
        }
      }
      if !headers.isEmpty { result.append(.headers(previous, headers)) }
      return result
    }
  }

  struct MacInspectorResourceHeader: Equatable {
    let id: String
    let title: String
    let summary: String
    enum Action: Equatable {
      case none
      case disclosure(expanded: Bool)
      case session(destination: String?, enabled: Bool)

      var hasButton: Bool { self != .none }

      var isEnabled: Bool {
        switch self {
        case .none: false
        case .disclosure: true
        case .session(_, let enabled): enabled
        }
      }
    }
    let action: Action
    var font = MacInspectorResourceGeometry.font
    var activitySymbol: String?
  }
#endif
