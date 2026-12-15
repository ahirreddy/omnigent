#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite struct MobileToolDiffTests {
    private func range(of value: String, in text: String) throws -> NSRange {
      let match = try #require(text.range(of: value))
      return NSRange(match, in: text)
    }

    @Test func replacingLinesPreservesOnlyMatchingSelectedText() throws {
      let view = MobileToolDiffView()
      let text = try #require(view.subviews.compactMap { $0 as? UITextView }.first)
      let initial = try #require(DiffSummary.parse("@@ -1 +1 @@\n-old\n+new"))
      let longer = try #require(DiffSummary.parse("@@ -1 +1 @@\n-old\n+new\n+more"))
      let replaced = try #require(DiffSummary.parse("@@ -1 +1 @@\n-was\n+now\n+more"))
      let environment = NativeViewContext()
      view.show(initial.lines[...], font: environment.font(.body), wraps: true, in: environment)
      let selected = try range(of: "-old\n+new", in: text.text)
      text.selectedRange = selected
      view.show(longer.lines[...], font: environment.font(.title1), wraps: false, in: environment)
      #expect(text.selectedRange == selected)
      view.show(replaced.lines[...], font: environment.font(.title1), wraps: false, in: environment)
      #expect(text.selectedRange.length == 0)
    }

    @Test func rowTintsReachTheViewportEdges() async throws {
      let patch = try #require(DiffSummary.parse("@@ -1 +1 @@\n-removed\n+added\n context"))
      let screen = try InProcessWindow(
        view: DiffView(
          diff: patch, codeFont: .monospacedSystemFont(ofSize: 17, weight: .regular),
          wrapsLines: true
        ).makeView(in: NativeViewContext()),
        width: 360, height: 440)
      defer { screen.close() }
      await screen.settle()
      let view = try #require(screen.views(MobileToolDiffView.self).first)
      let text = try #require(screen.views(UITextView.self).first)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
        view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
      }
      let bitmap = try #require(image.cgImage)
      func pixel(at column: CGFloat, on line: String) throws -> [UInt8] {
        let offset = try range(of: line, in: text.text).location
        let position = try #require(text.position(from: text.beginningOfDocument, offset: offset))
        let row = floor(text.caretRect(for: position).midY)
        let cut = try #require(bitmap.cropping(to: CGRect(x: column, y: row, width: 1, height: 1)))
        let options =
          CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
          let context = try #require(
            unsafe CGContext(
              data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: options))
          context.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
      }
      for column in [4, view.bounds.width - 5] {
        let added = try pixel(at: column, on: "+added")
        let removed = try pixel(at: column, on: "-removed")
        let context = try pixel(at: column, on: " context")
        #expect(added[1] > added[0] && removed[0] > removed[1])
        #expect(added != context && removed != context)
      }
    }

    @Test func compactDecisionExpandsAndWrapsWithoutLosingText() async throws {
      let long = "+" + String(repeating: "value ", count: 35) + " 👩🏽‍💻"
      let lines = [
        "--- a/example", "+++ b/example", "+one", "-two", long, " context", "", "+last", "",
      ]
      let context = NativeViewContext().setting(\.layoutWidth, .compact)
      let preview = PreviewBlock(text: lines.joined(separator: "\n")).makeView(in: context)
      let screen = try InProcessWindow(view: NativeStack(views: [preview]), width: 360, height: 720)
      defer { screen.close() }
      await screen.settle()
      let view = try #require(screen.views(MobileToolDiffView.self).first)
      let text = try #require(screen.views(UITextView.self).first)
      #expect(text.text == lines.prefix(6).joined(separator: "\n"))
      let foldedHeight = view.bounds.height
      #expect(view.contentSize.width == view.bounds.width)
      #expect(!text.isEditable && text.isSelectable)
      try await screen.activate("preview-show-all")
      #expect(screen.views(UITextView.self).first === text)
      #expect(text.text == lines.joined(separator: "\n"))
      #expect(view.bounds.height > foldedHeight)
      #expect(view.size(fitting: 500).height < view.size(fitting: 300).height)
      let selected = "👩🏽‍💻\n context\n\n+last"
      text.selectedRange = try range(of: selected, in: text.text)
      let selection = try #require(text.selectedTextRange)
      #expect(text.text(in: selection) == selected)
      if Bundle.main.bundleURL.pathExtension == "app" {
        text.copy(nil)
        #expect(UIPasteboard.general.string == selected)
      }
    }

    @Test func toolOutputScrollsSidewaysInsideVerticalHistory() async throws {
      let long = "+" + String(repeating: "value ", count: 45) + "end"
      let lines = ["@@ -1,1 +1,2 @@", "-old", "+new", long]
      let details = DetailSectionsView(
        sections: [
          .init(id: "output", title: "Output", text: lines.joined(separator: "\n"), isCode: true)
        ],
        rowID: "run")
      let history = NativeStack(views: [details.makeView(in: .init())])
      history.append(UIView(), fixed: 1200)
      let screen = try InProcessWindow(
        view: NativeScrollPane(content: history), width: 360, height: 650)
      defer { screen.close() }
      await screen.settle()
      let scroll = try #require(screen.views(MobileToolDiffView.self).first)
      let text = try #require(screen.views(UITextView.self).first)
      let outer = try #require(
        screen.views(UIScrollView.self).first { $0.contentSize.height - $0.bounds.height > 500 })
      let width = scroll.contentSize.width
      #expect(width > scroll.bounds.width * 2)
      let selected = try range(of: "end", in: text.text)
      text.selectedRange = selected
      scroll.setContentOffset(CGPoint(x: width - scroll.bounds.width, y: 0), animated: false)
      outer.setContentOffset(CGPoint(x: 0, y: 100), animated: false)
      await screen.settle()
      #expect(scroll.contentOffset.x > 0 && scroll.contentOffset.y == 0)
      #expect(outer.contentOffset.y == 100 && outer.contentOffset.x == 0)
      #expect(text.selectedRange == selected)
      let end = text.caretRect(for: text.endOfDocument)
      #expect(end.maxX >= text.textContainerInset.left && end.minX < text.bounds.maxX)
    }
  }
#endif
