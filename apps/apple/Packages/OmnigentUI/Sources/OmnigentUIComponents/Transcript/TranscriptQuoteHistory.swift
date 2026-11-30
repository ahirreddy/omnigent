#if os(macOS)
  import AppKit

  /// Plain text from the rows a drag passes, kept independently of AppKit's reusable row views.
  @MainActor
  final class TranscriptQuoteHistory {
    typealias Piece = TranscriptDragSelection.Piece

    struct End {
      let pieces: [Piece]
      let index: Int
      var piece: Piece { pieces[index] }
      let point: CGPoint
      let down: Bool
      let shown: TranscriptTableShown
      let part: Int
    }

    private struct Target {
      let index: Int
      let down: Bool
      let shown: TranscriptTableShown
      let part: Int
    }

    private struct Position {
      let row: String
      let version: Int
      let part: Int
      let prefix: String
      let suffix: String
    }

    private weak var controller: TranscriptTableController?
    private let session: String?
    private let start: Position
    private var rows: [String: (version: Int, parts: [String])] = [:]

    init?(controller: TranscriptTableController, origin: MessageTextKitView, anchor: Int) {
      let table = controller.tableView
      let index = table.row(for: origin)
      guard let cell = controller.realizedCell(at: index), let shown = cell.shown,
        let part = Self.parts(of: cell).firstIndex(where: { $0.contains(origin) })
      else { return nil }
      start = Self.position(shown, part: part, in: origin, offset: anchor)
      self.controller = controller
      session = controller.sessionID
    }

    private static func parts(of cell: any TranscriptTableCell) -> [Piece] {
      TranscriptDragSelection.pieces(in: cell).filter {
        $0.document != nil || $0.displayedText != nil
      }
    }

    private static func position(
      _ shown: TranscriptTableShown, part: Int, in editor: MessageTextKitView, offset: Int
    ) -> Position {
      let length = editor.string.utf16.count
      let offset = min(max(0, offset), length)
      return Position(
        row: shown.id, version: shown.version, part: part,
        prefix: editor.copiedText(in: NSRange(location: 0, length: offset)),
        suffix: editor.copiedText(in: NSRange(location: offset, length: length - offset)))
    }

    func rememberViewport() {
      guard let controller, controller.sessionID == session else { return }
      let table = controller.tableView
      let range = table.rows(in: table.visibleRect)
      guard range.location != NSNotFound else { return }
      for index in range.location..<NSMaxRange(range) {
        guard let cell = controller.realizedCell(at: index), let shown = cell.shown,
          rows[shown.id]?.version != shown.version
        else { continue }
        rows[shown.id] = (shown.version, Self.parts(of: cell).compactMap(\.plainText))
      }
    }

    var needsVisibleOwner: Bool {
      guard let controller, controller.sessionID == session,
        let index = controller.model.index(of: start.row),
        controller.model.version(at: index) == start.version
      else { return true }
      guard let cell = controller.realizedCell(at: index) else { return true }
      let pieces = Self.parts(of: cell)
      guard pieces.indices.contains(start.part) else { return true }
      let clip = controller.clipView
      return !pieces[start.part].frame.intersects(clip.convert(clip.bounds, to: nil))
    }

    func text(through end: End, editor: MessageTextKitView?) -> String? {
      guard let controller, controller.sessionID == session,
        let first = controller.model.index(of: start.row),
        controller.model.version(at: first) == start.version,
        let last = controller.model.index(of: end.shown.id)
      else { return nil }
      let position: Position
      if let editor {
        let offset = editor.characterIndexForInsertion(at: editor.convert(end.point, from: nil))
        position = Self.position(end.shown, part: end.part, in: editor, offset: offset)
      } else if let text = end.piece.displayedText {
        position = Position(
          row: end.shown.id, version: end.shown.version, part: end.part,
          prefix: text, suffix: text)
      } else {
        return nil
      }
      let lower = end.down ? start : position
      let upper = end.down ? position : start
      var fragments: [String] = []
      for index in min(first, last)...max(first, last) {
        let id = controller.model.ids[index]
        guard let row = rows[id], row.version == controller.model.version(at: index) else {
          return nil
        }
        for (part, text) in row.parts.enumerated() {
          if id == lower.row, part < lower.part { continue }
          if id == upper.row, part > upper.part { break }
          let fragment =
            id == lower.row && part == lower.part
            ? lower.suffix : id == upper.row && part == upper.part ? upper.prefix : text
          if !fragment.isEmpty { fragments.append(fragment) }
        }
      }
      guard !fragments.isEmpty else { return nil }
      return fragments.joined(separator: "\n")
    }

    func visibleEnd(at point: CGPoint) -> End? {
      guard let controller, controller.sessionID == session,
        let startIndex = controller.model.index(of: start.row),
        controller.model.version(at: startIndex) == start.version
      else { return nil }
      let clip = controller.clipView
      let table = controller.tableView
      let viewport = clip.convert(clip.bounds, to: nil)
      guard point.x >= viewport.minX, point.x < viewport.maxX, needsVisibleOwner else { return nil }
      let point = CGPoint(x: point.x, y: min(max(viewport.minY + 1, point.y), viewport.maxY - 1))
      let visible = table.rows(in: table.visibleRect)
      guard visible.location != NSNotFound else { return nil }
      var pieces: [Piece] = []
      var closest: Target?
      var closestDistance = CGFloat.infinity
      for row in visible.location..<NSMaxRange(visible) {
        guard let cell = controller.realizedCell(at: row), let shown = cell.shown else { continue }
        for (part, piece) in Self.parts(of: cell).enumerated() {
          let frame = piece.frame
          guard frame.intersects(viewport) else { continue }
          pieces.append(piece)
          let distance = max(frame.minY - point.y, point.y - frame.maxY, 0)
          if distance < closestDistance {
            closestDistance = distance
            closest = Target(
              index: pieces.count - 1,
              down: row == startIndex ? part > start.part : row > startIndex, shown: shown,
              part: part)
          }
        }
      }
      guard let closest else { return nil }
      return End(
        pieces: pieces, index: closest.index, point: point,
        down: closest.down, shown: closest.shown, part: closest.part)
    }
  }
#endif
