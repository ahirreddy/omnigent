#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  private final class DrawnTextView: NSView { @objc var drawnText: String? }
  @MainActor private final class ToolbarTitle: NSObject, NSToolbarDelegate {
    let label = NSTextField(labelWithString: "Old title")
    private let ids = [NSToolbarItem.Identifier("title")]
    func toolbarAllowedItemIdentifiers(_ bar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbarDefaultItemIdentifiers(_ bar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbar(
      _ bar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
      willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
      let item = NSToolbarItem(itemIdentifier: id)
      item.view = label
      return item
    }
  }
  @MainActor @Suite(.serialized) struct ShownTextTests {
    @Test func drawnTextKitVisibilityMutationAndToolbar() throws {
      func rect(_ posY: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) -> CGRect {
        CGRect(x: 0, y: posY, width: wid, height: hgt)
      }
      let root = NSView(frame: rect(0, 320, 260))
      let readOnly = NSTextView(usingTextLayoutManager: true)
      (readOnly.isEditable, readOnly.string, readOnly.frame) = (
        false, "First\nCell one\tCell two \u{FFFC}", rect(20, 300, 100)
      )
      let editor = NSTextView(usingTextLayoutManager: true)
      (editor.string, editor.frame) = ("Typed draft", rect(120, 300, 40))
      let drawing = DrawnTextView(frame: rect(160, 300, 60))
      drawing.drawnText = "Drawn paragraph\n\t1.\tA step\nCell\t\u{FFFC}"
      let label = NSTextField(labelWithString: "First result")
      label.frame = rect(220, 180, 24)
      for view in [NSTextField(labelWithString: "Native text"), readOnly, editor, drawing, label] {
        root.addSubview(view)
      }
      let screen = OffscreenWindow(root, width: 320, height: 260)
      let title = ToolbarTitle()
      let barWin = OffscreenWindow(NSTextField(labelWithString: "Content"), width: 400, height: 200)
      defer { for win in [screen, barWin] { win.close() } }
      let exp = [
        "Native text", "First", "Cell one", "Cell two", "Drawn paragraph", "1.", "A step", "Cell",
      ]
      #expect(Set(exp).isSubset(of: Set(try screen.shownText())))
      #expect(try !screen.shows("Typed draft"))
      #expect(try screen.shownText(under: label) == ["First result"])
      label.stringValue = "Next result"
      #expect(try screen.shownText(under: label) == ["Next result"])
      label.isEditable = true
      #expect(try screen.shownText(under: label).isEmpty)
      root.alphaValue = 0
      #expect(try screen.shownText().isEmpty)
      (root.alphaValue, root.isHidden) = (1, true)
      #expect(try screen.shownText().isEmpty)
      #expect(try barWin.toolbarText().isEmpty)
      barWin.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      let bar = NSToolbar(identifier: "test")
      (bar.delegate, barWin.window.toolbar) = (title, bar)
      barWin.settle(0.5)
      #expect(try barWin.toolbarText() == ["Old title"])
      #expect(try !barWin.shows("Old title"))
      title.label.stringValue = "New title"
      barWin.settle(0.2)
      #expect(try barWin.toolbarText() == ["New title"])
      #expect(try barWin.shownText() == ["Content"])
    }
  }
#endif
