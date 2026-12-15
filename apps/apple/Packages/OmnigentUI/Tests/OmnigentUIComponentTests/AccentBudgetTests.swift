#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Emphasis discipline, checked on rendered screens as a window draws them (its root tints the
  /// controls with the resolved accent): the accent marks the single primary action and,
  /// as a Mac app uses its accent, controls, folder icons and selection, never text or chrome;
  /// the brand accent marks only "needs you". Each screen renders with a probe theme whose
  /// accent and brand accent are colors nothing else uses, and the solid areas of each are
  /// counted. Soft tints such as the row selection stay far below the threshold.
  @Suite("Accent budget", .serialized)
  struct AccentBudgetTests {
    /// Green for the accent, magenta for the brand accent, each already at the contrast the
    /// theme's accessible roles need, so they render unchanged.
    static let probe: OmnigentTheme = {
      let light = ThemePalette(
        accent: NSColor(hex: 0x008000), brandAccent: NSColor(hex: 0xB000B0),
        link: NSColor(hex: 0x1967B5),
        selection: NSColor(hex: 0x008000, alpha: 0.12), canvas: nil)
      var dark = light
      dark.brandAccent = NSColor(hex: 0xFF55FF)
      dark.canvas = NSColor(hex: 0x0E0B19)
      return OmnigentTheme(id: "accent-probe", name: "Accent probe", light: light, dark: dark)
    }()

    enum Probe {
      case accent
      case brand

      /// A saturated pixel within 15 degrees of the probe hue. Control bezels shift the hue a
      /// little; soft tints and the status colors stay out.
      func matches(_ color: NSColor) -> Bool {
        guard color.saturationComponent > 0.5, color.brightnessComponent > 0.4 else {
          return false
        }
        let target: CGFloat = self == .accent ? 120 : 300
        let distance = abs(color.hueComponent * 360 - target)
        return min(distance, 360 - distance) < 15
      }
    }

    /// A bitmap's stored bytes, which tell its pixels' colors apart without converting them.
    struct StoredPixels {
      let bytes: [UInt8]
      let bytesPerRow: Int
      let bytesPerPixel: Int

      /// `nil` for a layout this doesn't read: planar, or not a byte a sample.
      init?(_ image: NSBitmapImageRep) {
        guard image.bitsPerSample == 8, !image.isPlanar, image.bitsPerPixel.isMultiple(of: 8),
          image.bitsPerPixel <= 64, let data = unsafe image.bitmapData
        else { return nil }
        let count = image.bytesPerRow * image.pixelsHigh
        bytes = unsafe Array(UnsafeBufferPointer(start: data, count: count))
        bytesPerRow = image.bytesPerRow
        bytesPerPixel = image.bitsPerPixel / 8
      }

      /// The pixel's stored bytes as one number.
      func key(_ column: Int, _ row: Int) -> UInt64 {
        let start = row * bytesPerRow + column * bytesPerPixel
        return bytes[start..<start + bytesPerPixel].reduce(0) { $0 << 8 | UInt64($1) }
      }
    }

    /// Connected areas of probe color: pixels are bucketed into cells and touching cells merge,
    /// so a button or a word counts once. Small text in the darker brand probe needs larger
    /// cells to stay one area.
    static func regions(_ probe: Probe, in rendered: RenderSupport.Rendered, cell: Int = 12)
      -> Int
    {
      let image = rendered.image
      let columns = (image.pixelsWide + cell - 1) / cell
      let rows = (image.pixelsHigh + cell - 1) / cell
      var hits = [Int](repeating: 0, count: columns * rows)
      // A screen draws few colors: each stored color is converted and judged once.
      let stored = StoredPixels(image)
      var decided: [UInt64: Bool] = [:]
      func matches(_ column: Int, _ row: Int) -> Bool {
        let judge = {
          image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB).map(probe.matches) ?? false
        }
        guard let key = stored?.key(column, row) else { return judge() }
        if let known = decided[key] { return known }
        let result = judge()
        decided[key] = result
        return result
      }
      for pixelRow in stride(from: 0, to: image.pixelsHigh, by: 2) {
        for pixelColumn in stride(from: 0, to: image.pixelsWide, by: 2)
        where matches(pixelColumn, pixelRow) {
          hits[(pixelRow / cell) * columns + pixelColumn / cell] += 1
        }
      }
      var marked = hits.map { $0 >= 3 }
      var count = 0
      for start in marked.indices where marked[start] {
        count += 1
        var stack = [start]
        marked[start] = false
        while let index = stack.popLast() {
          let row = index / columns
          let column = index % columns
          for (dRow, dColumn) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
            let nextRow = row + dRow
            let nextColumn = column + dColumn
            guard (0..<rows).contains(nextRow), (0..<columns).contains(nextColumn) else {
              continue
            }
            let next = nextRow * columns + nextColumn
            if marked[next] {
              marked[next] = false
              stack.append(next)
            }
          }
        }
      }
      return count
    }

    nonisolated struct Screen: CustomTestStringConvertible, Sendable {
      let name: String
      let size: CGSize
      /// The primary action's solid area: one, or none.
      let primary: Int
      /// How many more areas the window's accent may mark: controls (a menu button, a chosen
      /// box), folder icons and selection, as a Mac app uses its accent.
      var controls = 0
      let make: @MainActor @Sendable (NativeViewContext) -> NSView

      var testDescription: String { name }
    }

    nonisolated static let screens: [Screen] = [
      // The Projects menu and the project folders' icons take the window's accent.
      Screen(name: "sidebar", size: CGSize(width: 300, height: 860), primary: 0, controls: 3) {
        sidebar.makeView(in: $0)
      },
      Screen(name: "header", size: CGSize(width: 900, height: 0), primary: 0) {
        SessionHeaderView(state: PreviewData.shellConversation).makeView(in: $0)
      },
      Screen(name: "composer-running-empty", size: CGSize(width: 760, height: 0), primary: 0) {
        ComposerView(
          draft: .constant(""), state: PreviewData.sessionComposer,
          actions: ComposerActions(send: {})
        ).makeView(in: $0)
      },
      Screen(name: "composer-draft", size: CGSize(width: 760, height: 0), primary: 1) {
        ComposerView(
          draft: .constant("Add a test for the expiry path"),
          state: PreviewData.idleSessionComposer, actions: ComposerActions(send: {})
        ).makeView(in: $0)
      },
      Screen(name: "new-session", size: CGSize(width: 900, height: 700), primary: 1) {
        NewSessionPage(
          draft: .constant("Fix the flaky test"), composer: PreviewData.startComposer,
          actions: ComposerActions(send: {})
        ).makeView(in: $0)
      },
      Screen(name: "approval-card", size: CGSize(width: 720, height: 0), primary: 1) {
        NativeStack(
          insets: ContentInsets(20),
          views: [
            DecisionCardView(card: PreviewData.codexCommand, respond: { _ in }).makeView(in: $0)
          ])
      },
      Screen(name: "server-settings", size: CGSize(width: 900, height: 600), primary: 0) {
        ServerSettingsView(
          state: PreviewData.serverSettings, selectedServer: .constant("dbx"),
          actions: ServerSettingsActions()
        ).makeView(in: $0)
      },
      Screen(name: "transcript-running-tool", size: CGSize(width: 760, height: 900), primary: 0) {
        TranscriptView(
          state: runningTranscript, actions: ConversationActions(openSession: { _ in })
        ).makeView(in: $0)
      },
      // The expanded request's Approve is the one primary action.
      Screen(name: "inbox", size: CGSize(width: 900, height: 700), primary: 1) {
        inbox.makeView(in: $0)
      },
    ]

    /// A running turn: a tool still running, a slash command, a side question and the
    /// "continued in a new session" banner, none of which is an action.
    @MainActor static var runningTranscript: ConversationViewState {
      let kept: Set<String> = ["item_cmd", "item_side"]
      var rows = PreviewData.rows.filter { kept.contains($0.id) }
      rows.append(
        PreviewData.tool(
          "item_running", kind: .toolCall, title: "exec_command",
          summary: "cargo test -p omnigent-core auth", details: [], callId: "call_running",
          status: "in_progress", isStreaming: true))
      return ConversationViewState(
        revision: 1, header: PreviewData.header, rows: rows,
        sections: [
          EventSection(
            id: "superseded", title: "Continued in a new session",
            summary: "This session was compacted into a new one.", sessionId: "sess_next")
        ])
    }

    @MainActor private static var sidebar: SidebarView {
      SidebarView(
        state: PreviewData.sidebar, selection: .local(.session(PreviewData.sessionID)),
        searchText: .local(""), actions: GalleryActions.sidebar { _ in })
    }

    @MainActor private static func render(
      width: CGFloat, height: CGFloat?, scheme: InterfaceScheme,
      _ build: (NativeViewContext) -> NSView
    ) throws -> RenderSupport.Rendered {
      try RenderSupport.render(width: width, height: height, scheme: scheme, layout: .regular) {
        let context = $0.setting(\.omnigentTheme, probe)
        let canvas = NativeStack()
        canvas.backdrop = ThemeBackdrop(.canvas, in: context)
        canvas.append(build(context), share: 1)
        return canvas
      }
    }

    @MainActor static var inbox: InboxView {
      InboxView(
        state: PreviewData.inbox,
        actions: InboxActions(open: { _ in }, markRead: { _ in }, respond: { _, _ in }))
    }

    @Test(
      "the accent marks the primary action and the controls, nothing else", arguments: screens)
    func accentBudget(screen: Screen) throws {
      for scheme in [InterfaceScheme.light, .dark] {
        let rendered = try Self.render(
          width: screen.size.width, height: screen.size.height > 0 ? screen.size.height : nil,
          scheme: scheme, screen.make)
        try RenderSupport.write(rendered, name: "accent-\(screen.name)-\(scheme)")
        let accent = Self.regions(.accent, in: rendered)
        let allowed = screen.primary...(screen.primary + screen.controls)
        #expect(
          allowed.contains(accent),
          "\(screen.name) \(scheme): \(accent) accent areas, expected \(allowed)")
      }
    }

    @Test("the sidebar's brand accent marks only sessions that need you")
    func brandOnlyForNeedsYou() throws {
      let needsYou = PreviewData.sidebar.list.sessions.filter { $0.attention == .needsYou }
      let rendered = try Self.render(width: 300, height: 860, scheme: .light) {
        Self.sidebar.makeView(in: $0)
      }
      let brand = Self.regions(.brand, in: rendered, cell: 20)
      #expect(brand >= min(needsYou.count, 1), "the Needs you signal should show")
      // The Needs you rows, plus the quick filter's count.
      #expect(brand <= needsYou.count + 1, "\(brand) brand-accent areas")
    }

    @Test("the Inbox's brand accent marks only what needs you")
    func inboxBrandOnlyForNeedsYou() throws {
      let needsYou = PreviewData.inbox.items.filter(\.isUnresolved).count
      for scheme in [InterfaceScheme.light, .dark] {
        let rendered = try Self.render(width: 900, height: 700, scheme: scheme) {
          Self.inbox.makeView(in: $0)
        }
        let brand = Self.regions(.brand, in: rendered, cell: 20)
        #expect(brand >= 1, "the Needs you signal should show")
        // Each request's "Needs you" label, plus the header's count.
        #expect(brand <= needsYou + 1, "\(scheme): \(brand) brand-accent areas")
      }
    }

    @Test("selection and focus are softened, never the accent itself")
    func softRoles() {
      var environment = NativeViewContext()
      environment.omnigentTheme = Self.probe
      for scheme in [InterfaceScheme.light, .dark] {
        environment.colorScheme = scheme
        let selection = ThemeColor.rowSelection.resolve(in: environment).components
        #expect(selection.opacity < 0.2)
        let focus = ThemeColor.focus.resolve(in: environment).components
        #expect(!(focus.green > 0.8 && focus.red < 0.3), "focus must not use the accent")
      }
    }
  }
#endif
