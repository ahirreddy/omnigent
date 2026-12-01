#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacInboxSummaryButton: MacPressButton {
    private let face = InboxSummaryFace(frame: .zero)
    private let tile = NSView()
    private let glyph = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private var contentHeight: CGFloat = 58
    private var rtl = false
    private var selected = false
    private var selectionColor = NSColor.clear
    private var hover: NSTrackingArea?
    private var hovered = false
    private(set) var itemID: String?
    var toggle: ((String) -> Void)?
    var perform: ((String, InboxItemAction) -> Bool)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      focusRingType = .none
      target = self
      action = #selector(pressed)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.small
      tile.wantsLayer = true
      tile.addSubview(glyph)
      tile.addSubview(initials)
      addSubview(tile)
      addSubview(face)
      glyph.imageScaling = .scaleProportionallyDown
      initials.font = .systemFont(ofSize: 11, weight: .bold)
      initials.textColor = .white
      initials.alignment = .center
      for child in [tile, glyph, initials, face] { child.setAccessibilityElement(false) }
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ item: InboxItem, feed: InboxFeed, environment: EnvironmentValues, width: CGFloat) {
      if itemID != item.id { cancelPress() }
      itemID = item.id
      selected = feed.selection == item.id
      rtl = environment.layoutDirection == .rightToLeft
      selectionColor = NSColor(Theme.selection.resolve(in: environment))
      let summary = InboxSummary(item, now: feed.now ?? .now)
      face.update(summary, environment: environment)
      measure(width)
      let presentation = InboxKindTile(item: item)
      let author = item.comment?.author
      glyph.isHidden = author != nil
      initials.isHidden = author == nil
      if let author {
        initials.stringValue = AuthorAvatar.initials(author)
        tile.layer?.backgroundColor = NSColor(Color(hex: AuthorAvatar.color(for: author))).cgColor
        tile.layer?.cornerRadius = 16
      } else {
        let tone = NSColor(presentation.tone.resolve(in: environment))
        glyph.image = NSImage(systemSymbolName: presentation.symbol, accessibilityDescription: nil)
        glyph.contentTintColor = tone
        tile.layer?.backgroundColor = tone.withAlphaComponent(0.12).cgColor
        tile.layer?.cornerRadius = Theme.Radius.small
      }
      setAccessibilityIdentifier("inbox-toggle-\(item.id)")
      setAccessibilityLabel(([author].compactMap { $0 } + summary.lines).joined(separator: ", "))
      setAccessibilityValue(
        feed.expanded.contains(item.id)
          ? String(localized: "Expanded") : String(localized: "Collapsed"))
      setAccessibilitySelected(selected)
      configureActions(for: item, actions: feed.actions)
      updateBackground()
      needsLayout = true
    }

    private func configureActions(for item: InboxItem, actions: InboxActions) {
      let items = NSMenu()
      items.autoenablesItems = false
      let id = item.id
      let options = InboxItemAction.options(for: item, actions: actions)
      setAccessibilityCustomActions(
        options.map { option in
          NSAccessibilityCustomAction(name: option.title(for: item)) { [weak self] in
            guard let self, self.itemID == id else { return false }
            return self.perform?(id, option) == true
          }
        })
      for option in options where option != .approve {
        let entry = NSMenuItem(
          title: option.title(for: item), action: #selector(menuPressed(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = id
        entry.tag = option == .open ? 0 : 1
        entry.isEnabled = option != .open || item.reply != .sending
        items.addItem(entry)
      }
      menu = items.items.isEmpty ? nil : items
    }

    @objc private func menuPressed(_ sender: NSMenuItem) {
      guard let id = sender.representedObject as? String, id == itemID else { return }
      _ = perform?(id, sender.tag == 0 ? .open : .markRead)
    }

    @objc private func pressed() { if let itemID { toggle?(itemID) } }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }

    func measure(_ width: CGFloat) {
      guard width > 0 else { return }
      let inset = Theme.Spacing.medium
      let height = max(32, face.size(for: max(1, width - 32 - 3 * inset)).height) + 2 * inset
      if height != contentHeight {
        contentHeight = height
        invalidateIntrinsicContentSize()
      }
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.medium
      tile.frame = NSRect(
        x: rtl ? bounds.width - inset - 32 : inset, y: inset, width: 32, height: 32)
      glyph.frame = tile.bounds.insetBy(dx: 6, dy: 6)
      initials.frame = NSRect(
        x: 0, y: (32 - initials.intrinsicContentSize.height) / 2, width: 32,
        height: initials.intrinsicContentSize.height)
      face.frame = NSRect(
        x: rtl ? inset : 32 + 2 * inset, y: inset, width: max(1, bounds.width - 32 - 3 * inset),
        height: max(32, bounds.height - 2 * inset))
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hover == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      hover = area
    }
    override func mouseEntered(with event: NSEvent) {
      hovered = true
      updateBackground()
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      updateBackground()
    }
    private func updateBackground() {
      layer?.backgroundColor =
        selected
        ? selectionColor.cgColor
        : (hovered ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : nil)
    }
  }
#endif
