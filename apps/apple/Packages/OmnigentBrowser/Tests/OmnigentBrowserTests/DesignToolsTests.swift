import CoreGraphics
import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
final class FakeDesignPage {
  var hits: [BrowserDesignHit?] = []
  var hitFailure: BrowserError?
  var snapshotFailure: BrowserError?
  private(set) var points: [CGPoint] = []
  var sent: [BrowserDesignRequest] = []
  var sendFailure: BrowserError?
  var url = URL(string: "https://app.example.test/settings?token=x")
  var viewport = BrowserDesignViewport(origin: .zero, width: 100)
  var viewportFailure: BrowserError?

  func install(in tools: BrowserDesignTools) {
    tools.page = BrowserDesignPageAccess(
      hitTest: { [self] point throws(BrowserError) in
        points.append(point)
        if let hitFailure { throw hitFailure }
        return hits.count > 1 ? hits.removeFirst() : hits.first.flatMap { $0 }
      },
      snapshot: { [self] () throws(BrowserError) -> CGImage in
        if let snapshotFailure { throw snapshotFailure }
        do {
          return try solidImage(width: 200, height: 200)
        } catch {
          throw .snapshotFailed("test image")
        }
      },
      viewport: { [self] () throws(BrowserError) -> BrowserDesignViewport in
        if let viewportFailure { throw viewportFailure }
        return viewport
      })
    tools.send = { [self] request throws(BrowserError) in
      if let sendFailure { throw sendFailure }
      sent.append(request)
    }
    tools.pageURL = { [self] in url }
  }
}

func designHit(_ tag: String = "button", key: String = "e1") -> BrowserDesignHit {
  BrowserDesignHit(
    element: BrowserDesignElement(tag: tag, text: "Buy"),
    rect: CGRect(x: 10, y: 10, width: 30, height: 20), viewport: CGSize(width: 100, height: 100),
    key: key)
}

func solidImage(width: Int, height: Int, gray: CGFloat = 1) throws -> CGImage {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  return try #require(context.makeImage())
}

func pixel(_ image: CGImage, x column: Int, y row: Int) throws -> [Int] {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(
    CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.draw(
    image,
    in: CGRect(x: -column, y: row - image.height + 1, width: image.width, height: image.height))
  let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
  return (0..<3).map { Int(bytes[$0]) }
}

@MainActor
@Suite("Design tools state")
struct DesignToolsTests {
  private func tools(_ page: FakeDesignPage) -> BrowserDesignTools {
    let tools = BrowserDesignTools()
    page.install(in: tools)
    return tools
  }

  @Test func openCloseHoverPickAndSendAnnotation() async throws {
    let page = FakeDesignPage()
    page.hits = [designHit("p"), designHit("button", key: "e1"), designHit("button", key: "e1")]
    let tools = tools(page)
    tools.toggle(.draw)
    tools.beginMark(at: .zero)
    tools.endMark(at: CGPoint(x: 5, y: 5))
    tools.toggle(.annotate)
    #expect(tools.tool == .annotate && tools.marks.isEmpty)

    await tools.hover(at: CGPoint(x: 0.1, y: 0.1))
    #expect(tools.hover?.element.tag == "p")
    await tools.pick(at: CGPoint(x: 0.2, y: 0.3))
    #expect(tools.picked?.hit.element.tag == "button" && tools.hover == nil)
    #expect(tools.annotationBlocked == "Say what should change first.")

    tools.request = "Make it green"
    await tools.sendAnnotation()
    let sent = try #require(page.sent.first)
    #expect(sent.content == .element(designHit().element, request: "Make it green"))
    #expect(try BrowserDesignCapture.image(fromPNG: try #require(sent.screenshotPNG)).width == 92)
    #expect(tools.tool == nil)
  }

  @Test func annotationMovedElementAndFailures() async throws {
    let page = FakeDesignPage()
    page.hits = [designHit(key: "e1"), designHit(key: "e9")]
    let tools = tools(page)
    tools.open(.annotate)
    await tools.pick(at: CGPoint(x: 0.2, y: 0.2))
    tools.request = "Bigger"
    await tools.sendAnnotation()
    #expect(try #require(page.sent.first).screenshotPNG == nil)
    #expect(tools.notice?.message.contains("moved or changed") == true)

    page.hits = [designHit()]
    page.sendFailure = .designToolFailed("No session here.")
    tools.open(.annotate)
    await tools.pick(at: CGPoint(x: 0.2, y: 0.2))
    tools.request = "Bigger"
    await tools.sendAnnotation()
    #expect(tools.tool == .annotate && tools.notice?.isError == true)

    page.hitFailure = .scriptFailed(message: "blocked")
    await tools.hover(at: CGPoint(x: 0.5, y: 0.5))
    #expect(tools.tool == nil && tools.notice?.isError == true)
  }

  @Test func drawMarksUndoSendAndSnapshotFailure() async throws {
    let page = FakeDesignPage()
    let tools = tools(page)
    tools.open(.draw)
    tools.beginMark(at: CGPoint(x: 1, y: 1))
    tools.endMark(at: CGPoint(x: 1, y: 1))
    #expect(tools.marks.isEmpty)

    tools.shape = .arrow
    tools.color = .green
    tools.beginMark(at: CGPoint(x: 1, y: 1))
    tools.endMark(at: CGPoint(x: 50, y: 50))
    #expect(tools.addText(" Wider ", at: CGPoint(x: 9, y: 9)) && tools.marks.count == 2)
    tools.undo()
    #expect(tools.marks.count == 1)

    page.snapshotFailure = .snapshotFailed("busy")
    await tools.sendDrawing()
    #expect(page.sent.isEmpty && tools.marks.count == 1 && tools.notice != nil)

    page.snapshotFailure = nil
    tools.note = "Align these"
    await tools.sendDrawing()
    let sent = try #require(page.sent.first)
    #expect(sent.content == .drawing(note: "Align these", marks: 1))
    #expect(try BrowserDesignCapture.image(fromPNG: try #require(sent.screenshotPNG)).width == 200)
    #expect(tools.tool == nil)
  }

  @Test func marksTrackViewportScrollZoomAndNavigationClosesTool() async throws {
    let page = FakeDesignPage()
    page.viewport = BrowserDesignViewport(origin: CGPoint(x: 0, y: 200), width: 50)
    let tools = tools(page)
    tools.open(.draw)
    tools.beginMark(at: tools.pagePoint(CGPoint(x: 10, y: 10), viewWidth: 100))
    tools.endMark(at: tools.pagePoint(CGPoint(x: 40, y: 10), viewWidth: 100))
    await tools.refreshViewport()
    let points = try #require(tools.marks.first?.points)
    #expect(points == [CGPoint(x: 5, y: 205), CGPoint(x: 20, y: 205)])
    #expect(
      points.map { tools.shownViewport(viewWidth: 100).viewPoint($0, viewWidth: 100) } == [
        CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 10),
      ])

    page.viewportFailure = .scriptFailed(message: "busy")
    await tools.refreshViewport()
    #expect(tools.tool == .draw && tools.notice?.isError == true)

    page.url = URL(string: "https://app.example.test/other")
    tools.pageMayHaveChanged()
    #expect(tools.tool == nil && tools.notice?.message == BrowserDesignTools.pageChangedNotice)
  }
}

