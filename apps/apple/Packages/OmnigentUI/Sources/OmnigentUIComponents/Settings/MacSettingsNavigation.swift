#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Categories navigate as the selection moves. A search result opens only on activation.
  struct MacSettingsNavigation: NativeControlConfiguration {
    enum Row: Equatable {
      case category(String, symbol: String)
      case result(SettingsSearchEntry)

      var identifier: String {
        switch self {
        case .category(let title, _): "settings-category-\(title)"
        case .result(let entry): "settings-search-result-\(entry.id)"
        }
      }

      var title: String {
        switch self {
        case .category(let title, _): title
        case .result(let entry): entry.title
        }
      }
    }

    let rows: [Row]
    let query: String
    let shownCategory: String?
    let back: @MainActor () -> Void
    let search: MacSearchField?
    let activate: @MainActor (Row) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = MacSettingsSidebarView
    func makeControl(context: Context) -> MacSettingsSidebarView {
      MacSettingsSidebarView(listView: context.coordinator.list)
    }

    func refresh(_ view: MacSettingsSidebarView, context: Context) {
      view.apply(self, environment: context.environment)
      context.coordinator.apply(self, environment: context.environment)
    }

    @MainActor
    final class Coordinator {
      let list = NativeListView<Int, String>(
        style: .plain, scrolls: true, rowHeight: .fixed(Theme.Control.sidebarRow))
      private var model: MacSettingsNavigation?
      private var rowsByID: [String: Row] = [:]
      private var style: MacSettingsNavigationStyle?

      init() {
        list.selectionMode = .single(allowsEmpty: true)
        list.highlightStyle = .none
        list.activationPolicy = .singleClick
        list.activatesOnReturn = true
        list.activatesOnSpace = true
        list.preserveScrollAnchor = true
        list.reuseID = { _ in "settings-navigation-cell" }
        list.makeRow = { [weak self] _ in
          let cell = MacSettingsNavigationCell(frame: .zero)
          cell.activate = { [weak self, weak cell] in self?.press(cell) == true }
          return cell
        }
        list.configureRow = { [weak self] view, id, state in
          guard let self, let row = rowsByID[id], let style,
            let cell = view as? MacSettingsNavigationCell
          else { return }
          cell.show(row, selected: state.isSelected, style: style)
        }
        list.typeSelectString = { [weak self] id in self?.rowsByID[id]?.title }
        list.onSelectionChanged = { [weak self] next in
          guard let self, model?.query.isEmpty == true, style?.enabled == true,
            let id = next.first, let row = rowsByID[id]
          else { return }
          model?.activate(row)
        }
        list.onActivate = { [weak self] id, activation in
          guard let self, style?.enabled == true, let row = rowsByID[id] else { return }
          if activation.trigger == .keyboard, activation.commandModifier { return }
          model?.activate(row)
        }
      }

      func apply(_ next: MacSettingsNavigation, environment: NativeViewContext) {
        let previous = model
        let previousRows = previous?.rows ?? []
        let previousSelection = list.selection.first
        let nextStyle = MacSettingsNavigationStyle(environment)
        let rowsChanged = previousRows != next.rows
        let queryChanged = previous?.query != next.query
        let modeChanged = previous == nil || previous?.query.isEmpty != next.query.isEmpty
        let styleChanged = style != nextStyle
        model = next
        style = nextStyle
        rowsByID = Dictionary(
          next.rows.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        list.isEnabled = nextStyle.enabled

        if modeChanged {
          list.rowHeight = .fixed(next.query.isEmpty ? Theme.Control.sidebarRow : 40)
          let label =
            next.query.isEmpty
            ? String(localized: "Settings categories") : String(localized: "Search results")
          list.tableView.setAccessibilityLabel(label)
          list.tableView.setAccessibilityIdentifier(
            next.query.isEmpty ? "settings-categories" : "settings-search-results")
        }
        if modeChanged || rowsChanged {
          list.preserveScrollAnchor = !queryChanged
          list.apply(rows: next.rows.map(\.identifier), forceReload: modeChanged)
        } else if styleChanged {
          list.reconfigureVisible()
        }
        if queryChanged { list.scrollToTop() }

        let wanted =
          next.query.isEmpty
          ? next.shownCategory.map { "settings-category-\($0)" } : previousSelection
        let nextSelection: Set<String> = wanted.flatMap { rowsByID[$0] != nil ? [$0] : nil } ?? []
        list.setSelection(nextSelection)
        if next.query.isEmpty, previous?.shownCategory != next.shownCategory,
          let id = nextSelection.first
        {
          list.reveal(id)
        }
      }

      private func press(_ cell: MacSettingsNavigationCell?) -> Bool {
        guard let cell, let model, style?.enabled == true else { return false }
        let index = list.tableView.row(for: cell)
        guard model.rows.indices.contains(index),
          model.rows[index].identifier == cell.accessibilityIdentifier()
        else { return false }
        model.activate(model.rows[index])
        return true
      }
    }
  }

  // MARK: - MacSettingsNavigationCell

  struct MacSettingsNavigationStyle: Equatable {
    let selection: MacSidebarRowHighlight
    let hover: MacSidebarRowHighlight
    let selectedHover: MacSidebarRowHighlight
    let rightToLeft: Bool
    let enabled: Bool

    init(_ environment: NativeViewContext) {
      selection = MacSidebarRowHighlight(selected: true, hovered: false, in: environment)
      hover = MacSidebarRowHighlight(selected: false, hovered: true, in: environment)
      selectedHover = MacSidebarRowHighlight(selected: true, hovered: true, in: environment)
      rightToLeft = environment.layoutDirection == .rightToLeft
      enabled = environment.isEnabled
    }
  }

  final class MacSettingsNavigationCell: NSTableCellView {
    var activate: (() -> Bool)?
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let keys = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private var content: MacSettingsNavigation.Row?
    private var style: MacSettingsNavigationStyle?
    private var selected = false
    private var hovered = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      title.font = .preferredFont(forTextStyle: .callout, options: [:])
      detail.font = .preferredFont(forTextStyle: .caption1, options: [:])
      keys.font = .monospacedSystemFont(
        ofSize: detail.font?.pointSize ?? NSFont.smallSystemFontSize, weight: .regular)
      detail.textColor = .secondaryLabelColor
      keys.textColor = .secondaryLabelColor
      for label in [title, detail, keys] {
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
      }
      symbol.setAccessibilityElement(false)
      addSubview(symbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: MacSettingsNavigation.Row, selected: Bool, style: MacSettingsNavigationStyle) {
      let changed = self.style != style
      self.style = style
      if self.selected != selected || changed {
        self.selected = selected
        setAccessibilitySelected(selected)
        setAccessibilityEnabled(style.enabled)
        needsDisplay = true
      }
      if changed {
        let alignment: NSTextAlignment = style.rightToLeft ? .right : .left
        title.alignment = alignment
        detail.alignment = alignment
        keys.alignment = style.rightToLeft ? .left : .right
        needsLayout = true
      }
      guard content != row else { return }
      content = row
      title.stringValue = row.title
      switch row {
      case .category(let name, let image):
        symbol.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
        symbol.isHidden = false
        detail.isHidden = true
        keys.isHidden = true
        setAccessibilityLabel(name)
      case .result(let entry):
        symbol.isHidden = true
        detail.isHidden = false
        detail.stringValue = entry.location
        keys.stringValue = entry.keys ?? ""
        keys.isHidden = entry.keys == nil
        setAccessibilityLabel(
          [entry.title, entry.location, entry.keys].compactMap { $0 }.joined(separator: ", "))
      }
      setAccessibilityIdentifier(row.identifier)
      needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool { activate?() == true }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.large
      let available = max(0, bounds.width - 2 * inset)
      let titleHeight = ceil(title.intrinsicContentSize.height)
      func place(
        _ view: NSView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
      ) {
        view.frame = NSRect(
          x: style?.rightToLeft == true ? bounds.width - start - width : start,
          y: top, width: width, height: height)
      }
      if !symbol.isHidden {
        let icon: CGFloat = 16
        place(symbol, inset, (bounds.height - icon) / 2, icon, icon)
        let offset = icon + Theme.Spacing.small
        place(
          title, inset + offset, (bounds.height - titleHeight) / 2, max(0, available - offset),
          titleHeight)
      } else {
        let captionHeight = ceil(detail.intrinsicContentSize.height)
        let top = floor((bounds.height - titleHeight - 1 - captionHeight) / 2)
        let keyWidth =
          keys.isHidden ? 0 : min(ceil(keys.cell?.cellSize.width ?? 0), available * 0.5)
        let textWidth = max(0, available - keyWidth - (keyWidth > 0 ? Theme.Spacing.small : 0))
        place(title, inset, top, textWidth, titleHeight)
        place(keys, inset + available - keyWidth, top, keyWidth, titleHeight)
        place(detail, inset, top + titleHeight + 1, available, captionHeight)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let style, selected || hovered else { return }
      let highlight = selected ? (hovered ? style.selectedHover : style.selection) : style.hover
      highlight.draw(in: bounds.insetBy(dx: -Theme.Spacing.medium, dy: 0), box: nil, indent: 0)
    }

    override func updateTrackingAreas() {
      if let tracking { removeTrackingArea(tracking) }
      super.updateTrackingAreas()
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  // MARK: - MacSettingsSidebarView

  final class MacSettingsSidebarView: NSView {
    private let back = NSButton(title: "", target: nil, action: nil)
    private let heading = NSTextField(labelWithString: "")
    private let listView: NSView
    private var field: MacSearchField.Field?
    private var searchCoordinator: MacSearchField.Coordinator?
    private var empty: NSStackView?
    private var emptyTitle: NSTextField?
    private var emptyHint: NSTextField?
    private var query = ""
    private var locale: Locale?
    private var rightToLeft = false
    private var onBack: (@MainActor () -> Void)?

    override var isFlipped: Bool { true }

    init(listView: NSView) {
      self.listView = listView
      super.init(frame: .zero)
      back.target = self
      back.action = #selector(goBack)
      back.isBordered = false
      back.contentTintColor = .secondaryLabelColor
      back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
      back.setAccessibilityIdentifier("settings-back")
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      addSubview(back)
      addSubview(heading)
      addSubview(listView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func apply(_ navigation: MacSettingsNavigation, environment: NativeViewContext) {
      onBack = navigation.back
      let rtl = environment.layoutDirection == .rightToLeft
      let relabel = locale != environment.locale
      if relabel || rightToLeft != rtl {
        locale = environment.locale
        rightToLeft = rtl
        back.title = String(localized: "Back", locale: environment.locale)
        back.toolTip = String(localized: "Back (Esc)", locale: environment.locale)
        back.imagePosition = rtl ? .imageRight : .imageLeft
        heading.stringValue = String(localized: "Settings", locale: environment.locale)
        needsLayout = true
      }
      if back.isEnabled != environment.isEnabled { back.isEnabled = environment.isEnabled }
      if let search = navigation.search {
        if field == nil {
          let coordinator = search.makeCoordinator()
          let newField = search.makeField(coordinator: coordinator)
          searchCoordinator = coordinator
          field = newField
          addSubview(newField)
          needsLayout = true
        }
        if let field, let searchCoordinator {
          if field.isEnabled != environment.isEnabled { field.isEnabled = environment.isEnabled }
          search.update(field, coordinator: searchCoordinator)
        }
      } else if let field {
        field.removeFromSuperview()
        self.field = nil
        searchCoordinator = nil
        needsLayout = true
      }
      query = navigation.query
      if !query.isEmpty && navigation.rows.isEmpty {
        showEmpty(query, locale: environment.locale)
      } else if let empty {
        empty.removeFromSuperview()
        self.empty = nil
        emptyTitle = nil
        emptyHint = nil
        listView.isHidden = false
      }
    }

    private func showEmpty(_ query: String, locale: Locale) {
      if empty == nil {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.setAccessibilityElement(false)
        let title = NSTextField(wrappingLabelWithString: "")
        title.font = .preferredFont(forTextStyle: .headline)
        title.alignment = .center
        let hint = NSTextField(wrappingLabelWithString: "")
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, title, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Theme.Spacing.small
        addSubview(stack)
        listView.isHidden = true
        emptyTitle = title
        emptyHint = hint
        empty = stack
      }
      let title = String(localized: "No Results for “\(query)”", locale: locale)
      let hint = String(localized: "Check the spelling or try a new search.", locale: locale)
      if emptyHint?.stringValue != hint { emptyHint?.stringValue = hint }
      if emptyTitle?.stringValue != title {
        emptyTitle?.stringValue = title
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.large
      let width = max(0, bounds.width - 2 * inset)
      let gap = Theme.Spacing.medium
      var top = Theme.Spacing.small
      for control in [back as NSView, heading] {
        let size = control.intrinsicContentSize
        let controlWidth = min(width, ceil(size.width))
        control.frame = NSRect(
          x: rightToLeft ? bounds.width - inset - controlWidth : inset, y: top, width: controlWidth,
          height: ceil(size.height))
        top = control.frame.maxY + gap
      }
      if let field {
        field.frame = NSRect(
          x: inset, y: top, width: width, height: ceil(field.intrinsicContentSize.height))
        top = field.frame.maxY + gap
      }
      top += Theme.Spacing.small - gap
      let body = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
      listView.frame = body
      if let empty, let emptyTitle {
        if emptyTitle.preferredMaxLayoutWidth != width {
          emptyTitle.preferredMaxLayoutWidth = width
          emptyHint?.preferredMaxLayoutWidth = width
        }
        let height = min(body.height, ceil(empty.fittingSize.height))
        empty.frame = NSRect(
          x: inset, y: floor(body.midY - height / 2), width: width, height: height)
      }
    }

    @objc private func goBack() { onBack?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
      let close = flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w"
      let escape = flags.isEmpty && event.keyCode == 53 && query.isEmpty
      if close || escape, back.isEnabled, !isHiddenOrHasHiddenAncestor,
        unsafe window?.attachedSheet == nil
      {
        goBack()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }

  // MARK: - MacServerSettingsNavigation

  struct MacServerSettingsNavigation: NativeControlConfiguration {
    let panes: [ServerSettingsPane]
    let selectedPane: ServerSettingsPane?
    let selectPane: (ServerSettingsPane) -> Void
    let servers: [ServerChoice]
    @NativeValue var selectedServer: String?

    typealias Coordinator = Void
    typealias Control = ServerNavigationColumn
    func makeControl(context: Context) -> ServerNavigationColumn { ServerNavigationColumn() }

    func refresh(_ view: ServerNavigationColumn, context: Context) {
      view.apply(self, environment: context.environment)
    }
  }

  final class ServerNavigationColumn: NSView {
    private enum Section: Hashable {
      case general, customize, admin, archived
    }

    private enum Row: Hashable {
      case pane(ServerSettingsPane)
      case gap
    }

    private let list = NativeListView<Section, Row>(
      style: .plain, scrolls: true,
      rowHeight: .measured(estimated: Theme.Control.sidebarRow) { row, _ in
        row == .gap ? Theme.Spacing.medium : Theme.Control.sidebarRow
      })
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var navigation: MacServerSettingsNavigation?
    private var style: MacSettingsNavigationStyle?
    private var locale: Locale?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      picker.setAccessibilityIdentifier("server-settings-picker")
      picker.cell?.setAccessibilityIdentifier("server-settings-picker")
      picker.target = self
      picker.action = #selector(changeServer)
      configureList()
      addSubview(picker)
      addSubview(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureList() {
      list.headerHeight = Theme.Control.sidebarRow
      list.selectionMode = .single(allowsEmpty: true)
      list.highlightStyle = .none
      list.floatsGroupRows = false
      list.canSelect = {
        if case .pane = $0 { return true }
        return false
      }
      list.typeSelectString = {
        if case .pane(let pane) = $0 { return pane.title }
        return nil
      }
      list.reuseID = { $0 == .gap ? "server-settings-gap" : "server-settings-cell" }
      list.makeRow = { key in
        key == "server-settings-gap" ? NSView(frame: .zero) : MacSettingsNavigationCell(frame: .zero)
      }
      list.configureRow = { [weak self] view, row, state in
        guard let self, case .pane(let pane) = row, let style,
          let cell = view as? MacSettingsNavigationCell
        else { return }
        cell.activate = { [weak self] in
          guard let self, self.style?.enabled == true, self.navigation?.panes.contains(pane) == true
          else { return false }
          self.navigation?.selectPane(pane)
          return true
        }
        cell.show(
          .category(pane.title, symbol: pane.systemImage), selected: state.isSelected, style: style)
        cell.setAccessibilityIdentifier("server-settings-pane-\(pane.rawValue)")
      }
      list.onSelectionChanged = { [weak self] next in
        guard let self, style?.enabled == true, case .pane(let pane) = next.first else { return }
        navigation?.selectPane(pane)
      }
      list.tableView.setAccessibilityIdentifier("server-settings-panes")
    }

    func apply(_ next: MacServerSettingsNavigation, environment: NativeViewContext) {
      let previous = navigation
      navigation = next
      let relabel = locale != environment.locale
      locale = environment.locale
      if relabel {
        let label = String(localized: "Server", locale: environment.locale)
        picker.setAccessibilityLabel(label)
        picker.cell?.setAccessibilityLabel(label)
        list.tableView.setAccessibilityLabel(
          String(localized: "Server settings panes", locale: environment.locale))
      }
      if previous?.servers != next.servers {
        picker.removeAllItems()
        for server in next.servers {
          let item = NSMenuItem(title: server.name, action: nil, keyEquivalent: "")
          item.representedObject = server.id
          picker.menu?.addItem(item)
        }
        needsLayout = true
      }
      if picker.selectedItem?.representedObject as? String != next.selectedServer {
        picker.select(
          picker.itemArray.first { $0.representedObject as? String == next.selectedServer })
      }
      picker.isEnabled = environment.isEnabled
      let nextStyle = MacSettingsNavigationStyle(environment)
      let restyle = style != nextStyle
      style = nextStyle
      list.isEnabled = nextStyle.enabled
      if previous?.panes != next.panes || relabel {
        list.apply(sections: sections(for: next.panes, locale: environment.locale), forceReload: true)
      } else if restyle {
        list.reconfigureVisible()
      }
      let target: Set<Row> = next.selectedPane.map { [.pane($0)] } ?? []
      let selectionChanged = list.selection != target
      list.setSelection(target)
      if selectionChanged, let pane = next.selectedPane { list.reveal(.pane(pane)) }
    }

    private func sections(for panes: [ServerSettingsPane], locale: Locale)
      -> [NativeListSection<Section, Row>]
    {
      let groups = ServerPaneSections(panes)
      var result: [NativeListSection<Section, Row>] = []
      if !groups.general.isEmpty {
        result.append(NativeListSection(id: .general, rows: groups.general.map(Row.pane)))
      }
      if !groups.customize.isEmpty {
        result.append(
          NativeListSection(
            id: .customize, header: .title(String(localized: "Customize", locale: locale)),
            rows: groups.customize.map(Row.pane)))
      }
      if !groups.admin.isEmpty {
        result.append(
          NativeListSection(
            id: .admin, header: .title(String(localized: "Admin", locale: locale)),
            rows: groups.admin.map(Row.pane)))
      }
      if groups.hasArchived {
        let rows: [Row] = result.isEmpty ? [.pane(.archived)] : [.gap, .pane(.archived)]
        result.append(NativeListSection(id: .archived, rows: rows))
      }
      return result
    }

    override func layout() {
      super.layout()
      let gap = Theme.Spacing.medium
      let size = picker.intrinsicContentSize
      let width = min(ceil(size.width), max(0, bounds.width - 2 * gap))
      picker.frame = NSRect(
        x: floor((bounds.width - width) / 2), y: gap, width: width, height: ceil(size.height))
      let top = picker.frame.maxY + gap
      list.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }

    @objc private func changeServer() {
      guard let id = picker.selectedItem?.representedObject as? String else { return }
      navigation?.selectedServer = id
    }
  }
#endif
