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

private typealias Cap = BrowserDesignCapture
private typealias Pick = BrowserDesignPicker
private typealias View = BrowserDesignViewport
private func pnt(_ xVal: Double, _ yVal: Double) -> CGPoint { CGPoint(x: xVal, y: yVal) }

@MainActor
private final class FakeDesignPage {
  var hits: [BrowserDesignHit?] = []
  var hitErr: BrowserError?
  var snapErr: BrowserError?
  var sendErr: BrowserError?
  var viewErr: BrowserError?
  var sent: [BrowserDesignRequest] = []
  var url = URL(string: "https://app.example.test/settings?token=x")
  var viewport = View(origin: .zero, width: 100)
  func makeTools() -> BrowserDesignTools {
    let tools = BrowserDesignTools()
    tools.page = BrowserDesignPageAccess(
      hitTest: { [self] _ throws(BrowserError) in
        if let hitErr { throw hitErr }
        return hits.count > 1 ? hits.removeFirst() : hits.first.flatMap { $0 }
      },
      snapshot: { [self] () throws(BrowserError) -> CGImage in
        if let snapErr { throw snapErr }
        do { return try solidImage(200, 200) } catch { throw .snapshotFailed("img") }
      },
      viewport: { [self] () throws(BrowserError) -> View in
        if let viewErr { throw viewErr }
        return viewport
      })
    tools.send = { [self] req throws(BrowserError) in
      if let sendErr { throw sendErr }
      sent.append(req)
    }
    tools.pageURL = { [self] in url }
    return tools
  }
}
private func designHit(_ tag: String = "button", key: String = "e1") -> BrowserDesignHit {
  BrowserDesignHit(
    element: BrowserDesignElement(tag: tag, text: "Buy"),
    rect: CGRect(x: 10, y: 10, width: 30, height: 20), viewport: CGSize(width: 100, height: 100),
    key: key)
}
private func pixel(_ img: CGImage, _ col: Int, _ row: Int) throws -> [Int] {
  let ctx = try rgbCtx(1, 1, rowBytes: 4)
  ctx.draw(img, in: CGRect(x: -col, y: row - img.height + 1, width: img.width, height: img.height))
  let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
  return (0..<3).map { Int(bytes[$0]) }
}

@MainActor
@Suite("Design tools", .serialized)
struct DesignToolsTests {
  #if os(macOS)
    init() { SystemSideEffects.install() }
  #endif

