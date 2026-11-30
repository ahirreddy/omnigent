#if os(macOS)
  import AppKit
  import SwiftUI

  /// A drag that starts in native message text and ends in a different run of the same transcript.
  @MainActor
  final class TranscriptDragSelection {
    private weak var origin: MessageTextKitView?
    private weak var document: NSView?
    private(set) weak var watcher: SelectionWatcher.WatcherView?
    private let anchor: Int
    private var selected: [ObjectIdentifier: EditorSelection] = [:]
    private var highlights: [NSView] = []
    private(set) var text = ""
    private(set) var rect = CGRect.null
    private var lastPoint: CGPoint?

    init?(origin: MessageTextKitView, event: NSEvent) {
      guard event.clickCount == 1,
        event.modifierFlags.isDisjoint(with: [.shift, .option, .command, .control]),
        let document = origin.enclosingScrollView?.documentView,
        let watcher = SelectionWatcher.WatcherView.containing(origin, at: event.locationInWindow)
      else { return nil }
      self.watcher = watcher
      self.origin = origin
      self.document = document
      anchor = Self.insertion(in: origin, at: event.locationInWindow)
    }

    /// Called by AppKit's native selection tracking and once more with its final mouse-up.
    func extend(with event: NSEvent) {
      guard let origin, let document, let window = unsafe origin.window,
        event.window === window, event.type == .leftMouseUp || event.locationInWindow != lastPoint,
        [.leftMouseDragged, .leftMouseUp].contains(event.type)
      else { return }
      let point = event.locationInWindow
      lastPoint = point
      guard !origin.bounds.contains(origin.convert(point, from: nil)) else {
        if !text.isEmpty { clear() }
        return
      }
      guard let watcher, watcher.bounds.contains(watcher.convert(point, from: nil)),
        let content = window.contentView,
        let hit = content.hitTest(unsafe content.superview?.convert(point, from: nil) ?? point),
        hit.isDescendant(of: document),
        let viewport = origin.enclosingScrollView?.contentView,
        viewport.bounds.intersects(origin.convert(origin.bounds, to: viewport))
      else {
        clear()
        return
      }
      var pieces: [Piece] = []
      collect(in: document, into: &pieces)
      pieces.sort {
        let lhs = $0.frame
        let rhs = $1.frame
        return lhs.maxY == rhs.maxY ? lhs.minX < rhs.minX : lhs.maxY > rhs.maxY
      }
      guard let first = pieces.firstIndex(where: { $0.contains(origin) }),
        let last = pieces.firstIndex(where: { $0.contains(hit) }), first != last
      else {
        clear()
        return
      }
      select(pieces, from: first, to: last, event: event, origin: origin)
    }

    private func select(
      _ pieces: [Piece], from first: Int, to last: Int, event: NSEvent, origin: MessageTextKitView
    ) {
      let point = event.locationInWindow
      var removed = selected
      var priorHighlights = highlights
      highlights = []
      rect = .null
      var fragments: [String] = []
      for index in min(first, last)...max(first, last) {
        let piece = pieces[index]
        let id = ObjectIdentifier(piece.view)
        let previous = removed.removeValue(forKey: id)
        if let entry = previous.flatMap({ $0.isCurrent ? $0 : nil }) ?? piece.activeEditor() {
          let editor = entry.content.textView
          let range = selectedRange(in: editor, at: index, from: first, to: last, point: point)
          // The native tracking loop owns the origin's selection until mouse-up.
          if editor !== origin || event.type == .leftMouseUp, editor.selectedRange() != range {
            editor.setSelectedRange(range)
          }
          if editor !== origin { selected[id] = entry }
          guard range.length > 0 else { continue }
          fragments.append(editor.copiedText(in: range))
          if let bounds = SelectionWatcher.WatcherView.containerBounds(of: range, in: editor) {
            let inset = editor.textContainerOrigin
            rect = rect.union(editor.convert(bounds.offsetBy(dx: inset.x, dy: inset.y), to: nil))
          }
        } else if let text = piece.displayedText {
          fragments.append(text)
          let tint: NSView
          if let old = priorHighlights.firstIndex(where: { unsafe $0.superview === piece.view }) {
            tint = priorHighlights.remove(at: old)
          } else {
            tint = SelectionTint(frame: piece.view.bounds)
            tint.autoresizingMask = [.width, .height]
            piece.view.addSubview(tint)
          }
          highlights.append(tint)
          rect = rect.union(piece.frame)
        }
      }
      for (id, entry) in removed {
        entry.clear()
        selected.removeValue(forKey: id)
      }
      for highlight in priorHighlights { highlight.removeFromSuperview() }
      text = fragments.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func selectedRange(
      in editor: MessageTextKitView, at index: Int, from first: Int, to last: Int, point: CGPoint
    ) -> NSRange {
      let length = editor.string.utf16.count
      guard index == first || index == last else { return NSRange(location: 0, length: length) }
      let position = min(length, index == first ? anchor : Self.insertion(in: editor, at: point))
      if index == max(first, last) { return NSRange(location: 0, length: position) }
      return NSRange(location: position, length: length - position)
    }

    func clear() {
      for entry in selected.values { entry.clear() }
      selected.removeAll()
      for highlight in highlights { highlight.removeFromSuperview() }
      highlights.removeAll()
      rect = .null
      text = ""
    }

    private struct EditorSelection {
      let content: MessageTextContentView
      let serial: UInt64
      let activated: MessageTextRasterView?

      var isCurrent: Bool { content.document.serial == serial }

      func clear() {
        guard isCurrent else { return }
        content.textView.setSelectedRange(NSRange(location: 0, length: 0))
        if activated?.live === content { activated?.deactivate() }
      }
    }

    private static func insertion(in editor: MessageTextKitView, at point: CGPoint) -> Int {
      min(
        editor.characterIndexForInsertion(at: editor.convert(point, from: nil)),
        editor.string.utf16.count)
    }

    private struct Piece {
      let view: NSView
      var frame: CGRect { view.convert(view.bounds, to: nil) }
      func contains(_ target: NSView) -> Bool { target === view || target.isDescendant(of: view) }

      func activeEditor() -> EditorSelection? {
        if let raster = view as? MessageTextRasterView {
          let needsActivation = raster.live == nil
          let content = raster.activate()
          return EditorSelection(
            content: content, serial: content.document.serial,
            activated: needsActivation ? raster : nil)
        }
        guard let content = view as? MessageTextContentView else { return nil }
        return EditorSelection(content: content, serial: content.document.serial, activated: nil)
      }

      var displayedText: String? {
        if let accessory = view as? TranscriptTableAccessoryView,
          case .collapsedOrigin(_, let preview) = accessory.rootView.accessory
        {
          return preview
        }
        if let block = view as? TranscriptTableBlockView,
          case .table(let table) = block.rootView.block
        {
          return String(MarkdownTableText.tsv(table).dropLast())
        }
        return nil
      }
    }

    private func collect(in view: NSView, into result: inout [Piece]) {
      guard !view.isHidden else { return }
      let piece = Piece(view: view)
      if view is MessageTextRasterView || view is MessageTextContentView
        || view is TranscriptTableAccessoryView || view is TranscriptTableBlockView
      {
        result.append(piece)
      } else {
        for child in view.subviews { collect(in: child, into: &result) }
      }
    }

    private final class SelectionTint: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func draw(_ dirtyRect: NSRect) {
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.3).setFill()
        dirtyRect.fill()
      }
    }
  }
#endif
