#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Edit > Paste, which reaches SwiftUI through the hosting view, and the error it can report.
  @Suite("Composer: the Paste command", .serialized)
  @MainActor
  struct ComposerGapsPasteTests {
    private let log = ComposerActionLog()
    private static let file = URL(fileURLWithPath: "/tmp/pasted.txt")

    init() {
      SystemSideEffects.reset()
    }

    private func clipboardFile() {
      let pasteboard = SystemSideEffects.pasteboard
      pasteboard.clearContents()
      pasteboard.setString(Self.file.absoluteString, forType: .fileURL)
    }

    private func clipboardBadImage() {
      let pasteboard = SystemSideEffects.pasteboard
      pasteboard.clearContents()
      pasteboard.setData(Data([1, 2, 3]), forType: .tiff)
    }

    private func paste<Content>(_ screen: OffscreenWindow<Content>) async {
      _ = screen.host.tryToPerform(#selector(NSText.paste(_:)), with: nil)
      await screen.drainTasks()
    }

    private func pasteFile<Content>(
      in screen: OffscreenWindow<Content>, editor: NSTextView, appKit: Bool
    ) async throws {
      guard appKit else {
        await paste(screen)
        return
      }
      let input = try #require(editor as? MacComposerTextEditor.Input)
      let menu = NSMenu(title: "Edit")
      let item = menu.addItem(
        withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      item.target = input
      menu.update()
      #expect(item.isEnabled)
      #expect(input.tryToPerform(#selector(NSText.paste(_:)), with: item))
      await screen.drainTasks()
    }

    @Test("Paste attaches a copied file")
    func composerPastesFile() async throws {
      let model = ComposerScreenModel(state: ComposerViewState())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      clipboardFile()
      await paste(screen)
      #expect(try await screen.eventually { !log.attachments.isEmpty })
      #expect(log.attachments == [.file(url: Self.file)])
      #expect(model.draft.isEmpty)
    }

    @Test("Pasting a file at the caret keeps the tray as its owner", arguments: [false, true])
    func pastedReferences(appKit: Bool) async throws {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
      let file = folder.appendingPathComponent("sample.txt")
      let data = Data("attached bytes".utf8)
      try data.write(to: file)
      let model = ComposerScreenModel(draft: "see @sample.txt today", state: ComposerSamples.idle)
      var actions = log.actions
      actions.extras.pasteTarget = ComposerPasteTarget(owner: model) { name, _, bytes, _ in
        #expect(bytes == data)
        model.state.attachments.append(DraftAttachment(id: "first", title: name, kind: .file))
        return "first"
      }
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: actions).environment(\.usesAppKitComposer, appKit))
      screen.focusEditor()
      defer { screen.close() }
      let editor = try #require(screen.window.firstResponder as? NSTextView)
      editor.setSelectedRange(NSRange(location: 3, length: 0))
      let clipboard = SystemSideEffects.pasteboard
      clipboard.clearContents()
      clipboard.setString(file.absoluteString, forType: .fileURL)
      try await pasteFile(in: screen, editor: editor, appKit: appKit)
      let expected = "see @sample (2).txt @sample.txt today"
      #expect(try await screen.eventually { model.draft == expected })
      #expect(model.state.attachments.map(\.title) == ["sample (2).txt"])
      let watcher = try #require(
        screen.allViews.compactMap { $0 as? ImagePasteWatcher.WatcherView }.first)
      screen.settle()
      #expect(watcher.isActive)
      func isReference() -> Bool {
        let storage = NSAttributedString(attributedString: editor.attributedString())
        return unsafe storage.attribute(.backgroundColor, at: 5, effectiveRange: nil) != nil
      }
      #expect(try await screen.eventually { isReference() })
      #expect(
        editor.selectedRange() == NSRange(location: "see @sample (2).txt".utf16.count, length: 0))
      #expect(watcher.backspace?() == true)
      #expect(try await screen.eventually { model.draft == "see  @sample.txt today" })
      #expect(model.state.attachments.count == 1)
      editor.undoManager?.undo()
      #expect(try await screen.eventually { model.draft == expected })
      #expect(try await screen.eventually { isReference() })
      model.state.attachments = []
      #expect(try await screen.eventually { !isReference() })
      #expect(model.draft == expected)
      #expect(watcher.backspace?() == false)
    }

    @Test(
      "A large paste references its staged file and a refusal keeps the ordinary paste",
      arguments: [false, true])
    func pastedTextReference(appKit: Bool) async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      var actions = log.actions
      actions.extras.pasteTarget = ComposerPasteTarget(owner: model) { name, type, bytes, text in
        guard model.state.attachments.isEmpty else { return nil }
        #expect(type == "text/plain" && text && bytes.count == 4_000)
        model.state.attachments.append(DraftAttachment(id: "text", title: name, kind: .file))
        return "text"
      }
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: actions).environment(\.usesAppKitComposer, appKit))
      screen.focusEditor()
      defer { screen.close() }
      let watcher = try #require(
        screen.allViews.compactMap { $0 as? ImagePasteWatcher.WatcherView }.first)
      let text = String(repeating: "a", count: 4_000)
      let editor = try #require(screen.window.firstResponder as? NSTextView)
      let board = SystemSideEffects.pasteboard
      if appKit {
        board.clearContents()
        #expect(board.setString(text, forType: .string))
        editor.paste(nil)
      } else {
        #expect(watcher.pasteText?(text) == true)
      }
      #expect(try await screen.eventually { model.draft == "@pasted-text.txt " })
      if appKit {
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.paste(nil)
        #expect(try await screen.eventually { model.draft == "@pasted-text.txt " + text })
      } else {
        #expect(watcher.pasteText?(text) == false)
      }
      #expect(model.state.attachments.count == 1)
    }

    @Test("Paste attaches a copied file in the CLI composer")
    func cliPastesFile() async throws {
      let screen = try cliComposerScreen(ComposerViewState(), actions: log.actions)
      defer { screen.close() }
      screen.focusEditor()
      clipboardFile()
      await paste(screen)
      #expect(try await screen.eventually { !log.attachments.isEmpty })
      #expect(log.attachments == [.file(url: Self.file)])
    }

    @Test("An image that can't be read is reported in the CLI composer, and can be dismissed")
    func cliReportsUnreadable() async throws {
      let screen = try cliComposerScreen(ComposerViewState(), actions: log.actions)
      defer { screen.close() }
      screen.focusEditor()
      clipboardBadImage()
      await paste(screen)
      #expect(try await screen.eventually { try screen.shows("could not be read as an image") })
      #expect(log.attachments.isEmpty)
      // The banner's Copy, then its Dismiss.
      try screen.tapButton(1)
      #expect(try await screen.eventually { try !screen.shows("could not be read as an image") })
    }

    @Test("The CLI composer says why it can't take a paste")
    func cliSaysWhyNot() async throws {
      var actions = log.actions
      actions.addAttachments = nil
      let screen = try cliComposerScreen(ComposerViewState(), actions: actions)
      defer { screen.close() }
      screen.focusEditor()
      clipboardFile()
      await paste(screen)
      #expect(try await screen.eventually { try screen.shows("can't take attachments") })
    }
  }

  /// The keys and VoiceOver actions on the editors that no other suite reaches.
  @Suite("Composer: editor actions", .serialized)
  @MainActor
  struct ComposerGapsEditorActionTests {
    private let log = ComposerActionLog()

    init() {
      SystemSideEffects.reset()
    }

    @Test("Mac composer sizing follows wrapping, the final caret line, and the height limit")
    func macEditorHeight() {
      let measure = ComposerDraftMeasurement()
      func height(_ draft: String, at width: CGFloat, limit: CGFloat = 160) -> CGFloat {
        measure.height(
          of: draft, width: width, limit: limit, font: .systemFont(ofSize: 15), leading: 5)
      }
      let one = height("a", at: 180)
      #expect(one > 0)
      #expect(height("", at: 180) == one)
      let words = "one two three four five six"
      let narrow = height(words, at: 55)
      #expect(narrow > height(words, at: 300))
      #expect(height(words, at: 55) == narrow)
      for ending in ["\u{0a}", "\r\n", "\u{2029}"] {
        #expect(height("a" + ending, at: 180) > one)
      }
      let pasted = String(repeating: "👩🏽‍💻 long line\n", count: 2_000)
      #expect(height(pasted, at: 60, limit: 80) == 80)
      #expect(height("a", at: 60, limit: 80) == one)
    }

    @Test("VoiceOver's Expand Editor gives the editor more room, and Collapse takes it back")
    func expandFromVoiceOver() throws {
      let screen = openComposer(ComposerScreenModel(state: ComposerViewState()), log.actions)
      defer { screen.close() }
      let scroll = try #require(screen.textView?.enclosingScrollView)
      let usual = scroll.frame.height
      try screen.withAccessibilityTree {
        let editor = try screen.accessibilityElement("composer-input")
        let expand = try screen.customAction("Expand Editor", of: editor)
        #expect(expand.handler?() == true)
        #expect(MainLoop.settle(until: { scroll.frame.height > usual }))
        let expanded = try screen.accessibilityElement("composer-input")
        let collapse = try screen.customAction("Collapse Editor", of: expanded)
        #expect(collapse.handler?() == true)
        #expect(MainLoop.settle(until: { scroll.frame.height == usual }))
      }
    }

    @Test("Up in an empty CLI composer recalls the previous prompt; Down goes back")
    func cliArrowsRecall() throws {
      log.prompts = ["earlier prompt"]
      var actions = log.actions
      actions.extras.history = log.history
      let screen = try cliComposerScreen(ComposerViewState(), actions: actions)
      defer { screen.close() }
      screen.focusEditor()
      let editor = try #require(screen.textView)
      try screen.pressUp()
      #expect(editor.string == "earlier prompt")
      try screen.pressDown()
      #expect(editor.string.isEmpty)
    }
  }

  /// The Mac's own dictation, which Mic starts.
  @Suite("Composer: system dictation", .serialized)
  @MainActor
  struct ComposerGapsDictationTests {
    private let log = ComposerActionLog()

    init() {
      SystemSideEffects.reset()
      DictationStub.install()
      DictationStub.count = 0
    }

    private func composer() -> (OffscreenWindow<ComposerScreen>, ComposerActions) {
      let actions = log.actions
      return (openComposer(ComposerScreenModel(state: ComposerViewState()), actions), actions)
    }

    @Test("Mic starts dictation in the focused editor")
    func startsInTheEditor() async throws {
      let (screen, _) = composer()
      defer { screen.close() }
      #expect(screen.window.firstResponder is NSTextView)
      try screen.tapButton(0)
      #expect(try await screen.eventually { DictationStub.count == 1 })
      #expect(screen.window.firstResponder is NSTextView)
      #expect(try !screen.shows("Dictation is unavailable"))
    }

    @Test("With nothing to take dictation, Mic says how to turn it on")
    func reportsUnavailable() async throws {
      let (screen, _) = composer()
      defer { screen.close() }
      DictationStub.isAccepted = false
      defer { DictationStub.isAccepted = true }
      try screen.tapButton(0)
      #expect(try await screen.eventually { try screen.shows("Dictation is unavailable") })
    }
  }
#endif
