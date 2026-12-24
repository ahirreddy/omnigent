public import CoreGraphics
internal import CoreText
public import Foundation
internal import ImageIO

/// The Browser design tools: Annotate (pick an element, say what should change) and Draw (mark
/// up the page and send a screenshot).
nonisolated public enum BrowserDesignTool: String, CaseIterable, Hashable, Sendable {
  /// Pick an element and describe a change.
  case annotate
  /// Pen, rectangle, arrow and text marks with a note.
  case draw

  /// The tool's name.
  public var title: String {
    switch self {
    case .annotate: "Annotate"
    case .draw: "Draw"
    }
  }

  /// The tool's SF Symbol.
  public var systemImage: String {
    switch self {
    case .annotate: "cursorarrow.click.2"
    case .draw: "pencil.and.scribble"
    }
  }
}

/// What the element picker reads about one element. Every field is the page's own data.
nonisolated public struct BrowserDesignElement: Hashable, Sendable {
  /// The tag, lowercase.
  public var tag: String
  /// The id with its `#`, or empty.
  public var id: String
  /// Up to four classes, each with its `.`, or empty.
  public var classes: String
  /// The element's text (up to 200 characters), or empty.
  public var text: String
  /// Its `data-testid`, or empty.
  public var testID: String
  /// Its `aria-label`, or empty.
  public var ariaLabel: String
  /// Its `role`, or empty.
  public var role: String

  /// Creates an element.
  public init(
    tag: String = "", id: String = "", classes: String = "", text: String = "",
    testID: String = "", ariaLabel: String = "", role: String = ""
  ) {
    self.tag = tag
    self.id = id
    self.classes = classes
    self.text = text
    self.testID = testID
    self.ariaLabel = ariaLabel
    self.role = role
  }

  /// A short name: the tag and the start of the text, as `p "Your orders…"`.
  public var shortName: String {
    let name = tag.isEmpty ? "element" : tag
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !words.isEmpty else { return name }
    let clipped = words.count > 28 ? "\(words.prefix(27))\u{2026}" : words
    return "\(name) \"\(clipped)\""
  }
}

/// The element under a point, as the picker answered.
nonisolated public struct BrowserDesignHit: Hashable, Sendable {
  /// The element.
  public var element: BrowserDesignElement
  /// Its bounds in the page's CSS pixels, from the viewport's top left.
  public var rect: CGRect
  /// The page's viewport in CSS pixels (`innerWidth`, `innerHeight`).
  public var viewport: CGSize
  /// The page's key for the element itself, to tell alike ones apart.
  public var key: String

  /// Creates a hit.
  public init(element: BrowserDesignElement, rect: CGRect, viewport: CGSize, key: String) {
    self.element = element
    self.rect = rect
    self.viewport = viewport
    self.key = key
  }

  /// The element's bounds in a view of `size` showing the viewport.
  public func rect(in size: CGSize) -> CGRect {
    guard viewport.width > 0, viewport.height > 0 else { return .zero }
    let scaleX = size.width / viewport.width
    let scaleY = size.height / viewport.height
    return CGRect(
      x: rect.minX * scaleX, y: rect.minY * scaleY, width: rect.width * scaleX,
      height: rect.height * scaleY)
  }
}

/// A Draw mark's shape.
nonisolated public enum BrowserDesignMarkKind: String, CaseIterable, Hashable, Sendable {
  /// A freehand line.
  case pen
  /// A rectangle from one corner to the other.
  case rectangle
  /// An arrow from start to end.
  case arrow
  /// Words at a point.
  case text

  /// The shape's name.
  public var title: String {
    switch self {
    case .pen: "Pen"
    case .rectangle: "Rectangle"
    case .arrow: "Arrow"
    case .text: "Text"
    }
  }

  /// The shape's SF Symbol.
  public var systemImage: String {
    switch self {
    case .pen: "scribble"
    case .rectangle: "rectangle"
    case .arrow: "arrow.up.right"
    case .text: "textformat"
    }
  }
}

