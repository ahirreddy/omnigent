#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting

  @testable import OmnigentUIComponents

  /// The width of the pane a transcript sits in, which a test changes as a resize does.
  @MainActor
  @Observable
  final class PaneWidth {
    var value: CGFloat {
      didSet { resize?(value) }
    }
    @ObservationIgnored fileprivate var resize: ((CGFloat) -> Void)?

    init(_ value: CGFloat) {
      self.value = value
    }
  }

  /// The transcript in a pane whose width changes under it.
  @MainActor
  struct ResizedTranscriptHost {
    let conversation: LiveConversation
    let width: PaneWidth
    var actions = ConversationActions()
    var duringResize: @MainActor () -> Void = {}

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      let pane = VariableWidthTranscript(frame: .zero)
      pane.addSubview(
        LiveTranscriptHost(conversation: conversation, actions: actions).makeView(in: context))
      pane.duringResize = duringResize
      // A native split view can lay out multiple widths before the run loop commits a frame.
      pane.targetWidth = width.value
      width.resize = { [weak pane] changedWidth in
        pane?.targetWidth = changedWidth
        pane?.requestLayout()
      }
      return pane
    }
  }

  private final class VariableWidthTranscript: NativeLayoutView {
    var targetWidth: CGFloat = 0
    var duringResize: @MainActor () -> Void = {}

    override func arrange(in rect: CGRect) {
      guard let transcript = subviews.first else { return }
      let resized = transcript.frame.width != targetWidth && !transcript.frame.isEmpty
      transcript.place(
        in: CGRect(
          x: rect.minX, y: rect.minY, width: targetWidth, height: max(0, rect.height - 68)))
      if resized { duringResize() }
    }
  }

  /// What the transcript's scroll view held when a frame was committed.
  struct CommittedFrame: Equatable {
    /// A selectable text in view and its frame in the scrolled content.
    struct Line: Equatable {
      var text: String
      var frame: CGRect
    }

    /// The part of the content in view.
    var viewport: CGRect
    /// The viewport's bottom that the content keeps clear, as under a dock.
    var bottomInset: CGFloat
    var lines: [Line]
    /// The scroll view clips what it scrolls to its own bounds, the pane's.
    var clips: Bool

    /// Points scrolled below the top of the content.
    var offset: CGFloat { viewport.minY }

    /// The middle of what the reader sees, where the reading anchor is taken.
    var middle: CGFloat { viewport.minY + (viewport.height - bottomInset) / 2 }

    /// From the leading edge of the answers' text to the trailing edge of the questions': the
    /// rows' width less their own padding. `nil` with no text in view.
    var textSpan: CGFloat? {
      guard let leading = lines.map(\.frame.minX).min(), let trailing = trailingEdge else {
        return nil
      }
      return trailing - leading
    }

    /// The trailing edge of the text furthest that way, in the viewport's own coordinates.
    var trailingEdge: CGFloat? { lines.map(\.frame.maxX).max() }

    /// The text nearest the reader's middle.
    var lineAtMiddle: Line? {
      lines.min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }
    }

    /// How far below the reader's middle the text `text` is; `nil` when it is not in view.
    func distanceBelowMiddle(of text: String) -> CGFloat? {
      lines.first { $0.text == text }.map { $0.frame.midY - middle }
    }
  }

  /// Records the transcript at each frame Core Animation commits. It commits its transaction
  /// from a main run loop observer of order 2 000 000, before the loop waits or exits, with
  /// the window layout inside it; an observer after that one reads what the
  /// frame went out with, whatever a layout pass passed through on the way.
  @MainActor
  final class CommittedFrames {
    /// After Core Animation's own observer.
    private static let order: CFIndex = 2_500_000

    private let scrollView: NSScrollView
    /// The frame before anything recorded.
    let settled: CommittedFrame
    private var frames: [CommittedFrame] = []
    private var initial: CommittedFrame?

    /// Reads `transcript` where the window has more than one conversation, and the window's
    /// tallest scroll view otherwise.
    init(_ screen: OffscreenWindow<NSView>, transcript: NSScrollView? = nil) throws {
      guard let scrollView = transcript ?? TranscriptScrollDriver(screen: screen).scrollView else {
        throw OffscreenWindowError.notFound("transcript scroll view")
      }
      self.scrollView = scrollView
      settled = Self.read(scrollView)
    }

    /// The frames committed while `drive` runs, each once however many loops it stayed for.
    func recording(_ drive: () throws -> Void) rethrows -> [CommittedFrame] {
      let observer = startRecording()
      defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      try drive()
      return frames
    }

    /// Also lets changes observed on the main actor reach the next display pass.
    func recordingAsync(_ drive: @MainActor () async throws -> Void) async rethrows
      -> [CommittedFrame]
    {
      let observer = startRecording()
      defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      try await drive()
      return frames
    }

    private func startRecording() -> CFRunLoopObserver? {
      frames = []
      initial = Self.read(scrollView)
      // A loop that `RunLoop.run(until:)` ends after one source exits without waiting.
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, activities, true, Self.order
      ) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.committed() }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      return observer
    }

    private func committed() {
      let frame = Self.read(scrollView)
      if frame != frames.last ?? initial { frames.append(frame) }
    }

    /// The scroll view as it is now. Rows that left the viewport can keep their views, so only
    /// texts within it count.
    private static func read(_ scrollView: NSScrollView) -> CommittedFrame {
      let viewport = scrollView.contentView.bounds
      var lines: [CommittedFrame.Line] = []
      var unvisited = scrollView.documentView.map { [$0] } ?? []
      while let view = unvisited.popLast() {
        unvisited.append(contentsOf: view.subviews)
        if let text = view as? MessageTextKitView {
          lines += paragraphs(of: text, in: scrollView.documentView).filter {
            $0.frame.intersects(viewport)
          }
          continue
        }
        if let drawn = view as? MessageTextRasterView {
          // A drawing shows its text unless a live view lies over it, which reads itself.
          if drawn.drawnText != nil {
            lines += paragraphs(of: drawn, in: scrollView.documentView).filter {
              $0.frame.intersects(viewport)
            }
          }
          continue
        }
        guard let field = view as? NSTextField else { continue }
        let frame = field.convert(field.bounds, to: scrollView.documentView)
        if frame.intersects(viewport) {
          lines.append(CommittedFrame.Line(text: field.stringValue, frame: frame))
        }
      }
      lines.sort { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
      return CommittedFrame(
        viewport: viewport, bottomInset: scrollView.contentInsets.bottom, lines: lines,
        clips: scrollView.contentView.clipsToBounds)
    }
  }

  extension CommittedFrames {
    /// A TextKit message's paragraphs as the renderer draws them, one text each: its
    /// plain text and the bounds of its lines, in `container`'s coordinates.
    static func paragraphs(of text: MessageTextKitView, in container: NSView?)
      -> [CommittedFrame.Line]
    {
      guard let layout = text.textLayoutManager,
        let string = layout.textContentManager.flatMap({ $0 as? NSTextContentStorage })?
          .attributedString
      else { return [] }
      return paragraphs(laidOutBy: layout, string: string, ensuresLayout: false).map {
        CommittedFrame.Line(text: $0.text, frame: text.convert($0.frame, to: container))
      }
    }

    /// A drawn run's paragraphs, laid out again as its drawing was: its document's text on a
    /// TextKit stack the drawing's width wide, below the run's top inset.
    static func paragraphs(of drawn: MessageTextRasterView, in container: NSView?)
      -> [CommittedFrame.Line]
    {
      let storage = NSTextContentStorage()
      let layout = NSTextLayoutManager()
      storage.addTextLayoutManager(layout)
      let textContainer = NSTextContainer(
        size: CGSize(width: drawn.raster.width, height: 10_000_000))
      textContainer.lineFragmentPadding = 0
      layout.textContainer = textContainer
      storage.textStorage?.setAttributedString(drawn.document.text)
      return paragraphs(laidOutBy: layout, string: drawn.document.text, ensuresLayout: true).map {
        let frame = $0.frame.offsetBy(dx: 0, dy: drawn.raster.topInset)
        return CommittedFrame.Line(text: $0.text, frame: drawn.convert(frame, to: container))
      }
    }

    /// Each paragraph `layout` lays out: its copied text, and the bounds of its lines in the
    /// layout's coordinates. A live view's layout is read as it is, not laid out further.
    private static func paragraphs(
      laidOutBy layout: NSTextLayoutManager, string: NSAttributedString, ensuresLayout: Bool
    ) -> [CommittedFrame.Line] {
      guard let content = layout.textContentManager else { return [] }
      var lines: [CommittedFrame.Line] = []
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: ensuresLayout ? [.ensuresLayout] : []
      ) { fragment in
        guard let range = fragment.textElement?.elementRange else { return true }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = content.offset(from: range.location, to: range.endLocation)
        let text = string.messageCopyText(in: NSRange(location: start, length: length))
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let bounds = fragment.textLineFragments.map(\.typographicBounds).reduce(CGRect?.none) {
          $0?.union($1) ?? $1
        }
        guard !text.isEmpty, let bounds else { return true }
        let frame = bounds.offsetBy(
          dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        lines.append(CommittedFrame.Line(text: text, frame: frame))
        return true
      }
      return lines
    }
  }

  // An expectation on a frame would otherwise print every text in view.
  extension CommittedFrame: CustomReflectable {
    var customMirror: Mirror { Mirror(reflecting: "frame at \(offset), \(viewport.width) wide") }
  }

  /// Lets the main run loop commit frames for `seconds`, with no layout forced from outside: a
  /// width set before it is laid out in the display cycle, as the app's is.
  @MainActor
  func commitFrames(for seconds: TimeInterval) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }
#endif
