#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacInstalledExtensions {
    let items: [BrowserExtension]
    let showDetails: (BrowserExtension) -> Void
    let remove: (BrowserExtension) -> Void
    let setEnabled: (String, Bool) -> Void

    final class Controls: NSView {
      private(set) var settings: MacInstalledExtensions?
      private var locale: Locale?
      private var direction = false
      private var enabled = true
      private var entries: [String: MacExtensionEntry] = [:]
      private var ordered: [MacExtensionEntry] = []
      override var isFlipped: Bool { true }

      func apply(_ model: MacInstalledExtensions, in environment: NativeViewContext) {
        let previous = settings
        settings = model
        guard
          previous?.items != model.items || locale != environment.locale
            || direction != environment.isRightToLeft || enabled != environment.isEnabled
        else { return }
        locale = environment.locale
        direction = environment.isRightToLeft
        enabled = environment.isEnabled
        var retained: [String: MacExtensionEntry] = [:]
        ordered = model.items.map { item in
          let row = entries.removeValue(forKey: item.id) ?? makeEntry()
          row.apply(item, in: environment)
          retained[item.id] = row
          return row
        }
        for row in entries.values { row.removeFromSuperview() }
        entries = retained
        setAccessibilityChildren(ordered)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
      }

      private func makeEntry() -> MacExtensionEntry {
        let row = MacExtensionEntry()
        row.owner = self
        addSubview(row)
        return row
      }

      func height(at width: CGFloat, placing: Bool = false) -> CGFloat {
        var offset: CGFloat = 0
        for row in ordered {
          let height = row.height(at: width)
          if placing { row.frame = CGRect(x: 0, y: offset, width: width, height: height) }
          offset += height + 21
        }
        return max(0, offset - 21)
      }

      override func layout() {
        super.layout()
        _ = height(at: bounds.width, placing: true)
      }

      override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.15).setFill()
        for row in ordered.dropLast() {
          NSRect(x: 0, y: row.frame.maxY + 10, width: bounds.width, height: 1).fill()
        }
      }
    }
  }
#endif