/// A mark's color. Fixed rather than themed: marks are drawn into the screenshot.
nonisolated public enum BrowserDesignMarkColor: String, CaseIterable, Hashable, Sendable {
  /// Red.
  case red
  /// Orange.
  case orange
  /// Yellow.
  case yellow
  /// Green.
  case green
  /// Blue.
  case blue
  /// Black.
  case black
  /// White.
  case white

  /// The color's name.
  public var title: String { rawValue.capitalized }

  /// The color as `0xRRGGBB`, the web's palette.
  public var hex: UInt32 {
    switch self {
    case .red: 0xE5484D
    case .orange: 0xF76B15
    case .yellow: 0xFFC53D
    case .green: 0x30A46C
    case .blue: 0x3B8FF5
    case .black: 0x000000
    case .white: 0xFFFFFF
    }
  }

  /// The color for the page's drawing.
  public var cgColor: CGColor {
    let channel = { (shift: UInt32) in Double((hex >> shift) & 0xFF) / 255 }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
  }
}

/// One Draw mark, in the overlay's points from its top left.
nonisolated public struct BrowserDesignMark: Hashable, Sendable {
  /// The shape.
  public var kind: BrowserDesignMarkKind
  /// A pen's points; a rectangle's or arrow's start and end; a text mark's position.
  public var points: [CGPoint]
  /// The color.
  public var color: BrowserDesignMarkColor
  /// A text mark's words.
  public var text: String

  /// Creates a mark.
  public init(
    kind: BrowserDesignMarkKind, points: [CGPoint], color: BrowserDesignMarkColor,
    text: String = ""
  ) {
    self.kind = kind
    self.points = points
    self.color = color
    self.text = text
  }

  /// The mark drawn on to `point`: a pen adds it, a rectangle or arrow ends there.
  public func extended(to point: CGPoint) -> Self {
    guard let first = points.first, points.last != point else { return self }
    var mark = self
    mark.points = kind == .pen ? points + [point] : [first, point]
    return mark
  }

  /// Whether it went anywhere: a click without a drag draws nothing.
  public var isDrawn: Bool {
    guard let first = points.first else { return false }
    return points.contains { $0 != first }
  }

  /// The mark with each point moved by `move`.
  func mapped(_ move: (CGPoint) -> CGPoint) -> Self {
    var mark = self
    mark.points = points.map(move)
    return mark
  }
}

/// What a tool hands the app to send to the tab's session.
nonisolated public struct BrowserDesignRequest: Hashable, Sendable {
  /// What it asks for.
  public enum Content: Hashable, Sendable {
    /// A picked element and what should change about it.
    case element(BrowserDesignElement, request: String)
    /// A marked-up screenshot and the note, with how many marks it has.
    case drawing(note: String, marks: Int)
  }

  /// What it asks for.
  public var content: Content
  /// The page it was made on.
  public var pageURL: URL?
  /// The screenshot (PNG); `nil` when Annotate's couldn't be taken.
  public var screenshotPNG: Data?

  /// Creates a request.
  public init(content: Content, pageURL: URL?, screenshotPNG: Data?) {
    self.content = content
    self.pageURL = pageURL
    self.screenshotPNG = screenshotPNG
  }

  /// The tool that made it.
  public var tool: BrowserDesignTool {
    if case .element = content { return .annotate }
    return .draw
  }

  /// A one-line name for lists: `Annotate p "Hello"`, or `Draw: the note`.
  public var label: String {
    switch content {
    case .element(let element, _):
      return "Annotate \(element.shortName)"
    case .drawing(let note, let marks):
      let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
      return "Draw: \(trimmed.isEmpty ? (marks == 1 ? "1 mark" : "\(marks) marks") : trimmed)"
    }
  }
}

/// A short message the tools show over the page.
nonisolated public struct BrowserDesignNotice: Hashable, Sendable, Identifiable {
  /// Distinguishes repeats of one message, so each shows its full time.
  public let id: UUID
  /// The words.
  public let message: String
  /// Whether it reports a failure.
  public let isError: Bool

  /// Creates a notice.
  public init(_ message: String, isError: Bool) {
    id = UUID()
    self.message = message
    self.isError = isError
  }
}

