#if os(macOS)
  import AppKit

  /// The first menu item is the pull-down face. Populate the commands when AppKit requests them.
  final class MacDeferredMenuButton: NSPopUpButton, NSMenuDelegate {
    var entries: (() -> [TabMenuEntry])? { didSet { needsItems = true } }
    private var needsItems = true

    override init(frame: NSRect, pullsDown flag: Bool) {
      super.init(frame: frame, pullsDown: flag)
      menu?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard needsItems, let entries else { return }
      needsItems = false
      while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
      MacTabMenu.append(entries(), to: menu)
    }
  }
#endif
