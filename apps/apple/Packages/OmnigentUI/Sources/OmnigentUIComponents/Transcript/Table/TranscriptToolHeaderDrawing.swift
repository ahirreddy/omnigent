#if os(macOS)
  import AppKit

  /// Decorative tool metadata is drawn together. The disclosure and file operand are real controls.
  final class TranscriptToolHeaderLabel: NSTextFieldCell {
    var frame: CGRect = .zero
    var isHidden = false

    func paint(in view: NSView) {
      var rect = frame
      rect.size.height = min(rect.height, ceil(cellSize.height))
      rect.origin.y = floor(frame.midY - rect.height / 2)
      draw(withFrame: rect, in: view)
    }
  }

  final class TranscriptToolHeaderSymbol: NSImageCell {
    var frame: CGRect = .zero
    var isHidden = false

    private static var symbols: [String: NSImage] = [:]

    func show(_ name: String, tint: NSColor) {
      let base =
        Self.symbols[name] ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
      Self.symbols[name] = base
      imageScaling = .scaleProportionallyDown
      image = base?.withSymbolConfiguration(.init(paletteColors: [tint]))
    }
  }
#endif