/// Where the visible page sits in its document, as the page reads it. Draw keeps its marks in
/// the page's CSS pixels, as the web's do, so they scroll with the page and scale with its zoom.
nonisolated public struct BrowserDesignViewport: Hashable, Sendable {
  /// The visible area's top left, in the document's CSS pixels.
  public var origin: CGPoint
  /// How many CSS pixels the view's width shows: the page's zoom (and a pinch's) as a width.
  public var width: CGFloat

  /// Creates a viewport.
  public init(origin: CGPoint, width: CGFloat) {
    self.origin = origin
    self.width = width
  }

  /// The unscrolled page at 100%, `viewWidth` points wide: the stand-in until the page answers.
  public static func unscrolled(viewWidth: CGFloat) -> Self {
    Self(origin: .zero, width: max(viewWidth, 1))
  }

  /// The page point under `point` in a view `viewWidth` points wide.
  public func pagePoint(_ point: CGPoint, viewWidth: CGFloat) -> CGPoint {
    let factor = viewWidth > 0 ? width / viewWidth : 1
    return CGPoint(x: origin.x + point.x * factor, y: origin.y + point.y * factor)
  }

  /// Where the page point `page` shows in a view `viewWidth` points wide.
  public func viewPoint(_ page: CGPoint, viewWidth: CGFloat) -> CGPoint {
    let factor = width > 0 ? viewWidth / width : 1
    return CGPoint(x: (page.x - origin.x) * factor, y: (page.y - origin.y) * factor)
  }

  /// Maps page CSS pixels into a space `targetWidth` wide over the same visible area, a view's
  /// points or a screenshot's pixels, from its top left.
  public func transform(toWidth targetWidth: CGFloat) -> CGAffineTransform {
    let factor = width > 0 ? targetWidth / width : 1
    return CGAffineTransform(scaleX: factor, y: factor).translatedBy(x: -origin.x, y: -origin.y)
  }

  /// `page` drawn under `old`, moved to show at the same place under this viewport.
  func rebased(_ page: CGPoint, from old: Self) -> CGPoint {
    pagePoint(old.viewPoint(page, viewWidth: 1), viewWidth: 1)
  }

  /// The script answering with the visible area: JSON `{ x, y, width }` in CSS pixels. A pinch
  /// shows the visual viewport, narrower than the layout's.
  static let script = """
    (() => { const v = window.visualViewport; const pinched = !!v && v.scale > 1.001; \
    return JSON.stringify({ x: v ? v.pageLeft : window.scrollX, \
    y: v ? v.pageTop : window.scrollY, width: pinched ? v.width : window.innerWidth }); })()
    """

  /// The script's answer, checked: it is the page's data.
  /// - Throws: `BrowserError.scriptFailed` for an answer that isn't the script's.
  static func viewport(from answer: BrowserScriptValue) throws(BrowserError) -> Self {
    guard let json = answer.stringValue,
      case .object(let fields) = try BrowserScriptValue(jsonData: Data(json.utf8)),
      let left = fields["x"]?.numberValue, let top = fields["y"]?.numberValue,
      let width = fields["width"]?.numberValue, left.isFinite, top.isFinite, width.isFinite,
      width > 0
    else { throw .scriptFailed(message: "The page's scroll position couldn't be read.") }
    return Self(origin: CGPoint(x: left, y: top), width: width)
  }
}