@Suite("Design tools capture, picker, and viewport")
struct DesignCaptureAndPickerTests {
  private static func answer(
    element: String =
      ##"{"tag":"p","id":"#blurb","classes":".note","text":"Hello there","testId":"","ariaLabel":"Greeting","role":"note"}"##,
    rect: String = #"{"x":10,"y":20,"width":100,"height":40}"#,
    viewport: String = #"{"width":800,"height":600}"#, key: String = #""e1""#
  ) -> BrowserScriptValue {
    .string(#"{"element":\#(element),"rect":\#(rect),"viewport":\#(viewport),"key":\#(key)}"#)
  }

  @Test func elementCropOffScreenDrawingCompositeAndSizeLimit() throws {
    let viewport = CGSize(width: 800, height: 600)
    let pixels = CGSize(width: 1600, height: 1200)
    #expect(
      try BrowserDesignCapture.elementCrop(
        CGRect(x: 100, y: 50, width: 200, height: 40), viewport: viewport, imageSize: pixels)
        == CGRect(x: 184, y: 84, width: 432, height: 112))
    #expect(throws: BrowserError.snapshotFailed("The element isn't on screen.")) {
      try BrowserDesignCapture.elementCrop(
        CGRect(x: 900, y: 10, width: 50, height: 50), viewport: viewport, imageSize: viewport)
    }

    let mark = BrowserDesignMark(
      kind: .rectangle, points: [CGPoint(x: 10, y: 30), CGPoint(x: 40, y: 50)], color: .red)
    let png = try BrowserDesignCapture.drawingPNG(
      snapshot: try solidImage(width: 200, height: 100), marks: [mark],
      viewport: BrowserDesignViewport(origin: CGPoint(x: 0, y: 20), width: 100))
    let image = try BrowserDesignCapture.image(fromPNG: png)
    let marked = try pixel(image, x: 20, y: 40)
    #expect(marked[0] > 200 && marked[1] < 120 && marked[2] < 120)
    #expect(try pixel(image, x: 50, y: 40) == [255, 255, 255])

