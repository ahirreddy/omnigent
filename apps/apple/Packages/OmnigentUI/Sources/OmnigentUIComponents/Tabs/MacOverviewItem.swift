#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacOverviewItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("tab-overview-item")
    private(set) var rowID: MacTabOverviewRow.ID?
    private struct Display: Equatable {
      let row: MacTabOverviewRow
      let selected: Bool
      let canReopen: Bool
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let theme: OmnigentTheme
      let active: Bool
      let reduceMotion: Bool
    }
    private var display: Display?
    let card = MacOverviewCard()

    override func loadView() { view = card }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      let next = Display(
        row: row, selected: row.id == selected.map(MacTabOverviewRow.ID.tab), canReopen: canReopen,
        scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
        theme: environment.omnigentTheme,
        active: environment.appearsActive && environment.windowIsActive,
        reduceMotion: environment.accessibilityReduceMotion)
      guard display != next else { return }
      display = next
      if row.id != rowID { card.resetSwipe() }
      rowID = row.id
      card.show(row, selected: selected, canReopen: canReopen, environment: environment)
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      rowID = nil
      display = nil
      card.clear()
    }
  }

  final class MacOverviewCard: NSView, NSGestureRecognizerDelegate {
    private let icon = MacTabFaceIcon()
    private let auxiliaryIcon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let pin = NSImageView()
    private let check = NSImageView()
    private let status = MacTabStatusViews()
    private let close = NSButton()
    private var acceptsPress = false
    private var closable = false
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var revealed = false
    private var fullRow = false
    var activate: () -> Void = {}
    var closeTab: () -> Void = {}
    var tabMenu: () -> NSMenu? = { nil }

    @objc var drawnText: String { name.stringValue + "\t" + detail.stringValue }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.lineBreakMode = .byTruncatingTail
      detail.lineBreakMode = .byTruncatingTail
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.textColor = .secondaryLabelColor
      pin.image = MacTabFaceView.symbol("pin.fill", size: 10)
      pin.contentTintColor = .secondaryLabelColor
      check.image = MacTabFaceView.symbol("checkmark", size: 12)
      close.image = MacTabFaceView.symbol("xmark", size: 10, weight: .semibold)
      close.isBordered = false
      close.title = ""
      close.imagePosition = .imageOnly
      close.target = self
      close.action = #selector(closePressed)
      close.toolTip = String(localized: "Close Tab")
      for child in [icon, auxiliaryIcon, name, detail, pin, check, status.image] {
        child.setAccessibilityElement(false)
        addSubview(child)
      }
      addSubview(close)
      let click = NSClickGestureRecognizer(target: self, action: #selector(pressed))
      click.delaysPrimaryMouseButtonEvents = false
      click.delegate = self
      addGestureRecognizer(click)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: MacTabOverviewRow, selected: String?, canReopen: Bool, environment: NativeViewContext
    ) {
      var symbol: String?
      var badge: TabStatus = .none
      var isPinned = false
      var isSelected = false
      var heading = false
      closable = false
      fullRow = false
      acceptsPress = true
      detail.stringValue = ""
      switch row {
      case .tab(let tab):
        fullRow = true
        isSelected = tab.id == selected
        isPinned = tab.isPinned
        badge = tab.status
        closable = tab.isClosable
        detail.stringValue = TabOverviewSheet.detail(tab)
        icon.show(tab, selected: isSelected, environment: environment)
        close.setAccessibilityIdentifier("tab-overview-close-\(tab.id)")
        close.setAccessibilityLabel("Close \(tab.displayTitle)")
      case .newTab: symbol = "plus"
      case .reopen: symbol = "arrow.uturn.backward"
      case .closed(let tab):
        symbol = tab.kind.systemImage
        acceptsPress = canReopen
      case .heading:
        heading = true
        acceptsPress = false
      }
      name.stringValue = row.title
      name.font =
        heading ? .preferredFont(forTextStyle: .headline) : .preferredFont(forTextStyle: .body)
      name.textColor = heading ? .secondaryLabelColor : .labelColor
      auxiliaryIcon.isHidden = symbol == nil
      if let symbol { auxiliaryIcon.image = MacTabFaceView.symbol(symbol, size: 13) }
      icon.isHidden = !fullRow
      detail.isHidden = !fullRow
      pin.isHidden = !isPinned
      check.isHidden = !isSelected
      status.show(badge, in: self, environment: environment)
      setAccessibilityCustomActions(closable ? [closeAction] : [])
      refreshClose()
      setAccessibilityIdentifier(row.identifier)
      setAccessibilityRole(
        heading ? .init(rawValue: "AXHeading") : acceptsPress ? .button : .staticText)
      setAccessibilityLabel(
        [row.title, fullRow ? detail.stringValue : nil, isPinned ? "Pinned" : nil]
          .compactMap(\.self).joined(separator: ", "))
      setAccessibilitySelected(isSelected)
      needsLayout = true
    }

    func clear() {
      activate = {}
      closeTab = {}
      tabMenu = { nil }
      hovered = false
      resetSwipe()
      status.show(.none, in: self, environment: .init())
    }

    func revealClose(_ reveal: Bool) {
      guard closable, revealed != reveal else { return }
      revealed = reveal
      refreshClose()
    }

    func resetSwipe() {
      revealed = false
      refreshClose()
    }

    private func refreshClose() {
      let hidden = !closable || !(hovered || revealed)
      if close.isHidden != hidden {
        close.isHidden = hidden
        needsLayout = true
      }
    }

    @objc private func pressed() { if acceptsPress { activate() } }
    @objc private func closePressed() { if closable { closeTab() } }

    override func accessibilityPerformPress() -> Bool {
      guard acceptsPress else { return false }
      activate()
      return true
    }

    private lazy var closeAction = NSAccessibilityCustomAction(name: String(localized: "Close Tab"))
    { [weak self] in
      guard let self, self.closable else { return false }
      self.closeTab()
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { tabMenu() ?? super.menu(for: event) }

    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      acceptsPress
        && (close.isHidden || !close.frame.contains(convert(event.locationInWindow, from: nil)))
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      tracking = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      refreshClose()
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      refreshClose()
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat, _ offset: CGFloat = 0)
        -> NSRect
      {
        NSRect(
          x: rtl ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2 + offset),
          width: width, height: height)
      }
      let iconSize = Theme.Control.icon
      icon.frame = slot(8, iconSize, iconSize)
      auxiliaryIcon.frame = icon.frame
      let leading = !fullRow && auxiliaryIcon.isHidden ? 8 : 8 + iconSize + Theme.Spacing.medium
      var trailing = bounds.width - 8
      for (view, size) in [
        (close as NSView, CGFloat(22)), (check, 14), (status.image, status.width), (pin, 12),
      ] {
        if view === status.image {
          if size > 0 {
            trailing -= size
            status.layout(in: slot(trailing, size, size))
            trailing -= 6
          }
        } else if !view.isHidden {
          trailing -= size
          view.frame = slot(trailing, size, size)
          trailing -= 6
        }
      }
      let width = max(0, trailing - leading)
      let nameHeight = name.intrinsicContentSize.height
      let detailHeight = detail.intrinsicContentSize.height
      name.frame = slot(leading, width, nameHeight, fullRow ? (detailHeight + 2) / 2 : 0)
      if fullRow { detail.frame = slot(leading, width, detailHeight, -(nameHeight + 2) / 2) }
    }
  }
#endif