/// Draws Draw's marks, for the live overlay and the screenshot alike, so what is sent is drawn
/// exactly as it was shown (the web's `drawShape`).
nonisolated public enum BrowserDesignMarkDrawing {
  /// A mark's stroke width, in points.
  static let lineWidth: CGFloat = 3
  /// An arrow head's side, in points, and its angle off the shaft.
  static let arrowHead: CGFloat = 14
  static let arrowAngle: CGFloat = 0.5
  /// A text mark's size, in points.
  static let textSize: CGFloat = 18

  /// Draws `marks` in `context`, whose coordinates are points from the top left (y down).
  /// - Parameters:
  ///   - marks: The marks, oldest first.
  ///   - context: The context.
  public static func draw(_ marks: [BrowserDesignMark], in context: CGContext) {
    for mark in marks { draw(mark, in: context) }
  }

  private static func draw(_ mark: BrowserDesignMark, in context: CGContext) {
    guard let start = mark.points.first else { return }
    let end = mark.points.last ?? start
    if mark.kind == .text {
      drawText(mark.text, color: mark.color, at: start, in: context)
      return
    }
    context.saveGState()
    defer { context.restoreGState() }
    context.setStrokeColor(mark.color.cgColor)
    context.setLineWidth(lineWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.beginPath()
    switch mark.kind {
    case .pen:
      context.addLines(between: mark.points)
    case .rectangle:
      context.addRect(
        CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y))
    case .arrow:
      context.addLines(between: [start, end])
      let angle = atan2(end.y - start.y, end.x - start.x)
      for side: CGFloat in [-1, 1] {
        let barb = CGPoint(
          x: end.x - arrowHead * cos(angle + side * arrowAngle),
          y: end.y - arrowHead * sin(angle + side * arrowAngle))
        context.addLines(between: [end, barb])
      }
    case .text:
      break
    }
    context.strokePath()
  }

  /// Words with a contrasting halo, so they read over any part of the page; `point` is the
  /// middle of their left edge.
  private static func drawText(
    _ text: String, color: BrowserDesignMarkColor, at point: CGPoint, in context: CGContext
  ) {
    guard !text.isEmpty else { return }
    let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: attributes))
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
    context.saveGState()
    defer { context.restoreGState() }
    // The coordinates run down the page; glyphs are drawn upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = CGPoint(x: point.x, y: point.y + (ascent - descent) / 2)
    let halo: BrowserDesignMarkColor = color == .white ? .black : .white
    context.setLineWidth(4)
    context.setLineJoin(.round)
    context.setStrokeColor(halo.cgColor)
    context.setTextDrawingMode(.stroke)
    CTLineDraw(line, context)
    context.textPosition = CGPoint(x: point.x, y: point.y + (ascent - descent) / 2)
    context.setFillColor(color.cgColor)
    context.setTextDrawingMode(.fill)
    CTLineDraw(line, context)
  }

  /// The system font, semibold (weight 0.3 on Core Text's scale).
  private static var font: CTFont {
    let base =
      CTFontCreateUIFontForLanguage(.system, textSize, nil)
      ?? CTFontCreateWithName("Helvetica" as CFString, textSize, nil)
    let traits = [kCTFontWeightTrait: 0.3] as CFDictionary
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [kCTFontTraitsAttribute: traits] as CFDictionary)
    return CTFontCreateCopyWithAttributes(base, textSize, nil, descriptor)
  }
}

