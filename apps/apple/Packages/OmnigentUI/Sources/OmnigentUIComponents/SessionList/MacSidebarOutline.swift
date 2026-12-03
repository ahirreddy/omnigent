#if os(macOS)
  /// Project disclosure and selection can update the table while its session sections stay intact.
  @MainActor final class MacSidebarSectionLayouts {
    let groups = MacSidebarGroups()
    private var state: SidebarViewState?
    private var setCollapsed: (@MainActor (String, Bool) -> Void)?
    private var layouts: [String: (rows: [SessionSummary], layout: SidebarFamilyLayout)] = [:]

    func update(_ state: SidebarViewState, setCollapsed: (@MainActor (String, Bool) -> Void)?) {
      if self.state != state || (self.setCollapsed == nil) != (setCollapsed == nil) {
        layouts.removeAll(keepingCapacity: true)
        self.state = state
      }
      self.setCollapsed = setCollapsed
    }

    func layout(_ section: SidebarSections.Section, state: SidebarViewState) -> SidebarFamilyLayout
    {
      if let saved = layouts[section.title], saved.rows == section.sessions { return saved.layout }
      let action: (@MainActor (String, Bool) -> Void)?
      if setCollapsed != nil {
        action = { [weak self] key, value in self?.setCollapsed?(key, value) }
      } else {
        action = nil
      }
      let layout = SidebarFamilyLayout(
        rows: section.sessions, scope: .section(section.title), state: state, setCollapsed: action)
      layouts[section.title] = (section.sessions, layout)
      return layout
    }
  }

  /// AppKit can identify and select an offscreen session without constructing its two row faces.
  struct MacSidebarOutline {
    typealias Row = MacSidebarTable.Row
    private(set) var ids: [MacSidebarTable.RowID] = []
    private(set) var destinations: [SidebarDestination?] = []
    private var sections: [(start: Int, row: @MainActor (Int) -> Row)] = []
    private var sectionAtRow: [Int] = []

    init(_ rows: [Row] = []) { append(rows) }

    @MainActor var rows: LazyMapCollection<Range<Int>, Row> { ids.indices.lazy.map { self[$0] } }

    @MainActor subscript(index: Int) -> Row {
      let section = sections[sectionAtRow[index]]
      return section.row(index - section.start)
    }

    mutating func append(_ rows: [Row]) {
      append(rows, id: { $0.id }, destination: { $0.destination }, row: { $0 })
    }

    mutating func append<Element>(
      _ entries: [Element], id: (Element) -> MacSidebarTable.RowID,
      destination: (Element) -> SidebarDestination?, row: @escaping @MainActor (Element) -> Row
    ) {
      guard !entries.isEmpty else { return }
      sectionAtRow.append(contentsOf: repeatElement(sections.count, count: entries.count))
      sections.append((ids.count, { row(entries[$0]) }))
      for entry in entries {
        ids.append(id(entry))
        destinations.append(destination(entry))
      }
    }
  }
#endif
