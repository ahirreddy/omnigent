#if os(macOS)
  import AppKit

  /// Visible rows can pan immediately while Core Text measures the rest of a long patch.
  final class MacStackedDiffWidth {
    private weak var layout: StackedDiffLayout?
    private var font: NSFont?
    private var task: Task<Void, Never>?
    private var sourceWidth: CGFloat = 0

    deinit { task?.cancel() }

    func prepare(_ model: MacStackedDiffTable, changed: @escaping @MainActor () -> Void) {
      let next = model.split ? nil : model.layout
      let nextFont = CodeTypography.shared.nativeFont(size: 12)
      guard layout !== next || font != nextFont else { return }
      task?.cancel()
      layout = next
      font = nextFont
      sourceWidth = 0
      guard let next else { return }
      let visibleRows = min(
        CGFloat(next.rows.count), ceil(model.height / WorkspaceTheme.lineHeight) + 1)
      let firstPage = Int(max(1, visibleRows))
      let measure = PatchLineMeasure(font: nextFont)
      for entry in next.rows.prefix(firstPage) {
        if case .line(_, _, let line, let mark) = entry.row {
          sourceWidth = max(sourceWidth, measure.width(of: line, highlight: mark))
        }
      }
      guard firstPage < next.rows.count else { return }
      sourceWidth = max(sourceWidth, markedWidth(in: model, font: nextFont))
      let rows = next.rows
      let name = nextFont.fontName
      let size = nextFont.pointSize
      task = Task.detached { [weak self] in
        let measured = Self.measure(rows, name: name, size: size)
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard let self, !Task.isCancelled, let layout = self.layout, let font = self.font else {
            return
          }
          self.sourceWidth = max(self.sourceWidth, measured ?? layout.sourceWidth(font: font))
          changed()
        }
      }
    }

    func includeVisible(_ width: CGFloat) -> Bool {
      guard width > sourceWidth else { return false }
      sourceWidth = width
      return true
    }

    func width(viewport: CGFloat) -> CGFloat {
      StackedDiffLayout.unifiedWidth(source: sourceWidth, viewport: viewport)
    }

    private func markedWidth(in model: MacStackedDiffTable, font: NSFont) -> CGFloat {
      guard let match = model.content.highlight, let side = match.target.side,
        let line = match.target.line,
        let row = model.layout.id(of: .line(path: match.target.path, side: side, line: line)),
        let index = model.layout.paths[row]?.index,
        case .line(_, _, let value, let mark) = model.layout.rows[index].row
      else { return 0 }
      return PatchLineMeasure(font: font).width(of: value, highlight: mark)
    }

    nonisolated private static func measure(_ rows: [StackedDiffEntry], name: String, size: CGFloat)
      -> CGFloat?
    {
      guard let font = NSFont(name: name, size: size) else { return nil }
      let measure = PatchLineMeasure(font: font)
      var widest: CGFloat = 0
      for entry in rows {
        guard !Task.isCancelled else { return nil }
        if case .line(_, _, let line, _) = entry.row {
          widest = max(widest, measure.width(of: line))
        }
      }
      return widest
    }
  }
#endif
