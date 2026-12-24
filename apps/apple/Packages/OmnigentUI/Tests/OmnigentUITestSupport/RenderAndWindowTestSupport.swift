#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents

  extension Tag {
    /// A test that renders a whole catalog of images: CPU-bound minutes, so the edit loop skips
    /// it and the full and coverage runs keep it.
    @Tag static var slowLane: Self
  }

  extension Trait where Self == ConditionTrait {
    /// Skips a ``Tag/slowLane`` test where `OMNIGENT_SKIP_SLOW_TESTS=1`, as the edit loop sets.
    static var slowLane: Self {
      .disabled(
        if: ProcessInfo.processInfo.environment["OMNIGENT_SKIP_SLOW_TESTS"] == "1",
        "slow lane: renders the whole catalog; runs in the full and coverage runs")
    }
  }

  /// Renders the component in a borderless window so native controls draw with the supplied appearance.
  enum RenderSupport {
    struct Rendered {
      let image: NSBitmapImageRep
      var size: CGSize { CGSize(width: image.pixelsWide, height: image.pixelsHigh) }
    }

    enum RenderError: Error, CustomStringConvertible {
      case bitmapUnavailable
      case encodingFailed

      var description: String {
        switch self {
        case .bitmapUnavailable: "The content view could not provide a bitmap."
        case .encodingFailed: "The bitmap could not be encoded as PNG."
        }
      }
    }

    /// The directory PNGs are written to, from `OMNIGENT_UI_RENDER_DIR`; `nil` renders in memory.
    static var outputDirectory: URL? {
      ProcessInfo.processInfo.environment["OMNIGENT_UI_RENDER_DIR"].map {
        URL(filePath: $0, directoryHint: .isDirectory)
      }
    }

    static func render(
      _ view: NSView, width: CGFloat, height: CGFloat? = nil, scheme: InterfaceScheme,
      layout: LayoutWidth, increasedContrast: Bool = false
    ) throws -> Rendered {
      try render(
        width: width, height: height, scheme: scheme, layout: layout,
        increasedContrast: increasedContrast
      ) { _ in view }
    }

    static func render(
      width: CGFloat, height: CGFloat? = nil, scheme: InterfaceScheme,
      layout: LayoutWidth, increasedContrast: Bool = false,
      content: @MainActor (NativeViewContext) -> NSView
    ) throws -> Rendered {
      _ = NSApplication.shared
      let host = NativeSlot(frame: CGRect(x: 0, y: 0, width: width, height: height ?? 40))
      let appearance: NSAppearance.Name =
        increasedContrast
        ? (scheme == .dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
        : (scheme == .dark ? .darkAqua : .aqua)
      host.appearance = NSAppearance(named: appearance)
      host.wantsLayer = true
      host.layer?.backgroundColor = NSColor(white: scheme == .dark ? 0.12 : 0.985, alpha: 1).cgColor
      var context = NativeViewContext(view: host)
      context.layoutWidth = layout
      context.isDark = scheme == .dark
      context.colorSchemeContrast = increasedContrast ? .increased : .standard
      context.appearsActive = true
      context.flattensGlass = true
      host.content = content(context)
      let size = CGSize(
        width: width, height: height ?? max(host.contentSizeThatFits(width: width).height, 40))
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      defer { window.orderOut(nil) }
      window.appearance = host.appearance
      window.contentView = host
      host.frame = CGRect(origin: .zero, size: size)
      host.layoutSubtreeIfNeeded()
      MainLoop.settle(limit: 0.15, windows: [window])
      if height == nil {
        let finalHeight = max(host.contentSizeThatFits(width: width).height, 40)
        if finalHeight != size.height {
          window.setContentSize(CGSize(width: width, height: finalHeight))
        }
      }
      host.layoutSubtreeIfNeeded()
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw RenderError.bitmapUnavailable
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return Rendered(image: bitmap)
    }

    /// Writes `rendered` as `<name>.png` when an output directory is configured.
    static func write(_ rendered: Rendered, name: String) throws {
      guard let directory = outputDirectory else { return }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      guard let data = rendered.image.representation(using: .png, properties: [:]) else {
        throw RenderError.encodingFailed
      }
      try data.write(to: directory.appending(path: "\(name).png"))
    }

    /// Mean luminance (0 to 1) over a sample grid.
    static func averageLuminance(_ rendered: Rendered) -> Double {
      guard let pixels = Pixels(rendered.image) else { return 0 }
      var total = 0.0
      var samples = 0
      for row in stride(from: 0, to: pixels.height, by: 8) {
        for column in stride(from: 0, to: pixels.width, by: 8) {
          let color = pixels.color(column, row)
          total += 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
          samples += 1
        }
      }
      return samples == 0 ? 0 : total / Double(samples)
    }

    /// Whether any pixel is strongly colored in `hex`'s hue. Hues survive the display's color
    /// matching, which shifts exact values.
    static func shows(_ hex: UInt32, in rendered: Rendered) -> Bool {
      guard let pixels = Pixels(rendered.image) else { return false }
      let wanted = NSColor(hex: hex).usingColorSpace(.deviceRGB)?.hueComponent ?? 0
      for row in 0..<pixels.height {
        for column in 0..<pixels.width {
          let color = Pixels.hsb(pixels.color(column, row))
          guard color.saturation > 0.4, color.brightness > 0.4 else { continue }
          let distance = abs(color.hue - wanted)
          if min(distance, 1 - distance) < 0.05 { return true }
        }
      }
      return false
    }

    /// What an offscreen window's view draws now.
    static func capture(_ host: NSView) throws -> Rendered {
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw RenderError.bitmapUnavailable
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return Rendered(image: bitmap)
    }

    /// The fraction of pixels that differ from the most common color: a cheap "something
    /// rendered" check that catches blank or placeholder output.
    static func inkCoverage(_ rendered: Rendered) -> Double {
      guard let pixels = Pixels(rendered.image) else { return 0 }
      var counts: [UInt32: Int] = [:]
      let step = 4
      var samples = 0
      for row in stride(from: 0, to: pixels.height, by: step) {
        for column in stride(from: 0, to: pixels.width, by: step) {
          counts[pixels.key(column, row), default: 0] += 1
          samples += 1
        }
      }
      guard samples > 0, let background = counts.values.max() else { return 0 }
      return Double(samples - background) / Double(samples)
    }

    /// How wide, in points, the drawing spans: from the first column with a pixel off the most
    /// common color to the last. Unlike ``inkCoverage(_:)``'s sparse grid, it sees a mark of a
    /// few pixels at any backing scale, wherever the text beside it lands on the pixel grid.
    static func inkedWidth(_ rendered: Rendered) -> CGFloat {
      let image = rendered.image
      guard let pixels = Pixels(image) else { return 0 }
      var counts: [UInt32: Int] = [:]
      for row in stride(from: 0, to: pixels.height, by: 2) {
        for column in stride(from: 0, to: pixels.width, by: 2) {
          counts[pixels.key(column, row), default: 0] += 1
        }
      }
      guard let background = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
      let inked = { (column: Int) in
        (0..<pixels.height).contains { row in pixels.key(column, row) != background }
      }
      let columns = 0..<pixels.width
      guard let first = columns.first(where: inked), let last = columns.last(where: inked) else {
        return 0
      }
      let pointsPerPixel = image.size.width / CGFloat(image.pixelsWide)
      return CGFloat(last - first + 1) * pointsPerPixel
    }

    /// A color's channels from 0 to 1.
    struct RGB {
      let red: Double
      let green: Double
      let blue: Double
    }

    /// A color's hue, saturation and brightness from 0 to 1.
    struct HSB {
      let hue: Double
      let saturation: Double
      let brightness: Double
    }

    /// An image's pixels in 8-bit device RGB, converted once: reading an `NSColor` for each pixel
    /// took most of a render test's time.
    struct Pixels {
      let width: Int
      let height: Int
      /// Premultiplied RGBA, the top row first.
      private let bytes: [UInt8]

      init?(_ image: NSBitmapImageRep) {
        guard let picture = image.cgImage else { return nil }
        width = picture.width
        height = picture.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drew = buffer.withUnsafeMutableBytes { raw -> Bool in
          let info = CGImageAlphaInfo.premultipliedLast.rawValue
          guard
            let context = unsafe CGContext(
              data: raw.baseAddress, width: picture.width, height: picture.height,
              bitsPerComponent: 8, bytesPerRow: picture.width * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
          else { return false }
          context.draw(
            picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
          return true
        }
        guard drew else { return nil }
        bytes = buffer
      }

      /// A pixel's color, from the top left, with its alpha taken out.
      func color(_ column: Int, _ row: Int) -> RGB {
        let index = (row * width + column) * 4
        let alpha = Double(bytes[index + 3])
        guard alpha > 0 else { return RGB(red: 0, green: 0, blue: 0) }
        return RGB(
          red: Double(bytes[index]) / alpha, green: Double(bytes[index + 1]) / alpha,
          blue: Double(bytes[index + 2]) / alpha)
      }

      /// Hue, saturation and brightness, as `NSColor` gives them.
      static func hsb(_ color: RGB) -> HSB {
        let highest = max(color.red, color.green, color.blue)
        let spread = highest - min(color.red, color.green, color.blue)
        guard highest > 0, spread > 0 else {
          return HSB(hue: 0, saturation: 0, brightness: highest)
        }
        let sector: Double =
          if highest == color.red {
            (color.green - color.blue) / spread
          } else if highest == color.green {
            2 + (color.blue - color.red) / spread
          } else {
            4 + (color.red - color.green) / spread
          }
        let hue = (sector / 6).truncatingRemainder(dividingBy: 1)
        return HSB(hue: hue < 0 ? hue + 1 : hue, saturation: spread / highest, brightness: highest)
      }

      /// A pixel's color in 5 bits a channel, so near-equal colors count as one.
      func key(_ column: Int, _ row: Int) -> UInt32 {
        let pixel = color(column, row)
        return UInt32(min(pixel.red, 1) * 31) << 10 | UInt32(min(pixel.green, 1) * 31) << 5
          | UInt32(min(pixel.blue, 1) * 31)
      }
    }
  }

  /// Input a pointer or trackpad would cause, sent to a hosted view without moving the real pointer
  /// or starting a system drag.
  extension OffscreenWindow {
    /// Sends an event from a run loop of its own, as `OffscreenWindow` does for a click.
    func send(_ event: NSEvent, to window: NSWindow? = nil) {
      nonisolated(unsafe) let sent = event
      let target = window ?? activeWindow
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
    }

    /// Clicks a button in the open popover by its place from the right: events go to the popover's
    /// own window, which `OffscreenWindow.click` doesn't address.
    func clickPopoverButton(fromRight index: Int) throws {
      guard let popover = popoverWindow, let root = popover.contentView else {
        throw OffscreenWindowError.notFound("popover")
      }
      var pending = [root]
      var frames: [CGRect] = []
      while let view = pending.popLast() {
        if let button = view as? NSButton, button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
          frames.append(view.convert(view.bounds, to: nil))
        }
        pending.append(contentsOf: view.subviews)
      }
      let ordered = frames.sorted { $0.minX > $1.minX }
      guard ordered.indices.contains(index) else {
        throw OffscreenWindowError.notFound("popover button \(index) of \(ordered.count)")
      }
      let location = CGPoint(x: ordered[index].midX, y: ordered[index].midY)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let made = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        send(made, to: popover)
      }
      settle(0.2)
    }

    /// Every view in the open popover, in depth-first order.
    var popoverViews: [NSView] {
      guard let root = popoverWindow?.contentView else { return [] }
      var found: [NSView] = []
      var pending = [root]
      while let view = pending.popLast() {
        found.append(view)
        pending.append(contentsOf: view.subviews.reversed())
      }
      return found
    }

    /// Clicks a point of the open popover's window with a real mouse down and up, as `click`
    /// does: a control that tracks the mouse inside its down sees the up, and any other gets it
    /// once the down returns, also when a busy main thread fired the up's timer first.
    func clickInPopover(at location: CGPoint) throws {
      guard let popover = popoverWindow else { throw OffscreenWindowError.notFound("popover") }
      func event(_ type: NSEvent.EventType, delay: TimeInterval) throws -> NSEvent {
        let made = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime + delay,
          windowNumber: popover.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        return made
      }
      let down = try event(.leftMouseDown, delay: 0)
      let mouseUp = try event(.leftMouseUp, delay: 0.03)
      popover.makeKey()
      press(down, releasedBy: mouseUp, in: popover) { false }
      // An up that tracking never took would end the next button's tracking early.
      NSApp.discardEvents(matching: .leftMouseUp, before: nil)
      settle(0.2)
    }

    /// Clicks the middle of a view in the open popover.
    func clickInPopover(_ view: NSView) throws {
      let frame = view.convert(view.bounds, to: nil)
      try clickInPopover(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Presses at `start`, moves through to `end` and lets go, as a gesture sees a mouse drag.
    func dragGesture(from start: CGPoint, to end: CGPoint, steps: Int = 4) throws {
      let root = activeWindow.contentView ?? host
      func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        let made = NSEvent.mouseEvent(
          with: type, location: root.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        return made
      }
      send(try event(.leftMouseDown, start))
      settle(0.02)
      for step in 1...steps {
        let fraction = CGFloat(step) / CGFloat(steps)
        let point = CGPoint(
          x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
        send(try event(.leftMouseDragged, point))
        settle(0.02)
      }
      send(try event(.leftMouseUp, end))
      settle()
    }
  }

  /// A trackpad pinch delivered to the native magnification recognizer,
  /// since AppKit won't build one for a window off every display.
  nonisolated final class PinchEventStub: NSEvent {
    nonisolated(unsafe) private var target: NSWindow?
    nonisolated(unsafe) private var location = NSPoint.zero
    nonisolated(unsafe) private var pinchPhase: NSEvent.Phase = []
    nonisolated(unsafe) private var amount: CGFloat = 0

    nonisolated(unsafe) private var number = 0

    @MainActor convenience init(
      window: NSWindow, location: NSPoint, phase: NSEvent.Phase, amount: CGFloat
    ) {
      self.init()
      unsafe target = window
      unsafe number = window.windowNumber
      unsafe self.location = location
      unsafe pinchPhase = phase
      unsafe self.amount = amount
    }

    override var type: NSEvent.EventType { .magnify }
    override var window: NSWindow? { unsafe target }
    override var windowNumber: Int { unsafe number }
    override var locationInWindow: NSPoint { unsafe location }
    override var phase: NSEvent.Phase { unsafe pinchPhase }
    override var magnification: CGFloat { unsafe amount }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
  }

  extension OffscreenWindow {
    /// Pinches at a point, each amount adding to the magnification as the fingers move.
    func pinch(at point: CGPoint, amounts: [CGFloat]) {
      let location = host.convert(point, to: nil)
      let phases =
        [(NSEvent.Phase.began, CGFloat(0))] + amounts.map { (.changed, $0) } + [(.ended, 0)]
      for (phase, amount) in phases {
        send(PinchEventStub(window: window, location: location, phase: phase, amount: amount))
        settle(0.02)
      }
    }

    /// The drop destinations under a point, innermost last.
    func dropDestinations(at point: CGPoint) -> [NSView] {
      let root = activeWindow.contentView ?? host
      return allViews.filter {
        !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: root).contains(point)
      }
    }

    /// Brings a drag carrying `text` over a point, as AppKit tells a destination it arrived.
    func dragEnters(_ text: String, at point: CGPoint) throws -> (NSView, DraggingInfoStub) {
      guard let destination = dropDestinations(at: point).last else {
        throw OffscreenWindowError.notFound("a drop destination")
      }
      let root = activeWindow.contentView ?? host
      let info = DraggingInfoStub(
        window: window, location: root.convert(point, to: nil), string: text)
      _ = destination.draggingEntered(info)
      settle(0.02)
      // Native sidebar cells accept on entry. NSView's default update requires a real drag session.
      if !(destination is MacSidebarProjectCell || destination is MacSidebarSessionCell
        || destination is MacSidebarHeadingCell)
      {
        _ = destination.draggingUpdated(info)
      }
      settle(0.02)
      return (destination, info)
    }

    /// Lets the drag go and waits for what it delivers.
    func dragDrops(_ arrival: (NSView, DraggingInfoStub)) async throws {
      let (destination, info) = arrival
      _ = destination.prepareForDragOperation(info)
      _ = destination.performDragOperation(info)
      try await letTasksRun(passes: 12)
      destination.concludeDragOperation(info)
      try await letTasksRun()
    }

    /// Drags `text` onto a point and lets go.
    func drop(_ text: String, at point: CGPoint) async throws {
      try await dragDrops(try dragEnters(text, at: point))
    }

    /// Tells a scroll view's observers a user scroll began or ended, as a trackpad gesture does.
    func liveScroll(_ scrollView: NSScrollView, began: Bool) {
      let name =
        began
        ? NSScrollView.willStartLiveScrollNotification : NSScrollView.didEndLiveScrollNotification
      NotificationCenter.default.post(name: name, object: scrollView)
      settle(0.03)
    }
  }

  /// A drag in progress as a drop destination is asked about it, with no drag session behind it.
  @MainActor
  final class DraggingInfoStub: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(window: NSWindow?, location: NSPoint, string: String) {
      draggingDestinationWindow = window
      draggingLocation = location
      draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("DraggingInfoStub-\(UUID())"))
      draggingPasteboard.clearContents()
      draggingPasteboard.setString(string, forType: .string)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
      classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}
  }

  extension OffscreenWindow {
    /// The menu-style pickers and menus, in view order.
    var pickers: [NSPopUpButton] { allViews.compactMap { $0 as? NSPopUpButton } }

    /// Picks an item in the picker.
    func pick(_ title: String, in picker: NSView) throws {
      try choose(title, in: try openMenu(picker))
    }
  }

  extension OffscreenWindow {
    /// The popover this window opened. Events don't reach it, but what it shows can be read.
    var popoverWindow: NSWindow? {
      NSApp.windows.first { candidate in
        candidate.isVisible && String(describing: Swift.type(of: candidate)).contains("Popover")
          && candidate.parent == window
      }
    }

    /// The text fields in the open popover, top to bottom.
    var popoverFieldValues: [String] {
      guard let root = popoverWindow?.contentView else { return [] }
      var fields: [NSTextField] = []
      var pending: [NSView] = [root]
      while let view = pending.popLast() {
        if let field = view as? NSTextField, field.isEditable { fields.append(field) }
        pending.append(contentsOf: view.subviews)
      }
      return
        fields
        .sorted { $0.convert($0.bounds, to: root).minY < $1.convert($1.bounds, to: root).minY }
        .map(\.stringValue)
    }
  }

  extension OffscreenWindow {
    /// Whether any text on screen contains this, for long lines.
    func shows(containing text: String) throws -> Bool {
      try shownText().contains { $0.contains(text) }
    }
  }

  /// Values a server or a corrupted store could send, which no parser or text view should crash on.
  nonisolated enum HostileData {
    static let unbroken = String(repeating: "W", count: 10_000)
    static let bidirectional =
      "\u{202E}مرحبا بالعالم שלום עולם 👩‍👩‍👧‍👦🏳️‍🌈 e\u{0301}\u{0327}\u{0323} Z\u{0334}\u{0335}\u{0336}"
    static let controlCharacters = "first line\nsecond\tline\r\n\n\t\ttail\u{0}end"
    static let samples = ["", bidirectional, controlCharacters, unbroken]
  }

  /// Builds TextKit message documents and reads their attributes.
  @MainActor
  enum MessageTextFixture {
    static let ramp = TypeRamp(body: TypeRamp.defaultBody)

    static var style: MessageTextStyle {
      MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont())
    }

    /// The document for all of `markdown`, as one text run.
    static func document(_ markdown: String) -> MessageTextDocument {
      var builder = MessageTextBuilder(palette: MessageTextPalette(style))
      return builder.document(MarkdownParser.parse(markdown))
    }

    /// Where `word` starts in `text`, after the first `after` when given.
    static func offset(of word: String, in text: NSAttributedString, after: String? = nil) -> Int {
      let string = text.string
      var start = string.startIndex
      if let after, let found = string.range(of: after) { start = found.upperBound }
      guard let found = string.range(of: word, range: start..<string.endIndex) else { return -1 }
      return string.utf16.distance(from: string.startIndex, to: found.lowerBound)
    }

    static func value<Value>(
      _ key: NSAttributedString.Key, at offset: Int, in text: NSAttributedString,
      as _: Value.Type
    ) -> Value? {
      guard offset >= 0, offset < text.length else { return nil }
      // Nothing reads the effective range back.
      return unsafe text.attribute(key, at: offset, effectiveRange: nil) as? Value
    }

    static func value<Value>(
      _ key: NSAttributedString.Key, at word: String, in text: NSAttributedString,
      as type: Value.Type
    ) -> Value? {
      value(key, at: offset(of: word, in: text), in: text, as: type)
    }

    static func font(at offset: Int, in text: NSAttributedString) -> NSFont? {
      value(.font, at: offset, in: text, as: NSFont.self)
    }

    static func font(at word: String, in text: NSAttributedString) -> NSFont? {
      font(at: offset(of: word, in: text), in: text)
    }

    static func paragraph(at offset: Int, in text: NSAttributedString) -> NSParagraphStyle? {
      value(.paragraphStyle, at: offset, in: text, as: NSParagraphStyle.self)
    }

    /// A font's weight, as its traits say.
    static func weight(of font: NSFont) -> CGFloat {
      let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
      return (traits?[.weight] as? CGFloat) ?? 0
    }

    /// The text views a screen shows, top to bottom.
    static func contentViews(in screen: OffscreenWindow<NSView>) -> [MessageTextContentView] {
      screen.allViews.compactMap { $0 as? MessageTextContentView }
        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
  }

  /// The mounted message surfaces and pointer tracking areas during a scroll.
  @MainActor
  struct SelectableTextUpdates: Equatable {
    private struct Surface: Equatable {
      let document: UInt64
      let raster: ObjectIdentifier?
      let areas: [ObjectIdentifier]
    }

    private var surfaces: [ObjectIdentifier: Surface] = [:]
    var isEmpty: Bool { surfaces.isEmpty }

    init(in views: [NSView]) {
      for view in views {
        let document: MessageTextDocument
        let target: NSView
        let raster: ObjectIdentifier?
        if let drawn = view as? MessageTextRasterView {
          document = drawn.document
          target = drawn
          raster = ObjectIdentifier(drawn.raster)
        } else if let live = view as? MessageTextContentView {
          document = live.document
          target = live.textView
          raster = nil
        } else {
          continue
        }
        let areas = target.trackingAreas.filter { $0.options.contains(.cursorUpdate) }
        surfaces[ObjectIdentifier(target)] = Surface(
          document: document.serial, raster: raster, areas: areas.map(ObjectIdentifier.init))
      }
    }

    /// Also catch an in-place assignment of the same string to a live TextKit view.
    static func recording(in views: [NSView], _ update: () -> Void) -> Int {
      let edits = CharacterEdits()
      let center = NotificationCenter.default
      for case let text as NSTextView in views {
        guard let storage = text.textContentStorage?.textStorage else { continue }
        center.addObserver(
          edits, selector: #selector(CharacterEdits.edited),
          name: NSTextStorage.didProcessEditingNotification, object: storage)
      }
      defer { center.removeObserver(edits) }
      update()
      return edits.count
    }

    @MainActor
    private final class CharacterEdits: NSObject {
      private(set) var count = 0

      @objc func edited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
          storage.editedMask.contains(.editedCharacters)
        else { return }
        count += 1
      }
    }
  }
#endif
