#if os(macOS)
  import AppKit

  nonisolated final class WorkspaceMenuItem: NSMenuItem {
    private let performAction: @MainActor () -> Void

    @MainActor init(
      title: String, symbol: String? = nil, identifier: String? = nil,
      perform: @escaping @MainActor () -> Void
    ) {
      performAction = perform
      super.init(title: title, action: #selector(choose), keyEquivalent: "")
      target = self
      image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      if let identifier {
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor @objc private func choose() { performAction() }
  }
#endif
