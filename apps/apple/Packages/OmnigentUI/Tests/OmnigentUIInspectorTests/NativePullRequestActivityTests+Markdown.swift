#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension NativePullRequestActivityTests {
    @Test("Linked comments keep their quote, selection and table through a resize")
    func selectableBlocks() async throws {
      let source = """
        See [the notes](https://example.test/notes).

        > Please check the package.

        | Package | Result |
        | ------- | -----: |
        | Library | Passed |
        """
      var opened: [URL] = []
      var context = NativeViewContext()
      context.openURL = { opened.append($0) }
      let view = comment(source).makeView(in: context)
      let screen = OffscreenWindow(view, width: 480, height: 500)
      defer { screen.close() }
      await screen.settleTasks()
      let card = try #require(screen.allViews.compactMap { $0 as? PullRequestCommentView }.first)
      let body = try #require(card.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      #expect(card.subviews.count == 2 && card.subviews.contains { $0 is PullRequestActivityFace })
      let text = try #require(body.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let grid = try #require(body.subviews.compactMap { $0 as? TranscriptTableGridView }.first)
      #expect(text.textView.string.contains("Please check the package."))
      #expect(
        grid.markdownTable?.rows.first?.map { String($0.characters) } == ["Library", "Passed"])
      let link = try #require(text.linkRects.first)
      let point = CGPoint(x: link.rect.midX, y: link.rect.midY)
      try screen.click(text.textView.convert(point, to: screen.host))
      #expect(opened.map(\.absoluteString) == ["https://example.test/notes"])
      let selection = NSRange(location: 0, length: 3)
      text.textView.setSelectedRange(selection)
      let width = body.frame.width
      screen.window.setContentSize(CGSize(width: 300, height: 500))
      await screen.settleTasks()
      #expect(body.frame.width < width)
      #expect(text.isDescendant(of: card) && text.textView.selectedRange() == selection)
      #expect(grid.isDescendant(of: card) && grid.frame.maxX <= body.bounds.width)
      #expect(grid.frame.minY >= text.frame.maxY && body.bounds.height >= grid.frame.maxY)
    }

    @Test("Wrapping review code moves the provider controls and resizes the activity row")
    func codeWrap() async throws {
      var extras = PullRequestPanelExtras()
      extras.commentTools = { _ in contentLabel("Review actions", font: .systemFont(ofSize: 14)) }
      let line = String(repeating: "example ", count: 24)
      let source = "A suggestion\n\n```swift\nlet value = \"\(line)\"\n```"
      let host = comment(source, extras: extras).makeView()
      let screen = OffscreenWindow(host, width: 380, height: 580)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacPRActivityTable }.first)
      let card = try #require(screen.allViews.compactMap { $0 as? PullRequestCommentView }.first)
      let body = try #require(card.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      let tools = try #require(card.subviews.first { $0.frame.minY > body.frame.maxY })
      let controls = try #require(screen.allViews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let wrapped = table.rect(ofRow: 0).height
      let top = tools.frame.minY
      #expect(controls.isDescendant(of: body) && controls.wrapsLines)
      #expect(controls.downloadButton.accessibilityIdentifier() == "markdown.code.download")
      try screen.click(controls.wrapButton)
      await screen.settleTasks()
      #expect(!controls.wrapsLines && table.rect(ofRow: 0).height < wrapped)
      #expect(tools.frame.minY < top && tools.frame.minY > body.frame.maxY)
      try screen.click(controls.wrapButton)
      await screen.settleTasks()
      #expect(table.rect(ofRow: 0).height == wrapped && tools.frame.minY == top)
      comment("\(source)\n\n![Preview](data:image/png;base64,AAAA)").update(host, in: .init())
      await screen.settleTasks()
      #expect(card.subviews.count == 1 && !body.isDescendant(of: card))
      comment("Resolved").update(host, in: .init())
      await screen.settleTasks()
      #expect(card.subviews.count == 2 && !body.isDescendant(of: card))
      #expect(!tools.isDescendant(of: card))
      #expect(
        card.subviews.contains { ($0 as? MessageTextContentView)?.textView.string == "Resolved" })
    }
  }
#endif
