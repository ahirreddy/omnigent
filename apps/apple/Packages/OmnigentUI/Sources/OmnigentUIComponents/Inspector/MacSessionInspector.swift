#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  struct MacSessionInspector: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = NSScrollView
    let sections: SessionInspectorSections
    let wrap: NativeValue<Bool>

    func makeControl(context: Context) -> NSScrollView {
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      let document = MacSessionDocument()
      document.autoresizingMask = [.width]
      scroll.documentView = document
      return scroll
    }

    func refresh(_ scroll: NSScrollView, context: Context) {
      (scroll.documentView as? MacSessionDocument)?.show(
        sections, in: context.environment, wrap: wrap)
    }
  }

  /// One document keeps the same focused control and text editor across live session updates.
  final class MacSessionDocument: NSView {
    private struct Entry {
      let view: NSView
      let gap: CGFloat
      let height: (CGFloat) -> CGFloat
    }

    private var sections: SessionInspectorSections?
    private var environment = NativeViewContext()
    private var controls: [String: NSView] = [:]
    private var entries: [Entry] = []
    private var groups: [Range<Int>] = []
    private var frames: [CGRect] = []
    private var dividers: [CGRect] = []
    private var placing = false
    private var historyExpanded = false
    private var expandedActivities: Set<String> = []
    private var expandedResources: Set<String> = []
    private var codeWrap = NativeValue.constant(true)
    private var wrapsCode = true
    override var isFlipped: Bool { true }

    func show(
      _ next: SessionInspectorSections, in environment: NativeViewContext, wrap: NativeValue<Bool>
    ) {
      codeWrap = wrap
      let previous = self.environment
      self.environment = environment
      if sections == next, wrapsCode == wrap.wrappedValue,
        previous.isEnabled == environment.isEnabled,
        previous.markdownBlockIsOpen == environment.markdownBlockIsOpen,
        previous.colorScheme == environment.colorScheme,
        previous.colorSchemeContrast == environment.colorSchemeContrast,
        previous.omnigentTheme == environment.omnigentTheme,
        previous.dynamicTypeSize == environment.dynamicTypeSize,
        previous.legibilityWeight == environment.legibilityWeight,
        previous.layoutDirection == environment.layoutDirection,
        previous.locale == environment.locale,
        (previous.conversationActions.openSession == nil)
          == (environment.conversationActions.openSession == nil)
      {
        return
      }
      if sections?.sessionID != next.sessionID {
        controls.removeAll()
        expandedResources.removeAll()
        expandedActivities.removeAll()
        historyExpanded = false
        scroll(.zero)
      }
      wrapsCode = wrap.wrappedValue
      if !expandedResources.isEmpty {
        expandedResources.formIntersection((next.environment + next.others).map(\.id))
      }
      if !expandedActivities.isEmpty {
        expandedActivities.formIntersection(
          next.lifecycle.lazy.filter { $0.activity?.details.isEmpty == false }.map(\.id))
      }
      if next.lifecycle.isEmpty { historyExpanded = false }
      sections = next
      build(next)
    }

    private func build(_ sections: SessionInspectorSections) {
      entries.removeAll(keepingCapacity: true)
      groups.removeAll(keepingCapacity: true)
      group("session", title: String(localized: "Session")) {
        let facts = append("facts", MacSessionFactColumn()) { $0.height(at: $1) }
        facts.show(sections.facts, environment: environment)
      }
      if let usage = sections.usage { addUsage(usage) }
      if !sections.todos.isEmpty {
        group("plan", title: String(localized: "Plan")) {
          let style = PlanChecklistStyle(environment)
          for todo in sections.todos {
            let step = append("todo-\(todo.id)", PlanChecklistStep()) { $0.height(at: $1) }
            step.configure(todo, appearance: PlanStepAppearance(todo.state, style: style))
          }
        }
      }
      if !sections.viewers.isEmpty {
        group("viewers", title: String(localized: "Viewers")) {
          for viewer in sections.viewers {
            let row = append("viewer-\(viewer.id)", MacSessionViewerRow()) { $0.height(at: $1) }
            row.show(viewer, in: environment)
          }
        }
      }
      for section in sections.files { addFiles(section) }
      if !sections.children.isEmpty { addChildren(sections.children) }
      if !sections.environment.isEmpty {
        group("environment", title: String(localized: "Environment")) {
          addResources("environment", sections.environment.map(SessionInspectorResource.init))
        }
      }
      if !sections.others.isEmpty {
        group("other", title: String(localized: "Other")) {
          addResources("other", sections.others.map(SessionInspectorResource.init))
        }
      }
      if !sections.lifecycle.isEmpty { addHistory(sections.lifecycle) }
      updateSubviews()
    }

    private func updateSubviews() {
      let ordered = entries.map(\.view)
      if !subviews.elementsEqual(ordered, by: { $0 === $1 }) {
        subviews = ordered
        setAccessibilityChildren(ordered)
        setAccessibilityChildrenInNavigationOrder(ordered)
        Task { @MainActor [weak self] in unsafe self?.window?.recalculateKeyViewLoop() }
      }
      controls = controls.filter { unsafe $0.value.superview === self }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      guard !placing, let clip = unsafe superview, clip.bounds.width > 1 else { return }
      placing = true
      defer { placing = false }
      let width = max(1, clip.bounds.width - 60)
      var top: CGFloat = 0
      for entry in entries {
        let rect = CGRect(
          x: 30, y: top + entry.gap, width: width, height: ceil(entry.height(width)))
        if entry.view.frame != rect { entry.view.frame = rect }
        top = rect.maxY
      }
      frames = groups.map { range in
        entries[range.lowerBound].view.frame.union(entries[range.upperBound - 1].view.frame)
          .insetBy(dx: -10, dy: -10)
      }
      dividers = groups.flatMap { range in
        range.dropFirst().filter { entries[$0].gap == 20 }.map { index in
          CGRect(x: 30, y: entries[index].view.frame.minY - 10, width: width, height: 1)
        }
      }
      let size = CGSize(width: clip.bounds.width, height: max(clip.bounds.height, top + 30))
      if frame.size != size { setFrameSize(size) }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      NSColor.labelColor.withAlphaComponent(0.035).setFill()
      for frame in frames where frame.intersects(dirtyRect) {
        NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).fill()
      }
      NSColor.separatorColor.setFill()
      for divider in dividers where divider.intersects(dirtyRect) { divider.fill() }
    }
  }

  extension MacSessionDocument {
    private func addUsage(_ usage: SectionReading.Usage) {
      group("usage", title: String(localized: "Usage")) {
        var facts: [SessionInspectorFact] = []
        if let fraction = usage.fraction {
          let progress = append("progress", NSLevelIndicator()) { _, _ in 8 }
          progress.levelIndicatorStyle = .continuousCapacity
          progress.minValue = 0
          progress.maxValue = 1
          progress.fillColor =
            fraction > 0.85
            ? Theme.warning.resolve(in: environment) : .secondaryLabelColor
          progress.doubleValue = fraction
          progress.setAccessibilityLabel(usage.contextLabel)
          label("context", usage.contextLabel, font: .caption1, gap: 4)
        } else if let tokens = usage.contextTokens {
          facts.append(
            .init(
              id: "tokens", title: String(localized: "Context tokens"), value: tokens.formatted()))
        }
        if let cost = usage.costLabel {
          facts.append(.init(id: "cost", title: String(localized: "Cost"), value: cost))
        }
        if !facts.isEmpty {
          let values = append("usage-values", MacSessionFactColumn()) { $0.height(at: $1) }
          values.show(facts, environment: environment)
        }
        for (index, line) in usage.byModel.enumerated() {
          label("model-\(index)", line, font: .caption1, selectable: true)
        }
      }
    }

    private func addFiles(_ section: EventSection) {
      let files = SectionReading.changedFiles(section)
      group(section.id, title: String(localized: "Changed Files")) {
        if files.isEmpty {
          label("summary-\(section.id)", section.summary, font: .body)
        } else {
          let table = append(section.id, SessionChangedFilesView(scrolls: false)) { view, width in
            view.preferredSize(in: .init(width: width)).height
          }
          table.show(files)
        }
      }
      if !files.isEmpty { label("footer-\(section.id)", section.summary, font: .caption1, gap: 16) }
    }

    private func addChildren(_ children: [EventSection]) {
      group("children", title: String(localized: "Subagents")) {
        let open = environment.conversationActions.openSession
        let column = resourceColumn("children")
        let font = environment.font(.body)
        let rows = children.map {
          MacInspectorResourceHeader(
            id: $0.id, title: $0.title, summary: $0.summary,
            action: .session(destination: $0.sessionId, enabled: open != nil), font: font)
        }
        column.show(rows, direction: environment.layoutDirection) { [weak self] id in
          self?.environment.conversationActions.openSession?(id)
        }
      }
    }

    private func resourceColumn(_ key: String, gap: CGFloat = 20) -> MacInspectorResourceColumn {
      let column = append(key, MacInspectorResourceColumn(), gap: gap) { $0.height(at: $1) }
      column.setAccessibilityElement(true)
      column.setAccessibilityRole(.group)
      return column
    }

    private func addResources(
      _ key: String, _ resources: [SessionInspectorResource], isHistory: Bool = false
    ) {
      let list = MacInspectorResourceList(
        sections: resources, expanded: isHistory ? expandedActivities : expandedResources,
        font: environment.font(.body))
      for block in list.blocks {
        switch block {
        case .headers(let previous, let headers):
          let column = resourceColumn(previous.map { "\(key)-after-\($0)" } ?? key)
          column.show(headers, direction: environment.layoutDirection) { [weak self] id in
            self?.toggleResource(id, isHistory: isHistory)
          }
        case .details(let section):
          let details = append(
            "\(key)-details-\(section.id)", MacToolRawSections(), gap: Theme.Spacing.small
          ) {
            $0.place(width: $1)
          }
          details.show(
            section.details, row: section.id, style: MacToolDetailStyle(environment, wrap: codeWrap)
          )
        }
      }
    }

    private func toggleResource(_ id: String, isHistory: Bool) {
      if isHistory {
        expandedActivities.formSymmetricDifference([id])
      } else {
        expandedResources.formSymmetricDifference([id])
      }
      if let sections { build(sections) }
    }

    private func addHistory(_ rows: [Row]) {
      group("history", title: nil) {
        let button = append("history", MacPressButton(), gap: 40) { view, _ in
          view.intrinsicContentSize.height
        }
        button.title = String(localized: "Lifecycle history (\(rows.count))")
        button.isBordered = false
        button.alignment = environment.layoutDirection == .rightToLeft ? .right : .left
        button.imagePosition = .imageLeading
        button.image = NSImage(
          systemSymbolName: historyExpanded ? "chevron.down" : "chevron.forward",
          accessibilityDescription: nil)
        button.setAccessibilityIdentifier("inspector-lifecycle")
        button.setAccessibilityValue(historyExpanded ? "Expanded" : "Collapsed")
        button.target = self
        button.action = #selector(toggleHistory)
        if historyExpanded {
          let activities = rows.reversed().map {
            SessionInspectorResource(activity: $0, expanded: expandedActivities.contains($0.id))
          }
          addResources("activities", activities, isHistory: true)
        }
      }
    }

    @objc private func toggleHistory() {
      historyExpanded.toggle()
      if !historyExpanded { expandedActivities.removeAll() }
      if let sections { build(sections) }
    }

    private func group(_ key: String, title: String?, content: () -> Void) {
      if let title {
        label(
          "heading-\(key)", title, font: .headline, gap: entries.isEmpty ? 20 : 40, heading: true)
      }
      let start = entries.count
      content()
      if start < entries.count { groups.append(start..<entries.count) }
    }

    private func label(
      _ key: String, _ text: String, font: NSFont.TextStyle, gap: CGFloat = 20,
      heading: Bool = false, selectable: Bool = false
    ) {
      let field = append(key, NSTextField(wrappingLabelWithString: ""), gap: gap) { view, width in
        view.cell?.cellSize(
          forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        ).height ?? 0
      }
      field.font = environment.font(font)
      field.textColor = heading ? .labelColor : .secondaryLabelColor
      field.alignment = environment.layoutDirection == .rightToLeft ? .right : .left
      if field.stringValue != text { field.stringValue = text }
      field.isSelectable = selectable
      if heading { field.setAccessibilityRole(.init(rawValue: "AXHeading")) }
    }

    private func append<Control: NSView>(
      _ key: String, _ make: @autoclosure () -> Control, gap: CGFloat = 20,
      height: @escaping (Control, CGFloat) -> CGFloat
    ) -> Control {
      let view = controls[key] as? Control ?? make()
      controls[key] = view
      entries.append(Entry(view: view, gap: gap, height: { height(view, $0) }))
      return view
    }

  }

  // MARK: - MacSessionInspectorFacts

  struct MacSessionInspectorFacts: NativeControlConfiguration {
    let facts: [SessionInspectorFact]

    typealias Coordinator = Void
    typealias Control = MacSessionFactColumn
    func makeControl(context: Context) -> MacSessionFactColumn { MacSessionFactColumn() }
    func refresh(_ view: MacSessionFactColumn, context: Context) {
      view.show(facts, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacSessionFactColumn, context: Context
    )
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(at: width))
    }
  }

  /// An intrinsic-height group within the inspector's single scrolling document.
  final class MacSessionFactColumn: NSView {
    private var rows: [MacSessionFactRow] = []
    private var readingDirection = InterfaceDirection.leftToRight
    private var measuredWidth: CGFloat?
    private var heights: [CGFloat] = []
    override var isFlipped: Bool { true }

    func show(_ facts: [SessionInspectorFact], environment: NativeViewContext) {
      let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.factID, $0) })
      let faceFont = environment.font(.body)
      var changed = readingDirection != environment.layoutDirection || rows.count != facts.count
      readingDirection = environment.layoutDirection
      let next = facts.map { fact in
        let row = previous[fact.id] ?? MacSessionFactRow(id: fact.id)
        if row.show(fact, font: faceFont, environment: environment) { changed = true }
        if previous[fact.id] == nil { addSubview(row) }
        return row
      }
      guard changed || !zip(rows, next).allSatisfy({ $0 === $1 }) else { return }
      let live = Set(facts.map(\.id))
      for row in rows where !live.contains(row.factID) { row.removeFromSuperview() }
      rows = next
      for (index, row) in rows.enumerated() {
        row.firstInGroup = index == 0
        row.lastInGroup = index == rows.count - 1
      }
      setAccessibilityChildren(rows)
      setAccessibilityChildrenInNavigationOrder(rows)
      measuredWidth = nil
      invalidateIntrinsicContentSize()
      needsLayout = true
    }

    func height(at width: CGFloat) -> CGFloat {
      if measuredWidth != width {
        measuredWidth = width
        heights = rows.map { $0.height(at: width) }
      }
      return heights.reduce(0, +)
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width)
      var top: CGFloat = 0
      for (index, row) in rows.enumerated() {
        let next = CGRect(x: 0, y: top, width: bounds.width, height: heights[index])
        if row.frame != next { row.frame = next }
        row.showsSeparator = index + 1 < rows.count
        top = next.maxY
      }
    }
  }

  // MARK: - MacSessionInspectorRows

  final class MacSessionViewerRow: NSView {
    private let name = NSTextField(wrappingLabelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private var rtl = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(name)
      addSubview(state)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      name.setAccessibilityElement(false)
      state.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ viewer: SectionReading.Viewer, in environment: NativeViewContext) {
      rtl = environment.layoutDirection == .rightToLeft
      name.font = environment.font(.body)
      state.font = name.font
      name.alignment = rtl ? .right : .left
      name.stringValue = viewer.name
      state.stringValue = viewer.isIdle ? String(localized: "Idle") : String(localized: "Active")
      state.textColor =
        viewer.isIdle ? .secondaryLabelColor : Theme.running.resolve(in: environment)
      setAccessibilityLabel(name.stringValue)
      setAccessibilityValue(state.stringValue)
      needsLayout = true
    }

    private func nameWidth(_ width: CGFloat) -> CGFloat {
      max(1, width - state.intrinsicContentSize.width - Theme.Spacing.small)
    }

    func height(at width: CGFloat) -> CGFloat {
      let rect = CGRect(x: 0, y: 0, width: nameWidth(width), height: .greatestFiniteMagnitude)
      return max(
        state.intrinsicContentSize.height, name.cell?.cellSize(forBounds: rect).height ?? 0)
    }

    override func layout() {
      super.layout()
      let width = nameWidth(bounds.width)
      name.frame = CGRect(
        x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
      let size = state.intrinsicContentSize
      state.frame = CGRect(
        origin: CGPoint(
          x: rtl ? 0 : bounds.width - size.width, y: floor(bounds.midY - size.height / 2)),
        size: size)
    }
  }

  // MARK: - MacSessionFactRow

  /// The label and value share one accessibility element. The copy button and selectable failure retain native focus.
  final class MacSessionFactRow: NSView {
    let factID: String
    private let titleField = NSTextField(wrappingLabelWithString: "")
    private let valueField = NSTextField(wrappingLabelWithString: "")
    private var icon: NSImageView?
    private var copyButton: MacToolCopyButton?
    private var fact: SessionInspectorFact?
    private var resolvedTint: NSColor?
    private var iconWidth: CGFloat = 0
    private var rtl = false
    var firstInGroup = false {
      didSet {
        if oldValue != firstInGroup {
          measured = nil
          needsLayout = true
        }
      }
    }
    var lastInGroup = false {
      didSet {
        if oldValue != lastInGroup {
          measured = nil
          needsLayout = true
        }
      }
    }
    var showsSeparator = false {
      didSet { if oldValue != showsSeparator { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init(id: String) {
      factID = id
      super.init(frame: .zero)
      addSubview(titleField)
      addSubview(valueField)
      valueField.isSelectable = true
      titleField.setAccessibilityElement(false)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: SessionInspectorFact, font: NSFont, environment: NativeViewContext) -> Bool {
      let direction = environment.layoutDirection == .rightToLeft
      let valueFont =
        next.face == .sessionID
        ? Theme.codeFont : font
      let tint: NSColor?
      switch next.face {
      case .dot(let color): tint = color.resolve(in: environment)
      case .status(let status): tint = status.tint.resolve(in: environment)
      case .failure: tint = Theme.failure.resolve(in: environment)
      default: tint = nil
      }
      guard
        fact != next || titleField.font != font || valueField.font != valueFont || rtl != direction
          || resolvedTint != tint
      else { return false }
      measured = nil
      fact = next
      rtl = direction
      resolvedTint = tint
      titleField.font = font
      valueField.font = valueFont
      titleField.alignment = rtl ? .right : .left
      valueField.alignment = rtl ? .left : .right
      titleField.stringValue = next.title
      if valueField.stringValue != next.value { valueField.stringValue = next.value }
      updateFace(next, tint: tint)
      let independent = next.face == .sessionID || next.face == .failure
      setAccessibilityRole(independent ? .group : .staticText)
      setAccessibilityLabel(next.title)
      setAccessibilityValue(independent ? nil : next.value)
      valueField.setAccessibilityElement(independent)
      if independent {
        let children: [NSView] = [valueField] + [copyButton].compactMap { $0 }
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      }
      needsLayout = true
      return true
    }

    private func updateFace(_ next: SessionInspectorFact, tint: NSColor?) {
      var valueColor = NSColor.secondaryLabelColor
      switch next.face {
      case .status(let status):
        showIcon(
          .init(systemSymbolName: status.systemImage, accessibilityDescription: nil), width: 14,
          tint: tint)
        valueColor = tint ?? valueColor
      case .dot:
        showIcon(
          .init(systemSymbolName: "circle.fill", accessibilityDescription: nil), width: 7,
          tint: tint)
      case .harness(let harness):
        showIcon(Self.monogram(HarnessAppearance(harness: harness)), width: 16, tint: nil)
      case .failure:
        valueColor = tint ?? valueColor
      case .sessionID:
        valueField.maximumNumberOfLines = 1
        valueField.lineBreakMode = .byTruncatingMiddle
        if copyButton == nil {
          let copy = MacToolCopyButton()
          copy.setAccessibilityElement(true)
          copy.setAccessibilityRole(.button)
          copy.setAccessibilityChildren([])
          addSubview(copy)
          copyButton = copy
        }
        copyButton?.show(label: String(localized: "Copy session ID"), enabled: true) { next.value }
      case .text: break
      }
      valueField.textColor = valueColor
    }

    private func showIcon(_ image: NSImage?, width: CGFloat, tint: NSColor?) {
      let view = icon ?? NSImageView()
      if icon == nil {
        addSubview(view)
        view.setAccessibilityElement(false)
        icon = view
      }
      iconWidth = width
      view.image = image
      view.contentTintColor = tint
      view.imageScaling = .scaleProportionallyUpOrDown
    }

    private static func monogram(_ appearance: HarnessAppearance) -> NSImage {
      NSImage(size: CGSize(width: 16, height: 16), flipped: false) { bounds in
        let shape = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        var ink = NSColor.white
        if appearance.usesCodexGradient {
          NSGradient(colors: HarnessAppearance.codexGradient)?.draw(
            in: shape, angle: -90)
        } else if let tint = appearance.tint {
          tint.setFill()
          shape.fill()
        } else {
          ink = .labelColor
          NSColor.secondaryLabelColor.withAlphaComponent(0.6).setStroke()
          shape.stroke()
        }
        let text = NSAttributedString(
          string: appearance.monogram,
          attributes: [
            .font: NSFont.systemFont(ofSize: 8, weight: .bold), .foregroundColor: ink,
          ])
        let size = text.size()
        text.draw(
          at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        return true
      }
    }

    private struct Layout {
      var title = CGRect.zero
      var value = CGRect.zero
      var icon = CGRect.zero
      var copy = CGRect.zero
      var height: CGFloat = 0
    }

    private func textSize(_ field: NSTextField, maxWidth: CGFloat) -> CGSize {
      let font = field.font ?? .systemFont(ofSize: NSFont.systemFontSize)
      let limit = max(1, maxWidth - 4)
      let text = field.stringValue
      let attributes: [NSAttributedString.Key: Any] = [.font: font]
      let natural = text.size(withAttributes: attributes)
      let wraps = field.maximumNumberOfLines != 1 && natural.width > limit
      let rect =
        wraps
        ? text.boundingRect(
          with: CGSize(width: limit, height: .greatestFiniteMagnitude),
          options: [.usesFontLeading, .usesLineFragmentOrigin], attributes: attributes)
        : CGRect(origin: .zero, size: natural)
      return CGSize(
        width: min(maxWidth, ceil(rect.width) + 4), height: ceil(max(natural.height, rect.height)))
    }

    private func geometry(_ width: CGFloat) -> Layout {
      let width = max(1, width)
      let title = textSize(titleField, maxWidth: width)
      let copyWidth = copyButton == nil ? 0 : Theme.Control.target + Theme.Spacing.extraSmall
      let iconInset = iconWidth == 0 ? 0 : iconWidth + Theme.Spacing.extraSmall
      let available = max(1, width - copyWidth - iconInset)
      let natural = textSize(valueField, maxWidth: available)
      let stacked =
        copyButton == nil && title.width + Theme.Spacing.small + natural.width > available
      let titleWidth = stacked ? title.width : min(title.width, max(1, width * 0.5))
      let value = textSize(
        valueField,
        maxWidth: stacked
          ? available
          : max(1, available - titleWidth - Theme.Spacing.small))
      let header = textSize(titleField, maxWidth: titleWidth)
      let middle =
        stacked
        ? header.height + Theme.Spacing.small + value.height : max(header.height, value.height)
      // The surrounding grouped Form already supplies the outside ten points on each edge.
      let inset: CGFloat = 10
      let top = firstInGroup ? 0 : inset
      let bottom = lastInGroup ? 0 : inset
      let content =
        copyButton == nil
        ? middle + (iconWidth == 7 || iconWidth == 16 ? 2 : 0) + 1
        : max(middle, Theme.Control.target - 4)
      let height = top + content + bottom
      func piece(_ leading: CGFloat, y top: CGFloat, width length: CGFloat, height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rtl ? width - leading - length : leading, y: floor(top), width: length, height: height)
      }
      func centered(_ size: CGFloat) -> CGFloat { top + (content - size) / 2 }
      let valueY = stacked ? top + header.height + Theme.Spacing.small : centered(value.height)
      let end = width - copyWidth
      var result = Layout()
      result.height = height
      result.title = piece(
        0, y: stacked ? top : centered(header.height), width: titleWidth, height: header.height)
      result.value = piece(end - value.width, y: valueY, width: value.width, height: value.height)
      result.icon = piece(
        end - value.width - iconInset, y: valueY + (value.height - iconWidth) / 2,
        width: iconWidth, height: iconWidth)
      result.copy = piece(
        width - Theme.Control.target, y: centered(Theme.Control.target) - 2,
        width: Theme.Control.target, height: Theme.Control.target)
      return result
    }

    private var measured: (width: CGFloat, layout: Layout)?
    private func layout(at width: CGFloat) -> Layout {
      if let measured, measured.width == width { return measured.layout }
      let layout = geometry(width)
      measured = (width, layout)
      return layout
    }

    func height(at width: CGFloat) -> CGFloat { layout(at: width).height }

    override func layout() {
      super.layout()
      let row = layout(at: bounds.width)
      titleField.frame = row.title
      valueField.frame = row.value
      icon?.frame = row.icon
      copyButton?.frame = row.copy
    }

    override func draw(_ dirtyRect: CGRect) {
      super.draw(dirtyRect)
      if showsSeparator {
        NSColor.separatorColor.setFill()
        CGRect(
          x: 0, y: bounds.height - 1, width: bounds.width,
          height: 1 / (unsafe window?.backingScaleFactor ?? 1)
        ).fill()
      }
    }
  }
#endif
