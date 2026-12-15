#if os(macOS)
  public import AppKit
  public import UniformTypeIdentifiers

  /// A borderless button with ``View/hoverHighlight(cornerRadius:)``'s fill under the pointer.
  final class MessageHoverButton: NSButton {
    private let highlight: NSColor
    private var hoverArea: NSTrackingArea?
    /// Whether the pointer is over it, for tests.
    private(set) var isHovered = false {
      didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init(highlight: NSColor) {
      self.highlight = highlight
      super.init(frame: .zero)
      title = ""
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hoverArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      isHovered = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { isHovered = false }
    }

    override func draw(_ dirtyRect: NSRect) {
      if isHovered, isEnabled {
        highlight.setFill()
        NSBezierPath(
          roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
        ).fill()
      }
      super.draw(dirtyRect)
    }
  }

  /// Saves text to the selected location and reports failures in an alert.
  @MainActor
  public enum MessageTextExport {
    static func save(_ text: String, name: String, type: UTType? = nil, from view: NSView) {
      save(Data(text.utf8), name: name, type: type, from: view)
    }

    /// Presents a save panel in the originating window and reports write failures.
    public static func save(
      _ data: Data, name: String, type: UTType?, from view: NSView,
      allowsWrite: (() -> Bool)? = nil,
      finished: (@MainActor (Result<URL, any Error>) -> Void)? = nil
    ) {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = name
      let named = UTType(filenameExtension: URL(filePath: name).pathExtension)
      if let kind = type ?? named { panel.allowedContentTypes = [kind] }
      panel.allowsOtherFileTypes = true
      // AppKit declares `window` unowned(unsafe); it is only used to present the panel.
      let window = unsafe view.window
      let finish: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, allowsWrite?() != false, let url = panel.url else { return }
        do {
          try data.write(to: url, options: .atomic)
          finished?(.success(url))
        } catch {
          if let finished { finished(.failure(error)) } else { showFailure(error, in: window) }
        }
      }
      if let window {
        panel.beginSheetModal(for: window, completionHandler: finish)
      } else {
        panel.begin(completionHandler: finish)
      }
    }

    private static func showFailure(_ error: any Error, in window: NSWindow?) {
      let alert = NSAlert()
      alert.messageText = "Could Not Save"
      alert.informativeText = error.localizedDescription
      alert.addButton(withTitle: "OK")
      if let window {
        alert.beginSheetModal(for: window)
      } else {
        alert.runModal()
      }
    }
  }
#endif