  @Test func annotateDrawViewportAndErrors() async throws {
    let page = FakeDesignPage()
    page.hits = [designHit("p"), designHit("button", key: "e1"), designHit("button", key: "e1")]
    let tools = page.makeTools()
    let pos = pnt(0.2, 0.2)
    func pickSend(_ req: String) async {
      tools.open(.annotate)
      await tools.pick(at: pos)
      tools.request = req
      await tools.sendAnnotation()
    }
    tools.open(.annotate)
    await tools.hover(at: pnt(0.1, 0.1))
    #expect(tools.tool == .annotate && tools.hover?.element.tag == "p")
    await tools.pick(at: pos)
    #expect(tools.picked?.hit.element.tag == "button" && tools.hover == nil)
    #expect(tools.annotationBlocked == "Say what should change first.")
    tools.request = "Make it green"
    await tools.sendAnnotation()
    let sent = try #require(page.sent.first)
    let shot = try #require(sent.screenshotPNG)
    #expect(sent.content == .element(designHit().element, request: "Make it green"))
    #expect(try Cap.image(fromPNG: shot).width == 92)
    #expect(tools.tool == nil)
    page.sent.removeAll()
    page.hits = [designHit(key: "e1"), designHit(key: "e9")]
    await pickSend("Bigger")
    #expect(page.sent.first?.screenshotPNG == nil)
    #expect(tools.notice?.message.contains("moved") == true)
    page.hits = [designHit()]
    page.sendErr = .designToolFailed("No session.")
    await pickSend("Bigger")
    #expect(tools.tool == .annotate && tools.notice?.isError == true)
    page.hitErr = .scriptFailed(message: "blocked")
    await tools.hover(at: pos)
    #expect(tools.tool == nil && tools.notice?.isError == true)
    (page.sendErr, page.sent) = (nil, [])
    tools.open(.draw)
    (tools.shape, tools.color) = (.arrow, .green)
    tools.beginMark(at: pnt(1, 1))
    tools.endMark(at: pnt(50, 50))
    let addedText = tools.addText(" Wider ", at: pnt(9, 9))
    #expect(addedText && tools.marks.count == 2)
    tools.undo()
    page.snapErr = .snapshotFailed("busy")
    await tools.sendDrawing()
    #expect(page.sent.isEmpty && tools.marks.count == 1 && tools.notice != nil)
    (page.snapErr, tools.note) = (nil, "Align")
    await tools.sendDrawing()
    let draw = try #require(page.sent.first)
    let drawPNG = try #require(draw.screenshotPNG)
    #expect(draw.content == .drawing(note: "Align", marks: 1) && tools.tool == nil)
    #expect(try Cap.image(fromPNG: drawPNG).width == 200)
    page.viewport = View(origin: pnt(0, 200), width: 50)
    tools.open(.draw)
    tools.beginMark(at: tools.pagePoint(pnt(10, 10), viewWidth: 100))
    tools.endMark(at: tools.pagePoint(pnt(40, 10), viewWidth: 100))
    await tools.refreshViewport()
    let pts = try #require(tools.marks.first?.points)
    let mapped = pts.map { tools.shownViewport(viewWidth: 100).viewPoint($0, viewWidth: 100) }
    #expect(pts == [pnt(5, 205), pnt(20, 205)] && mapped == [pnt(10, 10), pnt(40, 10)])
    page.viewErr = .scriptFailed(message: "busy")
    await tools.refreshViewport()
    #expect(tools.tool == .draw && tools.notice?.isError == true)
    page.url = URL(string: "https://app.example.test/other")
    tools.pageMayHaveChanged()
    #expect(tools.tool == nil && tools.notice?.message == BrowserDesignTools.pageChangedNotice)
  }

