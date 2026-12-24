#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  private final class DrawnTextView: NSView { @objc var drawnText: String? }

  @MainActor
  private final class ToolbarTitle: NSObject, NSToolbarDelegate {
    let label = NSTextField(labelWithString: "Old title")
    private let itemID = NSToolbarItem.Identifier("title")
    func install(in win: NSWindow) {
      let bar = NSToolbar(identifier: "test")
      bar.delegate = self
      win.toolbar = bar
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [itemID]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
      [itemID]
    }
    func toolbar(
      _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
      willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
      let item = NSToolbarItem(itemIdentifier: id)
      item.view = label
      return item
    }
  }

  @MainActor
  @Suite("Shown text", .serialized)
  struct ShownTextTests {
    @Test func drawnTextKitVisibilityMutationAndToolbar() throws {
      let root = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 260))
      let readOnly = NSTextView(usingTextLayoutManager: true)
      readOnly.isEditable = false
      readOnly.string = "First\nCell one\tCell two \u{FFFC}"
      readOnly.frame = CGRect(x: 0, y: 20, width: 300, height: 100)
      let editor = NSTextView(usingTextLayoutManager: true)
      editor.string = "Typed draft"
      editor.frame = CGRect(x: 0, y: 120, width: 300, height: 40)
      let drawing = DrawnTextView(frame: CGRect(x: 0, y: 160, width: 300, height: 60))
      drawing.drawnText = "Drawn paragraph\n\t1.\tA step\nCell\t\u{FFFC}"
      let label = NSTextField(labelWithString: "First result")
      label.frame = CGRect(x: 0, y: 220, width: 180, height: 24)
      for view in [NSTextField(labelWithString: "Native text"), readOnly, editor, drawing, label] {
        root.addSubview(view)
      }
      let screen = OffscreenWindow(root, width: 320, height: 260)
      defer { screen.close() }
      let shown = try screen.shownText()
      let expected = [
        "Native text", "First", "Cell one", "Cell two", "Drawn paragraph", "1.", "A step", "Cell",
      ]
      #expect(Set(expected).isSubset(of: Set(shown)))
      let showsDraft = try screen.shows("Typed draft")
      let underLabel = try screen.shownText(under: label)
      #expect(!showsDraft && underLabel == ["First result"])
      label.stringValue = "Next result"
      #expect(try screen.shownText(under: label) == ["Next result"])
      label.isEditable = true
      #expect(try screen.shownText(under: label).isEmpty)
      root.alphaValue = 0
      #expect(try screen.shownText().isEmpty)
      root.alphaValue = 1
      root.isHidden = true
      #expect(try screen.shownText().isEmpty)
      let title = ToolbarTitle()
      let barWin = OffscreenWindow(NSTextField(labelWithString: "Content"), width: 400, height: 200)
      defer { barWin.close() }
      #expect(try barWin.toolbarText().isEmpty)
      barWin.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      title.install(in: barWin.window)
      barWin.settle(0.5)
      let oldBar = try barWin.toolbarText()
      let inBody = try barWin.shows("Old title")
      title.label.stringValue = "New title"
      barWin.settle(0.2)
      let newBar = try barWin.toolbarText()
      let body = try barWin.shownText()
      #expect(oldBar == ["Old title"] && !inBody && newBar == ["New title"] && body == ["Content"])
    }
  }
#endif