/// The tools' screenshots, from a snapshot of the page alone: Annotate's of the element it
/// picked, and Draw's with the marks drawn on.
nonisolated enum BrowserDesignCapture {
  /// The margin round a picked element's screenshot, in CSS pixels.
  static let padding: CGFloat = 8
  /// The largest image a message may carry (the server's limit for images).
  static let maxPNGBytes = 5 * 1024 * 1024

  /// Decodes a PNG snapshot.
  /// - Throws: `BrowserError.snapshotFailed` for data that isn't an image.
  static func image(fromPNG data: Data) throws(BrowserError) -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw .snapshotFailed("The page's snapshot couldn't be read.") }
    return image
  }

  /// The pixels to crop for an element at `rect` (CSS pixels) from an image of `imageSize`
  /// showing a `viewport` (CSS pixels): the element and its margin, inside the image.
  /// - Throws: `BrowserError.snapshotFailed` when none of it is on screen.
  static func elementCrop(_ rect: CGRect, viewport: CGSize, imageSize: CGSize) throws(BrowserError)
    -> CGRect
  {
    let offScreen = BrowserError.snapshotFailed("The element isn't on screen.")
    guard viewport.width > 0, viewport.height > 0, rect.width.isFinite, rect.height.isFinite
    else { throw offScreen }
    let left = max(0, rect.minX - padding)
    let top = max(0, rect.minY - padding)
    let right = min(viewport.width, rect.maxX + padding)
    let bottom = min(viewport.height, rect.maxY + padding)
    guard right - left >= 2, bottom - top >= 2 else { throw offScreen }
    let scaleX = imageSize.width / viewport.width
    let scaleY = imageSize.height / viewport.height
    let pixels = CGRect(
      x: (left * scaleX).rounded(.down), y: (top * scaleY).rounded(.down),
      width: ((right - left) * scaleX).rounded(.up), height: ((bottom - top) * scaleY).rounded(.up))
    let inside = pixels.intersection(CGRect(origin: .zero, size: imageSize))
    guard !inside.isNull, inside.width >= 1, inside.height >= 1 else { throw offScreen }
    return inside
  }

  /// The element's screenshot as PNG.
  /// - Throws: `BrowserError.snapshotFailed` when it is off screen or can't be encoded.
  static func elementPNG(snapshot: CGImage, hit: BrowserDesignHit) throws(BrowserError) -> Data {
    let size = CGSize(width: snapshot.width, height: snapshot.height)
    let crop = try elementCrop(hit.rect, viewport: hit.viewport, imageSize: size)
    guard let cropped = snapshot.cropping(to: crop) else {
      throw .snapshotFailed("The element's screenshot couldn't be cut from the page's.")
    }
    return try pngData(cropped)
  }

  /// The page's snapshot with `marks` (in the page's CSS pixels) drawn on where `viewport`, the
  /// visible area the snapshot shows, puts them, as PNG.
  /// - Throws: `BrowserError.snapshotFailed` when it can't be drawn or encoded.
  static func drawingPNG(
    snapshot: CGImage, marks: [BrowserDesignMark], viewport: BrowserDesignViewport
  ) throws(BrowserError) -> Data {
    guard viewport.width > 0, snapshot.width > 0, snapshot.height > 0 else {
      throw .snapshotFailed("The page has no size to draw on.")
    }
    let context = try bitmap(width: snapshot.width, height: snapshot.height)
    let size = CGSize(width: snapshot.width, height: snapshot.height)
    context.draw(snapshot, in: CGRect(origin: .zero, size: size))
    // Top-left origin, then the page's CSS pixels as the snapshot shows them.
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    context.concatenate(viewport.transform(toWidth: size.width))
    BrowserDesignMarkDrawing.draw(marks, in: context)
    guard let image = context.makeImage() else {
      throw .snapshotFailed("The drawing couldn't be made into an image.")
    }
    return try pngData(image)
  }

  /// `image` as PNG, halved until it fits ``maxPNGBytes``.
  /// - Throws: `BrowserError.snapshotFailed` when it can't be encoded, or is still too large.
  static func pngData(_ image: CGImage, limit: Int = maxPNGBytes) throws(BrowserError) -> Data {
    var current = image
    while true {
      let data = try encodePNG(current)
      if data.count <= limit { return data }
      guard current.width > 64, current.height > 64 else {
        throw .snapshotFailed("The screenshot is too large to send.")
      }
      current = try halved(current)
    }
  }

  private static func encodePNG(_ image: CGImage) throws(BrowserError) -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw .snapshotFailed("PNG encoding is unavailable.") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw .snapshotFailed("PNG encoding failed.")
    }
    return data as Data
  }

  private static func halved(_ image: CGImage) throws(BrowserError) -> CGImage {
    let width = image.width / 2
    let height = image.height / 2
    let context = try bitmap(width: width, height: height)
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let smaller = context.makeImage() else {
      throw .snapshotFailed("The screenshot couldn't be made smaller.")
    }
    return smaller
  }

  private static func bitmap(width: Int, height: Int) throws(BrowserError) -> CGContext {
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw .snapshotFailed("The screenshot couldn't be drawn.") }
    return context
  }
}

