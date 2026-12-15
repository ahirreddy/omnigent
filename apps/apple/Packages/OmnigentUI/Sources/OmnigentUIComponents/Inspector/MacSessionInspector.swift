#if os(macOS)
  import AppKit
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
          let table = append(section.id, MacSessionFileTable()) { view, _ in
            view.rowHeight * CGFloat(view.numberOfRows)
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
#endif
