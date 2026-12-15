#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  extension TranscriptTableTextCellGapsTests {
    @Test("A native design subject wraps long selectors and clears the screenshot note on reuse")
    func annotationDesign() throws {
      let style = textCellStyle(
        textCellEnvironment {
          $0.layoutDirection = .rightToLeft
          $0.dynamicTypeSize = .init(scale: 28.0 / 17)
        })
      let request = DesignRequest(
        kind: .element, request: "Make it red", element: "button#submit",
        elementText: "Submit the completed order", noScreenshot: true)
      let part = TranscriptTableAccessory.designSubject(request)
      let renderer = TranscriptTableAccessoryRenderer(part, style: style, width: 180)
      let annotation = try #require(renderer.make(style: style) as? MacMessageAnnotation)
      annotation.show(part, rowID: "first", width: 180)
      let caption = try #require(annotation.subviews.compactMap { $0 as? NSTextField }.first)
      let image = try #require(annotation.subviews.compactMap { $0 as? NSImageView }.first)
      #expect(annotation.accessibilityIdentifier() == "design-request-subject")
      #expect(annotation.accessibilityLabel()?.contains(DesignRequest.noScreenshotNote) == true)
      #expect(caption.stringValue == request.subject && caption.frame.maxX < image.frame.minX)
      let narrow = annotation.idealSize
      annotation.show(part, rowID: "first", width: 620)
      #expect(narrow.width <= 180 && narrow.height > annotation.idealSize.height)
      let drawing = DesignRequest(kind: .drawing, request: "Update", page: "example.com")
      annotation.show(.designSubject(drawing), rowID: "second", width: 620)
      #expect(annotation.accessibilityLabel() == drawing.subject)
      #expect(!annotation.subviews.contains { $0 is NSButton && !$0.isHidden })
    }

    @Test("Message part disclosures follow their row and title across cell reuse")
    func annotationDisclosure() throws {
      let store = TranscriptDisclosures()
      let environment = textCellEnvironment { $0.transcriptDisclosures = store }
      let style = textCellStyle(environment)
      let view = MacMessageAnnotation(style: style)
      let window = OffscreenWindow(view, width: 320, height: 240)
      defer { window.close() }
      let detail = DetailSection(id: "code", title: "Raw", text: "safe text", isCode: true)
      let activity = Activity(kind: .unknown, title: "Audio", details: [detail])
      let item = TranscriptTableAccessory.unsupported(activity)
      view.show(item, rowID: "first", width: 320)
      let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
      #expect(button.accessibilityIdentifier() == "unsupported-content-first")
      #expect(button.accessibilityValue() as? String == "Collapsed")
      let closed = view.idealSize
      #expect(button.accessibilityPerformPress())
      #expect(button.accessibilityValue() as? String == "Expanded")
      let opened = view.idealSize
      #expect(opened.height > closed.height)
      let body = try #require(view.subviews.compactMap { $0 as? MacToolRawSections }.first)
      #expect(body.subviews.first?.accessibilityIdentifier() == "activity-detail-first-code")
      view.show(item, rowID: "second", width: 320)
      #expect(view.idealSize == closed && !view.subviews.contains(body))
      let empty = Activity(kind: .unknown, title: "Message content")
      view.show(.unsupported(empty), rowID: "first", width: 320)
      #expect(button.accessibilityLabel() == UnsupportedContentView.title(empty.title))
      #expect(!button.accessibilityPerformPress())
      view.show(item, rowID: "first", width: 320)
      #expect(view.idealSize == opened)
      #expect(button.accessibilityPerformPress())
      #expect(view.idealSize == closed)
      #expect(button.accessibilityPerformPress())
      store.reset()
      view.show(item, rowID: "first", width: 320)
      #expect(view.idealSize == closed)
    }
  }
#endif