    let big = try solidImage(width: 400, height: 400)
    let full = try BrowserDesignCapture.pngData(big)
    let smaller = try BrowserDesignCapture.pngData(big, limit: full.count - 1)
    #expect(try BrowserDesignCapture.image(fromPNG: smaller).width == 200)
    #expect(throws: BrowserError.snapshotFailed("The screenshot is too large to send.")) {
      try BrowserDesignCapture.pngData(big, limit: 1)
    }
  }

  @Test func pickerScriptHitParsingClampingAndMalformedRejection() throws {
    let script = try #require(BrowserDesignPicker.script(at: CGPoint(x: 0.25, y: 1.5)))
    #expect(script.contains("at(0.25 * width, 1.0 * height)"))
    #expect(BrowserDesignPicker.script(at: CGPoint(x: Double.nan, y: 0)) == nil)

    let hit = try #require(try BrowserDesignPicker.hit(from: Self.answer()))
    #expect(hit.element.tag == "p" && hit.element.id == "#blurb" && hit.key == "e1")
    #expect(
      hit.rect(in: CGSize(width: 1600, height: 1200))
        == CGRect(x: 20, y: 40, width: 200, height: 80))
    #expect(try BrowserDesignPicker.hit(from: .string("null")) == nil)

    let long = String(repeating: "a", count: 5000)
    let clamped = try #require(
      try BrowserDesignPicker.hit(
        from: Self.answer(element: #"{"tag":7,"text":"\#(long)","role":null}"#)))
    #expect(clamped.element.tag.isEmpty && clamped.element.text.count == BrowserDesignPicker.fieldLimit)

    for bad: BrowserScriptValue in [
      .bool(true), .string("not json"), Self.answer(viewport: #"{"width":0,"height":600}"#),
    ] {
      #expect(throws: BrowserError.self) { try BrowserDesignPicker.hit(from: bad) }
    }
  }

  @Test func viewportParsingAndCoordinateMapping() throws {
    let read = try BrowserDesignViewport.viewport(
      from: .string(#"{"x":12.5,"y":300,"width":640}"#))
    #expect(read == BrowserDesignViewport(origin: CGPoint(x: 12.5, y: 300), width: 640))
    for bad: BrowserScriptValue in [.string(#"{"x":0,"y":0,"width":0}"#), .string("null"), .number(3)] {
      #expect(throws: BrowserError.self) { try BrowserDesignViewport.viewport(from: bad) }
    }

    let viewport = BrowserDesignViewport(origin: CGPoint(x: 10, y: 200), width: 200)
    let page = viewport.pagePoint(CGPoint(x: 100, y: 50), viewWidth: 400)
    #expect(page == CGPoint(x: 60, y: 225))
    #expect(viewport.viewPoint(page, viewWidth: 400) == CGPoint(x: 100, y: 50))
    #expect(page.applying(viewport.transform(toWidth: 800)) == CGPoint(x: 200, y: 100))
  }
}

@MainActor
@Suite("Design tools on WebKit", .serialized)
struct DesignPickerWebKitTests {
  #if os(macOS)
    init() { SystemSideEffects.install() }
  #endif

  @Test func pickerRunsInIsolatedWorldAndViewportFollowsScrollAndZoom() async throws {
    let directory = try temporaryDirectory()
    let page = directory.appending(path: "page.html")
    try """
    <!doctype html><title>Picker</title><body style="margin:0;height:3000px">
    <button id=go class="primary large" data-testid=buy aria-label="Buy now"
      style="position:absolute;left:0;top:0;width:200px;height:100px">Buy</button>
    <script>JSON.stringify = () => 'tampered'; document.elementFromPoint = () => null;</script>
    </body>
    """.write(to: page, atomically: true, encoding: .utf8)
    let tab = try SystemBrowserEngine().makeTab(
      profile: .ephemeral("design-picker"), initialURL: page)
    defer { tab.close() }
    tab.platformView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    #expect(try await waitUntil { !tab.state.isLoading && tab.state.title == "Picker" })
    #expect(tab.evaluatesInIsolatedWorld)

    let script = try #require(BrowserDesignPicker.script(at: CGPoint(x: 0.1, y: 0.1)))
    let hit = try #require(
      try BrowserDesignPicker.hit(from: try await tab.evaluateIsolatedJavaScript(script)))
    #expect(hit.element.tag == "button" && hit.element.id == "#go" && hit.element.testID == "buy")
    #expect(hit.rect == CGRect(x: 0, y: 0, width: 200, height: 100))
    #expect(
      try await tab.evaluateJavaScript("typeof window.omnigentElementNext") == .string("undefined"))

    let readViewport = { () async throws -> BrowserDesignViewport in
      try BrowserDesignViewport.viewport(
        from: try await tab.evaluateIsolatedJavaScript(BrowserDesignViewport.script))
    }
    #expect(try await readViewport() == BrowserDesignViewport(origin: .zero, width: 400))
    _ = try await tab.evaluateJavaScript("window.scrollTo(0, 300); 0")
    #expect(try await readViewport().origin == CGPoint(x: 0, y: 300))
    tab.setZoomFactor(2)
    var zoomed = try await readViewport()
    for _ in 0..<100 where zoomed.width != 200 {
      try await Task.sleep(for: .milliseconds(20))
      zoomed = try await readViewport()
    }
    #expect(zoomed.width == 200)
  }
}
