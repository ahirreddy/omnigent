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
      let root = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 260))
      let (readOnly, editor) = (
        NSTextView(usingTextLayoutManager: true), NSTextView(usingTextLayoutManager: true)
      )
      (readOnly.isEditable, readOnly.string, readOnly.frame) = (
        false, "First\nCell one\tCell two \u{FFFC}", CGRect(x: 0, y: 20, width: 300, height: 100)
      )
      (editor.string, editor.frame) = ("Typed draft", CGRect(x: 0, y: 120, width: 300, height: 40))
      let drawing = DrawnTextView(frame: CGRect(x: 0, y: 160, width: 300, height: 60))
      drawing.drawnText = "Drawn paragraph\n\t1.\tA step\nCell\t\u{FFFC}"
      let label = NSTextField(labelWithString: "First result")
      label.frame = CGRect(x: 0, y: 220, width: 180, height: 24)
      for view in [NSTextField(labelWithString: "Native text"), readOnly, editor, drawing, label] {
        root.addSubview(view)
      }
      let (screen, title, barWin) = (
        OffscreenWindow(root, width: 320, height: 260), ToolbarTitle(),
        OffscreenWindow(NSTextField(labelWithString: "Content"), width: 400, height: 200)
      )
      defer { for win in [screen, barWin] { win.close() } }
      let exp: Set = [
        "Native text", "First", "Cell one", "Cell two", "Drawn paragraph", "1.", "A step", "Cell",
      ]
      try #expect(
        exp.isSubset(of: Set(screen.shownText())) && !screen.shows("Typed draft")
          && screen.shownText(under: label) == ["First result"])
      label.stringValue = "Next result"
      let mutated = try screen.shownText(under: label) == ["Next result"]
      label.isEditable = true
      let underEd = try screen.shownText(under: label).isEmpty
      root.alphaValue = 0
      let hid0 = try screen.shownText().isEmpty
      (root.alphaValue, root.isHidden) = (1, true)
      try #expect(
        mutated && underEd && hid0 && screen.shownText().isEmpty && barWin.toolbarText().isEmpty)
      barWin.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      let bar = NSToolbar(identifier: "test")
      (bar.delegate, barWin.window.toolbar) = (title, bar)
      barWin.settle(0.5)
      try #expect(barWin.toolbarText() == ["Old title"] && !barWin.shows("Old title"))
      title.label.stringValue = "New title"
      barWin.settle(0.2)
      try #expect(barWin.toolbarText() == ["New title"] && barWin.shownText() == ["Content"])
    }
  }
#endif
