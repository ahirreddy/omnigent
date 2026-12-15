#if os(macOS)
  import AppKit

  @testable import OmnigentUIComponents

  /// The mounted message surfaces and pointer tracking areas during a scroll.
  @MainActor
  struct SelectableTextUpdates: Equatable {
    private struct Surface: Equatable {
      let document: UInt64
      let raster: ObjectIdentifier?
      let areas: [ObjectIdentifier]
    }

    private var surfaces: [ObjectIdentifier: Surface] = [:]
    var isEmpty: Bool { surfaces.isEmpty }

    init(in views: [NSView]) {
      for view in views {
        let document: MessageTextDocument
        let target: NSView
        let raster: ObjectIdentifier?
        if let drawn = view as? MessageTextRasterView {
          document = drawn.document
          target = drawn
          raster = ObjectIdentifier(drawn.raster)
        } else if let live = view as? MessageTextContentView {
          document = live.document
          target = live.textView
          raster = nil
        } else {
          continue
        }
        let areas = target.trackingAreas.filter { $0.options.contains(.cursorUpdate) }
        surfaces[ObjectIdentifier(target)] = Surface(
          document: document.serial, raster: raster, areas: areas.map(ObjectIdentifier.init))
      }
    }

    /// Also catch an in-place assignment of the same string to a live TextKit view.
    static func recording(in views: [NSView], _ update: () -> Void) -> Int {
      let edits = CharacterEdits()
      let center = NotificationCenter.default
      for case let text as NSTextView in views {
        guard let storage = text.textContentStorage?.textStorage else { continue }
        center.addObserver(
          edits, selector: #selector(CharacterEdits.edited),
          name: NSTextStorage.didProcessEditingNotification, object: storage)
      }
      defer { center.removeObserver(edits) }
      update()
      return edits.count
    }

    @MainActor
    private final class CharacterEdits: NSObject {
      private(set) var count = 0

      @objc func edited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
          storage.editedMask.contains(.editedCharacters)
        else { return }
        count += 1
      }
    }
  }
#endif
