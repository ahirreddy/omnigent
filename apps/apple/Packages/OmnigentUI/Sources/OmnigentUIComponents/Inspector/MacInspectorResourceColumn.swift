#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
