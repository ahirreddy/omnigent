#if os(macOS)
  public import AppKit
  import OmnigentPlatform

  /// Native View menu groups for the key window's transcript.
  public struct TranscriptCommands {
    @WindowCommandValue(\.transcriptWindow) private var window
    private let textSizeShortcuts: Bool

    /// Leave Command-Plus and Command-Minus to a browser while it owns zoom.
    public init(textSizeShortcuts: Bool = true) {
      self.textSizeShortcuts = textSizeShortcuts
    }

    /// Rebuilds the choices from the currently selected window.
    public func append(to menu: NSMenu) {
      guard let window else { return }
      TranscriptMenuItems(window: window, textSizeShortcuts: textSizeShortcuts).append(to: menu)
    }
  }

  private protocol TranscriptMenuChoice: Equatable {
    var title: String { get }
  }

  extension TranscriptStyle: TranscriptMenuChoice {}
  extension OutputRendering: TranscriptMenuChoice {}
  extension TranscriptContentWidth: TranscriptMenuChoice {}

  struct TranscriptMenuItems {
    let window: TranscriptWindowControls
    var textSizeShortcuts = true

    func append(to menu: NSMenu) {
      let preferences = window.preferences
      addPicker(
        "Transcript Style", to: menu, options: TranscriptStyle.allCases,
        selected: window.style, set: window.setStyle)
      addPicker(
        "Output Rendering", to: menu, options: OutputRendering.allCases,
        selected: preferences.outputRendering(for: window.style),
        set: { preferences.setOutputRendering($0, for: window.style) })
      addPicker(
        "Content Width", to: menu, options: TranscriptContentWidth.allCases,
        selected: preferences.contentWidth(for: window.style, hasHinge: window.hasHinge),

        set: { preferences.setContentWidth($0, for: window.style) })
      menu.addItem(.separator())
      add("Increase Text Size", to: menu, key: textSizeShortcuts ? "+" : "") {
        window.adjustTextSize(by: 1)
      }
      add("Decrease Text Size", to: menu, key: textSizeShortcuts ? "-" : "") {
        window.adjustTextSize(by: -1)
      }
      menu.addItem(.separator())
    }

    private func addPicker<Value: TranscriptMenuChoice>(
      _ title: String, to menu: NSMenu, options: [Value], selected: Value,
      set: @escaping @MainActor (Value) -> Void
    ) {
      let submenu = NSMenu(title: title)
      for option in options {
        let item = add(option.title, to: submenu) { set(option) }
        item.state = option == selected ? .on : .off
      }
      menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
    }

    @discardableResult
    private func add(
      _ title: String, to menu: NSMenu, key: String = "",
      action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let target = TranscriptMenuAction(action)
      let item = menu.addItem(
        withTitle: title, action: #selector(TranscriptMenuAction.performAction(_:)),
        keyEquivalent: key)
      item.target = target
      item.representedObject = target
      return item
    }
  }
#endif