  @Test func capturePickerViewportAndWebKitIsolation() async throws {
    let defEl = ##"{"tag":"p","id":"#blurb","text":"Hi","role":"note"}"##
    func ans(_ elm: String = defEl, vpStr: String = #"{"width":800,"height":600}"#)
      -> BrowserScriptValue
    {
      .string(
        #"{"element":\#(elm),"rect":{"x":10,"y":20,"width":100,"height":40},"viewport":\#(vpStr),"key":"e1"}"#
      )
    }
    let (view, bigSize) = (CGSize(width: 800, height: 600), CGSize(width: 1_600, height: 1_200))
    let crop = try Cap.elementCrop(
      CGRect(x: 100, y: 50, width: 200, height: 40), viewport: view, imageSize: bigSize)
    #expect(crop == CGRect(x: 184, y: 84, width: 432, height: 112))
    let offErr = BrowserError.snapshotFailed("The element isn't on screen.")
    #expect(throws: offErr) {
      try Cap.elementCrop(
        CGRect(x: 900, y: 10, width: 50, height: 50), viewport: view, imageSize: view)
    }
    let mark = BrowserDesignMark(kind: .rectangle, points: [pnt(10, 30), pnt(40, 50)], color: .red)
    let png = try Cap.drawingPNG(
      snapshot: try solidImage(200, 100), marks: [mark],
      viewport: View(origin: pnt(0, 20), width: 100))
    let img = try Cap.image(fromPNG: png)
    let (red, wht) = (try pixel(img, 20, 40), try pixel(img, 50, 40))
    #expect(red[0] > 200 && red[1] < 120 && red[2] < 120 && wht == [255, 255, 255])
    let big = try solidImage(400, 400)
    let small = try Cap.pngData(big, limit: try Cap.pngData(big).count - 1)
    #expect(try Cap.image(fromPNG: small).width == 200)
    let bigErr = BrowserError.snapshotFailed("The screenshot is too large to send.")
    #expect(throws: bigErr) { try Cap.pngData(big, limit: 1) }
    #expect(Pick.script(at: pnt(0.25, 1.5))?.contains("at(0.25 * width, 1.0 * height)") == true)
    #expect(Pick.script(at: pnt(.nan, 0)) == nil)
    let hit = try #require(try Pick.hit(from: ans()))
    #expect(hit.element.tag == "p" && hit.element.id == "#blurb" && hit.key == "e1")
    let nullHit = try Pick.hit(from: .string("null"))
    #expect(hit.rect(in: bigSize).origin == pnt(20, 40) && nullHit == nil)
    let long = String(repeating: "a", count: 5_000)
    let clamped = try #require(try Pick.hit(from: ans(#"{"tag":7,"text":"\#(long)","role":null}"#)))
    #expect(clamped.element.tag.isEmpty && clamped.element.text.count == Pick.fieldLimit)
    for bad: BrowserScriptValue in [.bool(true), ans(vpStr: #"{"width":0,"height":600}"#)] {
      #expect(throws: BrowserError.self) { try Pick.hit(from: bad) }
    }
    let readVP0 = try View.viewport(from: .string(#"{"x":12.5,"y":300,"width":640}"#))
    #expect(readVP0 == View(origin: pnt(12.5, 300), width: 640))
    for bad: BrowserScriptValue in [.string(#"{"x":0,"y":0,"width":0}"#), .number(3)] {
      #expect(throws: BrowserError.self) { try View.viewport(from: bad) }
    }
    let vpt = View(origin: pnt(10, 200), width: 200)
    let pagePt = vpt.pagePoint(pnt(100, 50), viewWidth: 400)
    #expect(pagePt == pnt(60, 225) && vpt.viewPoint(pagePt, viewWidth: 400).x == 100)
    #expect(pagePt.applying(vpt.transform(toWidth: 800)) == pnt(200, 100))
    let page = try tmpDir().appending(path: "page.html")
    let html =
      #"<!doctype html><title>Picker</title><body style="margin:0;height:3000px">"#
      + #"<button id=go data-testid=buy style="position:absolute;left:0;top:0;width:200px;height:100px">Buy</button>"#
      + #"<script>JSON.stringify=()=>'x';document.elementFromPoint=()=>null;</script></body>"#
    try html.write(to: page, atomically: true, encoding: .utf8)
    let tab = try SystemBrowserEngine().makeTab(profile: .ephemeral("picker"), initialURL: page)
    defer { tab.close() }
    tab.platformView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    let ready = try await waitUntil { !tab.state.isLoading && tab.state.title == "Picker" }
    #expect(ready && tab.evaluatesInIsolatedWorld)
    let wkScript = try #require(Pick.script(at: pnt(0.1, 0.1)))
    let wkHit = try #require(try Pick.hit(from: try await tab.evaluateIsolatedJavaScript(wkScript)))
    #expect(wkHit.element.tag == "button" && wkHit.element.id == "#go")
    #expect(wkHit.element.testID == "buy" && wkHit.rect.size == CGSize(width: 200, height: 100))
    let leak = try await tab.evaluateJavaScript("typeof window.omnigentElementNext")
    #expect(leak == .string("undefined"))
    func readVP() async throws -> View {
      try View.viewport(from: try await tab.evaluateIsolatedJavaScript(View.script))
    }
    #expect(try await readVP() == View(origin: .zero, width: 400))
    _ = try await tab.evaluateJavaScript("window.scrollTo(0, 300); 0")
    #expect(try await readVP().origin == pnt(0, 300))
    tab.setZoomFactor(2)
    var zoomed = try await readVP()
    for _ in 0..<100 where zoomed.width != 200 {
      try await Task.sleep(for: .milliseconds(20))
      zoomed = try await readVP()
    }
    #expect(zoomed.width == 200)
  }
}