/// Annotate's element picker: the page script that finds the element under a point, and the
/// check of its answer. Ported from the web's `designToolsPage.mjs`; the script is built from
/// checked numbers only, and everything it returns is the page's data, so it is validated.
nonisolated enum BrowserDesignPicker {
  /// The longest a field of the answer may be; the script sends 200 characters of text, but a
  /// page running the script in its own world could send more.
  static let fieldLimit = 1000

  /// The script answering with the element at a point given as a fraction of the viewport
  /// (`0...1` each way): JSON `{ element, rect, viewport, key }`, or JSON `null`. Fractions
  /// keep the point right at any page zoom.
  static func script(at fraction: CGPoint) -> String? {
    guard fraction.x.isFinite, fraction.y.isFinite else { return nil }
    let fractionX = min(max(Double(fraction.x), 0), 1)
    let fractionY = min(max(Double(fraction.y), 0), 1)
    return """
      (() => { \(describe)\(keyOf)\(deepAt)\
      const width = window.innerWidth, height = window.innerHeight; \
      const el = at(\(fractionX) * width, \(fractionY) * height); \
      if (!el || el === document.documentElement || el === document.body) return JSON.stringify(null); \
      const r = el.getBoundingClientRect(); \
      return JSON.stringify({ element: describe(el), \
      rect: { x: r.left, y: r.top, width: r.width, height: r.height }, \
      viewport: { width, height }, key: keyOf(el) }); })()
      """
  }

  /// `describe(el)`: what the messages say about an element.
  private static let describe =
    "const describe = (el) => { "
    + "const classes = typeof el.className === 'string' && el.className.trim() "
    + "? '.' + el.className.trim().split(/\\s+/).slice(0, 4).join('.') : ''; "
    + "return { tag: el.tagName.toLowerCase(), id: el.id ? '#' + el.id : '', classes, "
    + "text: (el.innerText || el.textContent || '').trim().slice(0, 200), "
    + "testId: el.getAttribute('data-testid') || '', "
    + "ariaLabel: el.getAttribute('aria-label') || '', "
    + "role: el.getAttribute('role') || '' }; }; "

  /// `keyOf(el)`: the same key for an element each time and never another's.
  private static let keyOf =
    "const keyOf = (el) => { const keys = window.omnigentElementKeys || "
    + "(window.omnigentElementKeys = new WeakMap()); let key = keys.get(el); "
    + "if (!key) { window.omnigentElementNext = (window.omnigentElementNext || 0) + 1; "
    + "key = 'e' + window.omnigentElementNext; keys.set(el, key); } return key; }; "

  /// `at(x, y)`: the element at a viewport point, inside any open shadow roots there.
  private static let deepAt =
    "const at = (x, y) => { let el = document.elementFromPoint(x, y); "
    + "while (el && el.shadowRoot) { const inner = el.shadowRoot.elementFromPoint(x, y); "
    + "if (!inner || inner === el) break; el = inner; } return el; }; "

  /// The script's answer, checked: `nil` for JSON `null`.
  /// - Throws: `BrowserError.scriptFailed` for an answer that isn't the picker's.
  static func hit(from answer: BrowserScriptValue) throws(BrowserError) -> BrowserDesignHit? {
    guard let json = answer.stringValue else {
      throw .scriptFailed(message: "The element picker gave no answer.")
    }
    let value = try BrowserScriptValue(jsonData: Data(json.utf8))
    if value == .null { return nil }
    guard case .object(let fields) = value, case .object(let element)? = fields["element"],
      let rect = Self.rect(fields["rect"]), let viewport = Self.size(fields["viewport"]),
      viewport.width > 0, viewport.height > 0
    else {
      throw .scriptFailed(message: "The element picker's answer was malformed.")
    }
    let field = { (name: String) in String((element[name]?.stringValue ?? "").prefix(fieldLimit)) }
    return BrowserDesignHit(
      element: BrowserDesignElement(
        tag: field("tag"), id: field("id"), classes: field("classes"), text: field("text"),
        testID: field("testId"), ariaLabel: field("ariaLabel"), role: field("role")),
      rect: rect, viewport: viewport,
      key: String((fields["key"]?.stringValue ?? "").prefix(fieldLimit)))
  }

  private static func rect(_ value: BrowserScriptValue?) -> CGRect? {
    guard case .object(let fields)? = value,
      let origin = point(fields["x"], fields["y"]), let size = size(value)
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  private static func size(_ value: BrowserScriptValue?) -> CGSize? {
    guard case .object(let fields)? = value,
      let width = finite(fields["width"]), let height = finite(fields["height"]),
      width >= 0, height >= 0
    else { return nil }
    return CGSize(width: width, height: height)
  }

  private static func point(_ first: BrowserScriptValue?, _ second: BrowserScriptValue?)
    -> CGPoint?
  {
    guard let horizontal = finite(first), let vertical = finite(second) else { return nil }
    return CGPoint(x: horizontal, y: vertical)
  }

  private static func finite(_ value: BrowserScriptValue?) -> Double? {
    guard let number = value?.numberValue, number.isFinite else { return nil }
    return number
  }
}

nonisolated extension BrowserDesignHit {
  /// Whether `other` is the same element, by its key and every field the messages read.
  func isSameElement(as other: Self) -> Bool {
    key == other.key && element == other.element
  }
}
