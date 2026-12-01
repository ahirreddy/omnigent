#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacSidebarProjectCell: NSTableCellView, NSGestureRecognizerDelegate {
    private static let newLabel = "New session in project"
    private let name = NSTextField(labelWithString: "")
    private let emoji = NSTextField(labelWithString: "")
    private let folder = NSImageView()
    private let muted = NSImageView()
    let activity = MacSidebarSessionActivity()
    private let disclosure = NSButton()
    private let create = NSButton()
    private let actions = NSButton()
    private var source: MacSidebarProjectSource?
    private var environment = EnvironmentValues()
    private var openBoard: () -> Void = {}
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var targeted = false
    private var marker: SidebarMarker?
    private let observation = MacSidebarCellObservation()
    private var pageTask: Task<Void, Never>?
    private var pageRequest: MacSidebarProjectSource.PageRequest?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + 4))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingTail
      emoji.alignment = .center
      for view in [folder, emoji, name, muted, activity] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
      muted.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: nil)
      muted.contentTintColor = .secondaryLabelColor
      for (button, symbol, selector) in [
        (create, "plus.bubble", #selector(newSession)),
        (actions, "ellipsis", #selector(showMenu)),
        (disclosure, "rectangle.expand.vertical", #selector(toggle)),
      ] {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = selector
        addSubview(button)
      }
      create.setAccessibilityIdentifier("project-new-session")
      create.toolTip = Self.newLabel
      actions.toolTip = "Project actions"
      actions.setAccessibilityLabel("Project actions")
      let click = NSClickGestureRecognizer(target: self, action: #selector(clickFolder))
      click.delaysPrimaryMouseButtonEvents = false
      click.delegate = self
      addGestureRecognizer(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: MacSidebarProjectSource, environment: EnvironmentValues,
      fontSize: CGFloat, openBoard: @escaping () -> Void
    ) {
      let previous = self.source
      self.source = source
      self.environment = environment
      self.openBoard = openBoard
      if source.project.id != previous?.project.id {
        marker = nil
        targeted = false
      }
      if previous?.project.isPlaceholder != source.project.isPlaceholder {
        if source.project.isPlaceholder {
          unregisterDraggedTypes()
        } else {
          registerForDraggedTypes([.string])
        }
      }
      if name.stringValue != source.project.name { name.stringValue = source.project.name }
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      if font != name.font {
        name.font = font
        emoji.font = font
        invalidateIntrinsicContentSize()
      }
      if previous?.project.icon != source.project.icon {
        emoji.stringValue = source.project.icon ?? ""
      }
      emoji.isHidden = source.project.icon == nil
      folder.isHidden = !emoji.isHidden
      folder.contentTintColor = NSColor(ThemeColor.controlTint.resolve(in: environment))
      muted.isHidden = !source.project.isMuted
      let expanded = source.expanded
      if previous?.expanded != expanded {
        disclosure.image = NSImage(
          systemSymbolName: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
          accessibilityDescription: nil)
        let label = expanded ? "Collapse project" : "Expand project"
        disclosure.toolTip = label
        disclosure.setAccessibilityLabel(label)
        disclosure.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      }
      if previous?.project.id != source.project.id || previous?.project.name != source.project.name
      {
        setProjectLabels(source.project)
      }
      updateAccessibility(source)
      refreshAccessories()
      if unsafe window != nil {
        observeMarker()
        requestPage()
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        observation.cancel()
        pageTask?.cancel()
        pageRequest = nil
        hovered = false
      } else {
        observeMarker()
        requestPage()
      }
    }

    private func requestPage() {
      let next = source?.pageRequest
      guard next != pageRequest else { return }
      pageTask?.cancel()
      pageRequest = next
      guard next != nil else { return }
      pageTask = Task { @MainActor [weak self] in
        guard !Task.isCancelled else { return }
        self?.source?.pages.load?()
      }
    }

    /// Read live hidden sessions outside the enclosing SwiftUI table update.
    private func observeMarker() {
      guard let hidden = source?.marker, !hidden.sessions.isEmpty else {
        observation.cancel()
        setMarker(nil)
        return
      }
      if hidden.live == nil {
        observation.cancel()
        setMarker(hidden.marker)
      } else {
        observation.observe(
          { hidden.marker }, apply: { [weak self] value in self?.setMarker(value) })
      }
    }

    private func setMarker(_ value: SidebarMarker?) {
      guard marker != value else { return }
      marker = value
      refreshAccessories()
    }

    private var canCreate: Bool {
      source?.project.isPlaceholder == false && source?.menu.actions.newSessionInProject != nil
    }

    private lazy var newAction = NSAccessibilityCustomAction(name: Self.newLabel) { [weak self] in
      guard let self, canCreate, environment.isEnabled else { return false }
      newSession()
      return true
    }

    @objc private func newSession() {
      guard let source, canCreate else { return }
      source.menu.actions.newSessionInProject?(source.project)
    }

    @objc private func toggle() { source?.toggle() }

    @objc private func clickFolder() {
      if source?.opensBoard == false { toggle() }
    }

    override func accessibilityPerformPress() -> Bool {
      guard let source, environment.isEnabled else { return false }
      if source.opensBoard { openBoard() } else { toggle() }
      return true
    }

    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      guard environment.isEnabled, source?.opensBoard == false else { return false }
      let point = convert(event.locationInWindow, from: nil)
      return ![disclosure, create, actions].contains { !$0.isHidden && $0.frame.contains(point) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { projectMenu() }

    private func projectMenu() -> NSMenu? {
      guard let source, !source.project.isPlaceholder else { return nil }
      return NSHostingMenu(rootView: source.menu.items.environment(\.self, environment))
    }

    @objc private func showMenu() {
      projectMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.maxY), in: actions)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      refreshAccessories()
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      refreshAccessories()
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded()
      placeControls()
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      drawBackground()
    }

    func dragWriter() -> NSPasteboardItem? {
      guard let source, !source.project.isPlaceholder else { return nil }
      let item = NSPasteboardItem()
      item.setString(SidebarDragItem.project(source.project.id).payload, forType: .string)
      return item
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard dragItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
      targeted = !operation.isEmpty
      needsDisplay = true
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      targeted = false
      needsDisplay = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      targeted = false
      needsDisplay = true
      guard let item = dragItem(sender) else { return false }
      return source?.drop(item) == true
    }
  }

  extension MacSidebarProjectCell {
    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      guard source?.project.isPlaceholder == false else { return nil }
      return sender.draggingPasteboard.string(forType: .string).flatMap(
        SidebarDragItem.init(payload:))
    }

    private func setProjectLabels(_ project: SessionProject) {
      disclosure.setAccessibilityIdentifier("sidebar-project-toggle-\(project.id)")
      create.setAccessibilityLabel("New session in \(project.name)")
      setAccessibilityLabel(project.name)
      setAccessibilityIdentifier("sidebar-project-\(project.id)")
    }

    private func updateAccessibility(_ source: MacSidebarProjectSource) {
      for button in [disclosure, create, actions] { button.isEnabled = environment.isEnabled }
      setAccessibilityEnabled(environment.isEnabled)
      setAccessibilitySelected(source.opensBoard && source.pages.isBoardShown)
      setAccessibilityCustomActions(canCreate ? [newAction] : nil)
    }

    fileprivate func placeControls() {
      let inset = 2 * Theme.Spacing.medium
      let rtl = environment.layoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: width, height: height)
      }
      let mark = SessionFamilyMetrics.markWidth
      let leading = inset + mark + Theme.Spacing.small
      let height = ceil(name.intrinsicContentSize.height)
      folder.frame = slot(inset, mark, mark)
      emoji.frame = slot(inset, mark, height)
      var trailing = bounds.width - inset
      for view in [disclosure, actions, create, activity] as [NSView] where !view.isHidden {
        let size =
          view === activity
          ? activity.idealSize : CGSize(width: mark, height: max(mark, Theme.Control.sidebarRow))
        trailing -= size.width
        view.frame = slot(trailing, size.width, size.height)
        trailing -= Theme.Spacing.tiny
      }
      let muteWidth = muted.isHidden ? 0 : mark + Theme.Spacing.small
      let width = max(0, min(ceil(name.intrinsicContentSize.width), trailing - leading - muteWidth))
      name.frame = slot(leading, width, height)
      muted.frame = slot(leading + width + Theme.Spacing.small, mark, mark)
    }

    fileprivate func drawBackground() {
      guard let source, let context = NSGraphicsContext.current?.cgContext else { return }
      let box = source.box
      box.draw(in: bounds, context: context)
      let inset = 2 * Theme.Spacing.medium
      let top = SidebarBoxMetrics.gap + SidebarBoxMetrics.padding
      let bottom = box.closes ? top : 1
      let rect = CGRect(
        x: inset, y: top, width: max(0, bounds.width - 2 * inset),
        height: max(0, bounds.height - top - bottom))
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      let selected = source.opensBoard && source.pages.isBoardShown
      if selected {
        let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
        NSColor(fill.resolve(in: environment)).setFill()
        shape.fill()
      }
      if hovered && source.opensBoard {
        NSColor(ThemeColor.hover.resolve(in: environment)).setFill()
        shape.fill()
      }
      if targeted || (selected && environment.colorSchemeContrast == .increased) {
        NSColor(ThemeColor.border.resolve(in: environment)).setStroke()
        shape.lineWidth = targeted ? 1.5 : 1
        shape.stroke()
      }
    }

    fileprivate func refreshAccessories() {
      guard let source else { return }
      let showActions = hovered && !source.project.isPlaceholder
      create.isHidden = !showActions || !canCreate
      actions.isHidden = !showActions
      activity.isHidden = marker == nil || showActions
      if let marker, !activity.isHidden {
        let help: String =
          if case .needsYou(let count) = marker {
            NeedsYouCapsule.help(requests: count)
          } else { marker.accessibilityText }
        activity.show(marker, appearance: .init(marker, in: environment), help: help)
      }
      setAccessibilityValue(
        [source.project.isMuted ? "Muted project" : nil, marker?.accessibilityText].compactMap {
          $0
        }.joined(separator: ", "))
      needsLayout = true
      needsDisplay = true
    }
  }
#endif
