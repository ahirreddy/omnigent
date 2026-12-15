#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  private final class TextKinds: NSView {
    private let revealed = NSTextField(labelWithString: "Revealed")

    override var isFlipped: Bool { true }

    init() {
      super.init(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
      let attributed = NSTextField(
        labelWithAttributedString: NSAttributedString(string: "Attributed"))
      let selectable = NSTextField(labelWithString: "Selectable")
      selectable.isSelectable = true
      revealed.isHidden = true
      let button = NSButton(title: "Reveal", target: self, action: #selector(reveal))
      let fields: [NSView] = [
        NSTextField(labelWithString: "Plain text"), NSTextField(labelWithString: "Count \(3) done"),
        NSTextField(labelWithString: "Verbatim {braces}"), attributed, selectable,
        NSTextField(wrappingLabelWithString: "Laid out"), button, revealed,
      ]
      for (index, field) in fields.enumerated() {
        field.frame = CGRect(x: 8, y: index * 34, width: 250, height: 28)
        addSubview(field)
      }
    }

    @objc private func reveal() { revealed.isHidden = false }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  private final class RowsAndSheet: NSView, NSTableViewDelegate, NSTableViewDataSource {
    private let table = NSTableView()
    private var names = ["Kept row", "Removed row"]

    init() {
      super.init(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
      let remove = NSButton(title: "Remove", target: self, action: #selector(removeLast))
      let open = NSButton(title: "Open", target: self, action: #selector(openSheet))
      remove.frame = CGRect(x: 8, y: 260, width: 160, height: 28)
      open.frame = CGRect(x: 8, y: 220, width: 160, height: 28)
      addSubview(remove)
      addSubview(open)
      let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
      let column = NSTableColumn(identifier: .init("name"))
      column.width = 270
      table.addTableColumn(column)
      table.headerView = nil
      table.delegate = self
      table.dataSource = self
      scroll.documentView = table
      addSubview(scroll)
      table.reloadData()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { names.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      NSTextField(labelWithString: names[row])
    }

    @objc private func removeLast() {
      names.removeLast()
      table.reloadData()
    }

    @objc private func openSheet() {
      let panel = NSPanel(
        contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
        styleMask: .titled, backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.contentView = NSTextField(labelWithString: "Sheet text")
      unsafe window?.beginSheet(panel)
    }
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

  private final class DrawnTextView: NSView {
    @objc var drawnText: String?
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
    @Test("Reads a drawing of laid-out text by paragraph and cell, and nothing it doesn't show")
    func drawnText() throws {
      let drawing = DrawnTextView()
      drawing.drawnText = "Drawn paragraph\n\t1.\tA step\nCell\t\u{FFFC}"
      let screen = OffscreenWindow(textPage(drawing, DrawnTextView()), width: 320, height: 180)
      defer { screen.close() }
      let shown = try screen.shownText()
      #expect(
        shown.sorted() == ["1.", "A step", "Cell", "Drawn paragraph", "Native text"], "\(shown)")
    }

    @Test("Reads a read-only TextKit view by paragraph and cell, and leaves editors out")
    func textKitViews() throws {
      let readOnly = NSTextView(usingTextLayoutManager: true)
      readOnly.isEditable = false
      readOnly.string = "First paragraph\n\t•\tAn item\nCell one\tCell two \u{FFFC}\n \nEnd"
      let editor = NSTextView(usingTextLayoutManager: true)
      editor.string = "Typed draft"
      let screen = OffscreenWindow(textPage(readOnly, editor), width: 320, height: 260)
      defer { screen.close() }
      let shown = try screen.shownText()
      for piece in [
        "Native text", "First paragraph", "•", "An item", "Cell one", "Cell two", "End",
      ] {
        #expect(shown.filter { $0 == piece }.count == 1, "\(piece) in \(shown)")
      }
      #expect(shown.count == 7, "no blank or attachment pieces: \(shown)")
      #expect(try !screen.shows("Typed draft"), "an editor's text is typed, not shown")
    }

    @Test("Reads a mounted AppKit label and follows its visibility and current title")
    func nativeLabel() throws {
      let screen = OffscreenWindow(NSView(), width: 220, height: 120)
      defer { screen.close() }
      let label = NSTextField(labelWithString: "First result")
      label.frame = CGRect(x: 0, y: 0, width: 180, height: 24)
      screen.host.addSubview(label)
      #expect(try screen.shownText(under: label) == ["First result"])
      label.stringValue = "Next result"
      #expect(try screen.shownText(under: label) == ["Next result"])
      label.isHidden = true
      #expect(try screen.shownText(under: label).isEmpty)
      label.isHidden = false
      label.isEditable = true
      #expect(try screen.shownText(under: label).isEmpty)
    }

    /// Without the setting, an empty list would read as a view showing nothing.
    @Test("Excludes drawn text under transparent or hidden ancestors and reads it once revealed")
    func ancestorVisibility() throws {
      let drawing = DrawnTextView()
      drawing.drawnText = "A drawing"
      let page = textPage(drawing, NSView())
      let screen = OffscreenWindow(page, width: 320, height: 260)
      defer { screen.close() }
      page.alphaValue = 0
      #expect(try screen.shownText().isEmpty)
      page.alphaValue = 1
      page.isHidden = true
      #expect(try screen.shownText().isEmpty)
      page.isHidden = false
      #expect(try screen.shownText().sorted() == ["A drawing", "Native text"])
    }

    @Test("Reads every kind of text, resolved, and follows state")
    func reads() throws {
      let screen = OffscreenWindow(TextKinds(), width: 300, height: 300)
      defer { screen.close() }
      for text in [
        "Plain text", "Count 3 done", "Verbatim {braces}", "Attributed", "Selectable", "Laid out",
        "Reveal",
      ] {
        #expect(try screen.shows(text), "\(text)")
      }
      #expect(try !screen.shows("Revealed"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("Revealed"))
    }

    @Test("Reads list rows, so a row that goes away reads as gone")
    func listRows() throws {
      let screen = OffscreenWindow(RowsAndSheet(), width: 300, height: 300)
      defer { screen.close() }
      #expect(try screen.shows("Kept row"))
      #expect(try screen.shows("Removed row"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("Kept row"))
      #expect(try !screen.shows("Removed row"))
    }

    @Test("Reads one list row apart from the others")
    func oneRow() throws {
      let screen = OffscreenWindow(RowsAndSheet(), width: 300, height: 300)
      defer { screen.close() }
      let list = try #require(screen.allViews.lazy.compactMap { $0 as? NSTableView }.first)
      let rows = try (0..<list.numberOfRows).map { row in
        try screen.shownText(under: #require(list.rowView(atRow: row, makeIfNecessary: false)))
      }
      #expect(rows == [["Kept row"], ["Removed row"]])
    }

    @Test("Reads a sheet over the window")
    func sheet() throws {
      let screen = OffscreenWindow(RowsAndSheet(), width: 300, height: 300)
      defer { screen.close() }
      #expect(try !screen.shows("Sheet text"))
      try screen.clickControl(at: 1)
      #expect(try screen.shows("Sheet text"))
      if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
    }

    @Test("Reads the toolbar apart from the content, and follows its state")
    func toolbar() throws {
      let title = ToolbarTitle()
      let screen = OffscreenWindow(NSTextField(labelWithString: "Content"), width: 400, height: 200)
      defer { screen.close() }
      #expect(try screen.toolbarText().isEmpty, "a window with no titlebar has no toolbar")
      screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      title.install(in: screen.window)
      screen.settle(0.5)
      #expect(try screen.toolbarText() == ["Old title"])
      #expect(try !screen.shows("Old title"))
      title.text = "New title"
      screen.settle(0.2)
      #expect(try screen.toolbarText() == ["New title"])
      let shown = try screen.shownText()
      #expect(shown == ["Content"])
    }
  }
#endif
