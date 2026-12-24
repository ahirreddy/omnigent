#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  private final class DrawnTextView: NSView {
    @objc var drawnText: String?
  }

  @MainActor
  private final class ToolbarTitle: NSObject, NSToolbarDelegate {
    private let label = NSTextField(labelWithString: "Old title")
    private let identifier = NSToolbarItem.Identifier("title")

    var text: String {
      get { label.stringValue }
      set { label.stringValue = newValue }
    }

    func install(in window: NSWindow) {
      let toolbar = NSToolbar(identifier: "test")
      toolbar.delegate = self
      window.toolbar = toolbar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [identifier]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [identifier]
    }
    func toolbar(
      _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
      willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
      let item = NSToolbarItem(itemIdentifier: identifier)
      item.view = label
      return item
    }
  }

  @MainActor
  private func textPage(_ body: NSView, _ tail: NSView) -> NSView {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 260))
    root.addSubview(NSTextField(labelWithString: "Native text"))
    body.frame = CGRect(x: 0, y: 20, width: 300, height: 120)
    tail.frame = CGRect(x: 0, y: 140, width: 300, height: 40)
    root.addSubview(body)
    root.addSubview(tail)
    return root
  }

  @Suite("Shown text", .serialized)
  @MainActor
  struct ShownTextTests {
    @Test("Reads drawnText and read-only TextKit views by paragraph/cell, excluding editable editors")
    func drawnAndTextKitViews() throws {
      let drawing = DrawnTextView()
      drawing.drawnText = "Drawn paragraph\n\t1.\tA step\nCell\t\u{FFFC}"
      let readOnly = NSTextView(usingTextLayoutManager: true)
      readOnly.isEditable = false
      readOnly.string = "First\nCell one\tCell two \u{FFFC}"
      let editor = NSTextView(usingTextLayoutManager: true)
      editor.string = "Typed draft"
      let root = textPage(readOnly, editor)
      drawing.frame = CGRect(x: 0, y: 180, width: 300, height: 60)
      root.addSubview(drawing)
      let screen = OffscreenWindow(root, width: 320, height: 260)
      defer { screen.close() }
      let shown = try screen.shownText()
      for piece in ["Native text", "First", "Cell one", "Cell two", "Drawn paragraph", "1.", "A step", "Cell"] {
        #expect(shown.contains(piece), "\(piece) in \(shown)")
      }
      #expect(try !screen.shows("Typed draft"))
    }

    @Test("Follows label mutation and excludes hidden, transparent, or editable text")
    func visibilityAndMutation() throws {
      let drawing = DrawnTextView()
      drawing.drawnText = "A drawing"
      let page = textPage(drawing, NSView())
      let label = NSTextField(labelWithString: "First result")
      label.frame = CGRect(x: 0, y: 180, width: 180, height: 24)
      page.addSubview(label)
      let screen = OffscreenWindow(page, width: 320, height: 260)
      defer { screen.close() }
      #expect(try screen.shownText(under: label) == ["First result"])
      label.stringValue = "Next result"
      #expect(try screen.shownText(under: label) == ["Next result"])
      label.isEditable = true
      #expect(try screen.shownText(under: label).isEmpty)
      page.alphaValue = 0
      #expect(try screen.shownText().isEmpty)
      page.alphaValue = 1
      page.isHidden = true
      #expect(try screen.shownText().isEmpty)
    }

    @Test("Reads toolbar text separately from window content and tracks updates")
    func toolbar() throws {
      let title = ToolbarTitle()
      let screen = OffscreenWindow(NSTextField(labelWithString: "Content"), width: 400, height: 200)
      defer { screen.close() }
      #expect(try screen.toolbarText().isEmpty)
      screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      title.install(in: screen.window)
      screen.settle(0.5)
      #expect(try screen.toolbarText() == ["Old title"])
      #expect(try !screen.shows("Old title"))
      title.text = "New title"
      screen.settle(0.2)
      #expect(try screen.toolbarText() == ["New title"])
      #expect(try screen.shownText() == ["Content"])
    }
  }
#endif
