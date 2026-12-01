#if os(macOS)
  import AppKit

  final class InspectorMenuButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
  }
#endif
