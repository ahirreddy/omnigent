#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacTaskHeaderCell: NSTableCellView {
    private let name = NSTextField(wrappingLabelWithString: "")
    private let updated = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let stopping = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let run = MacPressButton()
    private let graph = MacPressButton()
    private let actions = NSPopUpButton(frame: .zero, pullsDown: true)
    private let save = NSMenuItem(title: "", action: #selector(saveWorkflow), keyEquivalent: "")
    private let progress = MacTaskProgressView()
    private let clock = TaskHeaderClock()
    private var source: InspectorTaskList?
    private var header: TaskHeaderPresentation?
    private var headerAppearance: InspectorTaskAppearance?
    private var locale: Locale?
    private var rightToLeft = false
    private var measuredWidth: CGFloat?
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      measuredHeight.isActive = true
      for (label, id) in [
        (name, "tasks-plan-name"), (summary, "tasks-summary"),
        (updated, "tasks-plan-updated"), (stopping, "tasks-plan-stopping"),
      ] {
        label.isSelectable = false
        label.setAccessibilityIdentifier(id)
        label.cell?.setAccessibilityIdentifier(id)
      }
      name.maximumNumberOfLines = 2
      name.cell?.truncatesLastVisibleLine = true
      name.setAccessibilityRole(.init(rawValue: "AXHeading"))
      name.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
      spinner.style = .spinning
      spinner.controlSize = .mini
      spinner.setAccessibilityElement(false)
      for button in [run, graph] {
        button.cell = MacPressButton.AccessibleCell(textCell: "")
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
      }
      run.action = #selector(changeRun)
      graph.action = #selector(openGraph)
      actions.configureTabMenuFace("ellipsis", size: 13, weight: .medium, id: "tasks-plan-menu")
      save.target = self
      save.image = NSImage(systemSymbolName: "flowchart", accessibilityDescription: nil)
      save.setAccessibilityIdentifier("tasks-save-workflow")
      actions.menu?.addItem(save)
      progress.setAccessibilityElement(true)
      progress.setAccessibilityRole(.group)
      progress.setAccessibilityIdentifier("tasks-progress")
      addSubview(summary)
      clock.changed = { [weak self] text in
        guard let self else { return }
        updated.stringValue = text ?? ""
        if let width = measuredWidth {
          measuredWidth = nil
          measure(width: width)
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ source: InspectorTaskList, environment: NativeViewContext, width: CGFloat) {
      self.source = source
      progress.show(source.progress, environment: environment)
      let next = source.header
      let style = InspectorTaskAppearance(environment, expanded: false, flashed: false)
      let rtl = environment.layoutDirection == .rightToLeft
      if header != next || style != headerAppearance || rtl != rightToLeft
        || locale != environment.locale
        || actions.isEnabled != environment.isEnabled
        || progress.isHidden != progress.buttons.isEmpty
      {
        if header?.run != next.run { run.cancelPress() }
        header = next
        headerAppearance = style
        locale = environment.locale
        rightToLeft = rtl
        measuredWidth = nil
        configure(next, environment: environment)
        updateActivity()
      }
      measure(width: width)
    }

    private func configure(_ next: TaskHeaderPresentation, environment: NativeViewContext) {
      name.font = environment.font(.headline)
      name.textColor = ThemeColor.primary.resolve(in: environment)
      name.stringValue = next.planName ?? ""
      summary.attributedStringValue = next.summary(in: environment)
      for label in [updated, stopping] {
        label.font = environment.font(.caption1)
        label.textColor = Theme.secondary.resolve(in: environment)
      }
      for field in [name, updated, stopping, summary] {
        field.alignment = rightToLeft ? .right : .left
      }
      configureActions(next, locale: environment.locale)
      for button in [run, graph, actions] as [NSButton] {
        button.isEnabled = environment.isEnabled
      }
      let controls: [(NSView, Bool)] = [
        (name, next.planName != nil), (updated, next.updatedAt != nil),
        (spinner, next.run == .stopping), (stopping, next.run == .stopping),
        (run, next.run == .stop || next.run == .resume), (graph, next.showsGraph),
        (actions, next.showsSave), (summary, true), (progress, !progress.buttons.isEmpty),
      ]
      for (view, present) in controls {
        view.isHidden = !present
        if present {
          if unsafe view.superview == nil { addSubview(view) }
        } else {
          view.removeFromSuperview()
        }
      }
      setAccessibilityChildren(controls.compactMap { $1 && $0 !== spinner ? $0 : nil })
    }

    private func configureActions(_ next: TaskHeaderPresentation, locale: Locale) {
      func icon(
        _ button: MacPressButton, _ symbol: String, _ id: String, _ title: String, _ help: String
      ) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.toolTip = help
        button.setAccessibilityHelp(help)
        button.setAccessibilityLabel(title)
        button.cell?.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier(id)
        button.cell?.setAccessibilityIdentifier(id)
      }
      if next.run == .stop {
        icon(
          run, "stop.fill", "tasks-plan-stop", String(localized: "Stop", locale: locale),
          String(localized: "Stop the plan", locale: locale))
      } else if next.run == .resume {
        icon(
          run, "play.fill", "tasks-plan-continue", String(localized: "Continue", locale: locale),
          String(localized: "Continue the plan", locale: locale))
      }
      stopping.stringValue = String(localized: "Stopping\u{2026}", locale: locale)
      stopping.toolTip = String(localized: "Stopping the plan", locale: locale)
      let graphTitle = String(localized: "View the plan on the graph", locale: locale)
      icon(graph, "arrow.up.left.and.arrow.down.right", "tasks-plan-graph", graphTitle, graphTitle)
      let label = String(localized: "Plan actions", locale: locale)
      actions.setAccessibilityLabel(label)
      actions.cell?.setAccessibilityLabel(label)
      save.title = String(localized: "Save as workflow\u{2026}", locale: locale)
      save.isEnabled = next.saveDisabledReason == nil
      save.toolTip = next.saveDisabledReason
      save.setAccessibilityHelp(next.saveDisabledReason)
    }

    @objc private func changeRun() {
      if run.isEnabled, let header { source?.performRun(header.run) }
    }

    @objc private func openGraph() {
      if graph.isEnabled, header?.showsGraph == true { source?.openGraph() }
    }

    @objc private func saveWorkflow() {
      if actions.isEnabled, save.isEnabled, header?.showsSave == true { source?.saveWorkflow() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateActivity()
    }

    override func viewDidHide() {
      super.viewDidHide()
      updateActivity()
    }

    override func viewDidUnhide() {
      super.viewDidUnhide()
      updateActivity()
    }

    private func updateActivity() {
      let visible = unsafe window != nil && !isHiddenOrHasHiddenAncestor
      clock.update(header?.updatedAt, visible: visible)
      if visible && header?.run == .stopping {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }
  }

  extension MacTaskHeaderCell {
    func measure(width: CGFloat) {
      guard width > 1, measuredWidth != width else { return }
      measuredWidth = width
      let inset = min(Theme.Spacing.medium, width / 4)
      let available = width - 2 * inset
      var top = Theme.Spacing.medium
      if !name.isHidden || !updated.isHidden {
        top = placeHeading(top: top, inset: inset, width: available) + Theme.Spacing.small
      }
      summary.frame = CGRect(
        x: inset, y: top, width: available, height: RoutingText.height(summary, width: available))
      top = summary.frame.maxY
      if !progress.isHidden {
        progress.frame = CGRect(
          x: inset, y: top + Theme.Spacing.small, width: available, height: 14)
        top = progress.frame.maxY
      }
      let height = ceil(top + Theme.Spacing.large)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    }

    private func natural(_ field: NSTextField) -> CGFloat {
      field.isHidden ? 0 : ceil(field.attributedStringValue.size().width) + 4
    }

    private func placeHeading(top: CGFloat, inset: CGFloat, width: CGFloat) -> CGFloat {
      var top = top
      let gap = Theme.Spacing.extraSmall
      let buttons = ([run, graph, actions] as [NSButton]).filter { !$0.isHidden }
      let slots = buttons.count + (stopping.isHidden ? 0 : 2)
      let side = min(24, width / CGFloat(max(1, slots)))
      var trailing = width - side * CGFloat(buttons.count)
      func frame(_ offset: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: inset + (rightToLeft ? width - offset - span : offset),
          y: top + max(0, floor((side - height) / 2)),
          width: span, height: height)
      }
      let statusWidth = stopping.isHidden ? 0 : natural(stopping) + 16
      let dateWidth = updated.isHidden ? 0 : natural(updated) + gap
      let free = trailing - statusWidth - dateWidth
      let stackName = !name.isHidden && free < min(100, natural(name)) + gap
      let stackDate = !updated.isHidden && free < 0
      for (label, stacked) in [(name, stackName), (updated, stackDate)] where stacked {
        label.frame = CGRect(
          x: inset, y: top, width: width, height: RoutingText.height(label, width: width))
        top = label.frame.maxY + gap
      }
      var bottom = top - gap
      for (index, button) in buttons.enumerated() {
        button.frame = frame(trailing + side * CGFloat(index), side, side)
        bottom = button.frame.maxY
      }
      if !stopping.isHidden {
        let span = min(statusWidth, trailing)
        trailing -= span
        let iconWidth = min(16, span / 2)
        spinner.frame = frame(trailing, min(12, iconWidth), 12)
        let labelWidth = span - iconWidth
        stopping.frame = frame(
          trailing + iconWidth, labelWidth, RoutingText.height(stopping, width: labelWidth))
        bottom = max(bottom, stopping.frame.maxY)
      }
      if !updated.isHidden && !stackDate {
        trailing -= dateWidth
        updated.frame = frame(
          trailing, dateWidth - gap, RoutingText.height(updated, width: dateWidth - gap))
        bottom = max(bottom, updated.frame.maxY)
      }
      if !name.isHidden && !stackName {
        let span = max(1, trailing - gap)
        name.frame = frame(0, span, RoutingText.height(name, width: span))
        bottom = max(bottom, name.frame.maxY)
      }
      return bottom
    }
  }

  // MARK: - MacInspectorTaskCell

  final class MacInspectorTaskCell: NSTableCellView {
    private let text = MacTaskRowTextView()
    private let glyph = NSImageView()
    private let number = NSTextField(labelWithString: "")
    private let busy = NSProgressIndicator()
    private let showChat = TaskMarkerButton()
    private let history = MacPressButton()
    private let actions = NSButton()
    private var background = NSColor.clear
    private var rowAppearance: InspectorTaskAppearance?
    private var row: TaskRowState?
    private var showsMarker = false
    private var measuredWidth: CGFloat?
    private lazy var minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
    var open: (String) -> Void = { _ in }
    var toggle: (String) -> Void = { _ in }
    var perform: (String, TaskMenuAction) -> Void = { _, _ in }

    override init(frame: NSRect) {
      super.init(frame: frame)
      number.alignment = .center
      number.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
      number.wantsLayer = true
      number.layer?.cornerRadius = 9
      number.layer?.borderWidth = 1
      busy.style = .spinning
      busy.controlSize = .mini
      busy.isDisplayedWhenStopped = false
      actions.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
      for button in [showChat, actions, history] {
        button.title = ""
        button.isBordered = false
        button.target = self
      }
      actions.action = #selector(showMenu)
      history.action = #selector(toggleHistory)
      showChat.action = #selector(openChat)
      showChat.labelView = text
      for child in [glyph, number, busy] as [NSView] { child.setAccessibilityElement(false) }
      for child in [glyph, number, busy, text, showChat, actions, history] as [NSView] {
        addSubview(child)
      }
      minHeight.isActive = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: TaskRowState, expanded: Bool, flashed: Bool, hasMarker: Bool? = nil,
      environment: NativeViewContext, width: CGFloat
    ) {
      let nextMarker = hasMarker ?? (row.markerRowID != nil)
      let nextAppearance = InspectorTaskAppearance(
        environment, expanded: expanded, flashed: flashed)
      guard self.row != row || rowAppearance != nextAppearance || showsMarker != nextMarker else {
        measure(width: width)
        return
      }
      rowAppearance = nextAppearance
      self.row = row
      showsMarker = nextMarker
      measuredWidth = nil
      text.show(row, emphasized: row.emphasized, environment: environment, now: .now)
      background = row.tint(flashed: flashed).resolve(in: environment)
      let glyphInfo = row.glyph
      let color = glyphInfo.tint.resolve(in: environment)
      glyph.image = glyphInfo.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)
      }
      glyph.contentTintColor = color
      number.isHidden = glyphInfo.symbol != nil || row.state == .running
      if !number.isHidden {
        number.stringValue = "\(row.number)"
        number.textColor = color
        number.layer?.borderColor = color.cgColor
      }
      if row.state == .running { busy.startAnimation(nil) } else { busy.stopAnimation(nil) }
      showChat.isHidden = !nextMarker
      text.setAccessibilityElement(showChat.isHidden)
      showChat.toolTip = "Show in the chat"
      showChat.setAccessibilityHelp("Show in the chat")
      showChat.setAccessibilityIdentifier("tasks-row-show-\(row.id)")
      history.isHidden = row.isNative
      history.image = NSImage(
        systemSymbolName: expanded ? "chevron.down" : "chevron.forward",
        accessibilityDescription: nil)
      history.setAccessibilityLabel("\(expanded ? "Hide" : "Show") \(row.name) history")
      history.setAccessibilityIdentifier("tasks-row-history-\(row.id)")
      actions.isHidden = row.menuItem == nil
      actions.setAccessibilityLabel("Actions for \(row.name)")
      actions.setAccessibilityIdentifier("tasks-row-menu-\(row.id)")
      setAccessibilityIdentifier("tasks-row-\(row.id)")
      setAccessibilityValue(row.stateLabel)
      measure(width: width)
      needsDisplay = true
      needsLayout = true
    }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      NSBezierPath(
        roundedRect: bounds.insetBy(dx: Theme.Spacing.medium, dy: 0),
        xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }

    private var inset: CGFloat { Theme.Spacing.medium + Theme.Spacing.extraSmall }
    private var controlsWidth: CGFloat {
      (actions.isHidden ? 0 : 24) + (history.isHidden ? 0 : 24)
    }
    private func textWidth(_ width: CGFloat) -> CGFloat {
      max(1, width - 2 * inset - 18 - Theme.Spacing.medium - controlsWidth)
    }

    func measure(width: CGFloat) {
      guard width > 2 * inset, measuredWidth != width else { return }
      measuredWidth = width
      let height = max(20, text.textHeight(width: textWidth(width))) + 2 * Theme.Spacing.extraSmall
      if minHeight.constant != height { minHeight.constant = height }
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func frame(_ offset: CGFloat, _ width: CGFloat, _ height: CGFloat, top: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - offset - width : offset, y: top, width: width, height: height)
      }
      let top = Theme.Spacing.extraSmall
      glyph.frame = frame(inset, 18, 18, top: top + 2)
      number.frame = glyph.frame
      busy.frame = glyph.frame
      text.frame = frame(
        inset + 18 + Theme.Spacing.medium, textWidth(bounds.width), bounds.height - 2 * top,
        top: top)
      showChat.frame = frame(
        inset, max(1, bounds.width - 2 * inset - controlsWidth), bounds.height, top: 0)
      var trailing = bounds.width - inset
      for button in [history, actions] where !button.isHidden {
        trailing -= 24
        button.frame = frame(trailing, 24, 22, top: top)
      }
    }

    @objc private func openChat() { if let id = row?.id { open(id) } }
    @objc private func toggleHistory() { if let id = row?.id { toggle(id) } }

    @objc private func showMenu() {
      actionMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.maxY), in: actions)
    }

    func actionMenu() -> NSMenu? {
      guard let row, let action = row.menuItem else { return nil }
      let menu = action.menu(for: row.id, target: self, selector: #selector(choose(_:)))
      menu.items.first?.setAccessibilityIdentifier("tasks-row-\(action.kind.rawValue)-\(row.id)")
      return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard let row, let action = row.menuItem, sender.representedObject as? String == row.id,
        sender.identifier?.rawValue == action.kind.rawValue
      else { return }
      perform(row.id, action.kind)
    }
  }

  extension TaskMenuItem {
    func menu(for identifier: String?, target: AnyObject, selector: Selector) -> NSMenu {
      let menu = NSMenu()
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
      item.image = NSImage(
        systemSymbolName: TaskStyle.symbol(kind), accessibilityDescription: nil)
      item.identifier = .init(kind.rawValue)
      item.representedObject = identifier
      item.target = target
      menu.addItem(item)
      return menu
    }
  }

  private final class TaskMarkerButton: NSButton {
    weak var labelView: MacTaskRowTextView?
    override func accessibilityLabel() -> String? { labelView?.accessibilityLabel() }
  }
#endif
