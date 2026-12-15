#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  /// Values a server or a corrupted store could send, which no screen should crash or hang on.
  nonisolated enum HostileData {
    /// One word too long to wrap anywhere.
    static let unbroken = String(repeating: "W", count: 10_000)
    /// Right-to-left Arabic and Hebrew, an override mark, emoji sequences and stacked accents.
    static let bidirectional =
      "\u{202E}مرحبا بالعالم שלום עולם 👩‍👩‍👧‍👦🏳️‍🌈 e\u{0301}\u{0327}\u{0323} Z\u{0334}\u{0335}\u{0336}"
    /// Embedded newlines, tabs, a carriage return and a NUL.
    static let controlCharacters = "first line\nsecond\tline\r\n\n\t\ttail\u{0}end"
    /// Each kind of hostile text. The unbroken word comes last: rows after it would stay offscreen.
    static let samples = ["", bidirectional, controlCharacters, unbroken]
    /// Row counts that break any layout that isn't lazy.
    static let rowCount = 300
    /// A grouped form builds every row, so its lists stay short; `FormRowScaleRenderTests` has
    /// the few-hundred-row versions, which are too slow to run every time.
    static let formRowCount = 30

    /// A list's text: the hostile samples first, then ordinary rows, which keeps long lists cheap.
    static func text(_ index: Int) -> String {
      samples.indices.contains(index) ? samples[index] : "Row \(index)"
    }

    /// The first rows have out-of-range dates, then an ordinary date.
    static func date(_ index: Int) -> Date {
      switch index {
      case 0: .distantPast
      case 1: .distantFuture
      default: Date(timeIntervalSince1970: 1_793_880_000)
      }
    }
  }

  /// One state of one screen.
  nonisolated struct ScreenCase: CustomTestStringConvertible, Sendable {
    let name: String
    /// `nil` lets the content choose its height, for screens that don't scroll.
    let height: CGFloat?
    /// Realistic states must draw something; a hostile state only has to survive.
    let isRealistic: Bool
    /// A variant of a state rendered elsewhere: narrow only, where layouts break, to stay cheap.
    let isNarrowOnly: Bool
    let make: @MainActor @Sendable (NativeViewContext) -> NSView

    var testDescription: String { name }

    init(
      _ name: String, height: CGFloat? = 600, realistic: Bool = false, narrowOnly: Bool = false,
      content: @escaping @MainActor @Sendable (NativeViewContext) -> NSView
    ) {
      self.name = name
      self.height = height
      isRealistic = realistic
      isNarrowOnly = narrowOnly
      make = content
    }

    init(
      _ name: String, height: CGFloat? = 600, realistic: Bool = false, narrowOnly: Bool = false,
      content: @escaping @MainActor @Sendable () -> NSView
    ) {
      self.init(name, height: height, realistic: realistic, narrowOnly: narrowOnly) { _ in content()
      }
    }

    init<Content: SettingsContent>(
      _ name: String, height: CGFloat? = 600, realistic: Bool = false, narrowOnly: Bool = false,
      content: @escaping @MainActor @Sendable () -> Content
    ) {
      self.init(name, height: height, realistic: realistic, narrowOnly: narrowOnly) {
        content().makeView(in: $0)
      }
    }
  }

  /// Renders a screen offscreen at a narrow and a normal width and checks the image.
  enum ScreenRenderer {
    static let narrowWidth: CGFloat = 240
    static let normalWidth: CGFloat = 700

    static func check(_ screen: ScreenCase) throws {
      for width in screen.isNarrowOnly ? [narrowWidth] : [narrowWidth, normalWidth] {
        let isNarrow = width == narrowWidth
        let rendered = try RenderSupport.render(
          width: width, height: screen.height, scheme: isNarrow ? .dark : .light,
          layout: isNarrow ? .compact : .regular, content: screen.make)
        // The bitmap is in pixels: one to three times the points, by the display's scale.
        #expect(rendered.size.width >= width && rendered.size.width <= width * 3, "\(screen.name)")
        if let height = screen.height {
          #expect(
            rendered.size.height >= height && rendered.size.height <= height * 3, "\(screen.name)")
        }
        if screen.isRealistic {
          #expect(RenderSupport.inkCoverage(rendered) > 0, "\(screen.name) is blank at \(width)")
        }
        try RenderSupport.write(rendered, name: "hostile-\(screen.name)-\(Int(width))")
      }
    }
  }

  /// Keep the control mounted while its asynchronous work and layout updates finish.
  enum ViewSettler {
    static func settle(_ view: NSView, updates: Int = 6) {
      let screen = OffscreenWindow(view, width: 700, height: 600)
      defer { screen.close() }
      for _ in 0..<updates {
        draw(screen.host)
        screen.settle(0.05)
      }
    }

    static func settleLettingTasksRun(_ view: NSView, updates: Int = 6) async throws {
      let screen = OffscreenWindow(view, width: 700, height: 600)
      defer { screen.close() }
      for _ in 0..<updates {
        draw(screen.host)
        await screen.settleTasks(limit: .milliseconds(50))
      }
    }

    private static func draw(_ host: NSView) {
      host.layoutSubtreeIfNeeded()
      if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: bitmap)
      }
    }
  }

  /// A grouped section inside the same scrolling form that Settings uses.
  struct GroupedFormHost: SettingsContent {
    let content: @MainActor (NativeViewContext) -> NSView

    init(_ make: @escaping @MainActor (NativeViewContext) -> NSView) { content = make }

    init(_ make: @escaping @MainActor () -> NSView) {
      content = { _ in make() }
    }

    init<Content: SettingsContent>(_ make: @escaping @MainActor () -> Content) {
      content = { make().makeView(in: $0) }
    }

    func makeView(in context: NativeViewContext) -> NSView {
      NativeScrollPane(content: NativeStack(insets: ContentInsets(16), views: [content(context)]))
    }
  }
#endif
