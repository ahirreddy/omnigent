#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Code block headers", .serialized)
  struct CodeBlockHeaderTests {
    private func header(language: String?, width: CGFloat) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        CodeBlockView(code: "let answer = 42", language: language).makeView(in: .init()),
        width: width, height: 200)
    }

    @Test("the header names the language and the copy control on one line")
    func wideHeader() throws {
      let screen = header(language: "swift", width: 480)
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows("Swift"))
      let copy = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Copy code"
        })
      #expect(copy.title == "Copy code" && copy.imagePosition == .imageLeading)
      let controls = screen.controlFrames { $0 is NSButton }
      try #require(controls.count == 3)
      let centers = Set(controls.map { Int($0.midY.rounded()) })
      #expect(centers.count == 1, "\(controls)")
    }

    @Test("a fence with no language still says Code")
    func noLanguage() throws {
      let screen = header(language: nil, width: 480)
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows("Code"))
    }

    @Test("too narrow for its title, the copy control stays a single-line icon")
    func narrowHeader() throws {
      let screen = header(language: "swift", width: 150)
      defer { screen.close() }
      screen.settle()
      let controls = screen.controlFrames { $0 is NSButton }
      try #require(controls.count == 3)
      #expect(try screen.shows("Swift"))
      #expect(controls[2].width <= Theme.Control.target + 1, "\(controls)")
      let centers = Set(controls.map { Int($0.midY.rounded()) })
      #expect(centers.count == 1, "\(controls)")
      let tallest = try #require(controls.map(\.height).max())
      #expect(tallest <= Theme.Control.target + 1, "\(controls)")
    }

    @Test("A bounded code block keeps selection, scrolls both axes and copies the newest result")
    func boundedToolOutput() throws {
      let domain = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: domain))
      defer { defaults.removePersistentDomain(forName: domain) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      let context = NativeViewContext().setting(\.settingsDefaults, defaults)
      func result(_ text: String) -> CodeBlockView {
        CodeBlockView(code: text, language: nil, maxLines: 30)
      }
      let first = "🐈\t" + String(repeating: "long line ", count: 45)
      let output = ([first] + (1...72).map { "line \($0)" }).joined(separator: "\n")
      let view = result(output).makeView(in: context)
      let screen = OffscreenWindow(NativeStack(views: [view]), width: 280, height: 700)
      defer { screen.close() }
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let text = panel.textView
      let visible = panel.scroll.contentView
      #expect(text.string == output && text.isSelectable && !text.isEditable)
      #expect(panel.frame.height < text.frame.height)
      #expect(abs(text.frame.width - visible.bounds.width) < 1)
      try screen.click(header.wrapButton)
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(text.frame.width > 2 * visible.bounds.width)
      #expect(text.frame.width < CGFloat(first.utf16.count) * 32)
      visible.scroll(to: CGPoint(x: 120, y: 90))
      #expect(visible.bounds.minX > 0 && visible.bounds.minY > 0)
      try screen.click(header.wrapButton)
      #expect(visible.bounds.minX == 0 && header.wrapsLines)
      let selection = NSRange(location: 0, length: 2)
      text.setSelectedRange(selection)
      let updated = output + "\u{301}\ncomplete"
      result(updated).update(view, in: context)
      screen.settle()
      #expect(screen.allViews.contains(panel) && text.string == updated)
      #expect(text.selectedRange() == selection)
      text.copy(nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "🐈")
      try screen.click(header.copyButton)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == updated)
      #expect(header.copyButton.accessibilityLabel() == "Copied")
      result("different\nresult").update(view, in: context)
      screen.settle()
      #expect(text.selectedRange().length == 0 && text.string == "different\nresult")
    }

    @Test("A short bounded block fits its source, including a final empty line")
    func boundedHeight() throws {
      let view = CodeBlockView(code: "let x = 1", language: "swift", maxLines: 12).makeView(
        in: .init())
      let screen = OffscreenWindow(
        view,
        width: 150, height: 500)
      defer { screen.close() }
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let firstHeight = panel.height(for: 150)
      #expect(header.copyButton.imagePosition == .imageOnly)
      let container = try #require(unsafe panel.textView.textContainer)
      let laidOut = container.containerSize
      _ = panel.height(for: 60)
      #expect(container.containerSize == laidOut)
      CodeBlockView(code: "let x = 1\n", language: "swift", maxLines: 12).update(view, in: .init())
      screen.settle()
      #expect(panel.height(for: 150) > firstHeight)
      #expect(panel.textView.string == "let x = 1\n")
    }

    @Test("A fence keeps its natural width and all its lines in size-to-fit containers")
    func standaloneIdealSize() throws {
      let domain = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: domain))
      defer { defaults.removePersistentDomain(forName: domain) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      func size(_ code: String) -> CGSize {
        let context = NativeViewContext().setting(\.settingsDefaults, defaults)
        return CodeBlockView(code: code, language: "swift").makeView(in: context)
          .contentSizeThatFits()
      }
      let short = size("let x = 1")
      let wide = size(String(repeating: "let result = 42 ", count: 12))
      let many = size(String(repeating: "let x = 1\n", count: 50))
      #expect(
        short.width >= 3 * Theme.Control.target
          && short.height > MessageTextBuilder.codeHeaderHeight)
      #expect(wide.width > short.width && wide.height == short.height)
      #expect(
        many.width == short.width
          && many.height > short.height + 49 * TypeRamp(body: TypeRamp.defaultBody).codeLineHeight)
    }

    @Test("A right-to-left bounded code header leads with its language and keeps JSON selectable")
    func mirroredBoundedHeader() throws {
      let code = #"{"answer":42}"#
      let screen = OffscreenWindow(
        CodeBlockView(code: code, language: "json", maxLines: 30)
          .makeView(in: .init().setting(\.layoutDirection, .rightToLeft)), width: 400, height: 120)
      defer { screen.close() }
      screen.settle()
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let language = try #require(header.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(language.stringValue == "JSON" && language.frame.minX > header.wrapButton.frame.maxX)
      #expect(header.wrapButton.frame.minX > header.downloadButton.frame.maxX)
      #expect(header.downloadButton.frame.minX > header.copyButton.frame.maxX)
      #expect(panel.textView.isSelectable && panel.textView.string == code)
    }

    @Test("copying from a narrow header still copies the code")
    func narrowCopy() throws {
      let screen = header(language: nil, width: 150)
      defer { screen.close() }
      screen.settle()
      let copy = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Copy code"
        })
      try screen.click(copy)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "let answer = 42")
    }
  }
#endif
