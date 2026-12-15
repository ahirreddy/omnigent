#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Otto and painted surfaces", .serialized)
  @MainActor
  struct DesignSystemPartsTests {
    private func pixels(_ view: NSView) throws -> NSBitmapImageRep {
      try RenderSupport.render(view, width: 120, height: 120, scheme: .dark, layout: .regular).image
    }

    private func bytes(_ view: NSView) throws -> Data? {
      try pixels(view).tiffRepresentation
    }

    @Test("Otto's pupils follow the gaze, only so far")
    func gaze() throws {
      let ahead = try bytes(OttoView().makeView())
      let right = try bytes(OttoView(gaze: CGSize(width: 1, height: 0)).makeView())
      let left = try bytes(OttoView(gaze: CGSize(width: -1, height: 0)).makeView())
      #expect(ahead != right)
      #expect(left != right)
      #expect(try bytes(OttoView(gaze: CGSize(width: 40, height: 0)).makeView()) == right)
    }

    @Test("Otto looks ahead under Reduce Motion, whatever the gaze")
    func gazeReduced() throws {
      let reduced = NativeViewContext().setting(\.accessibilityReduceMotion, true)
      let ahead = try bytes(OttoView().makeView(in: reduced))
      let looking = try bytes(
        OttoView(gaze: CGSize(width: 1, height: 1)).makeView(in: reduced))
      #expect(ahead == looking)
    }

    @Test("Otto is drawn whatever shape it's given, not stretched")
    func square() throws {
      let image = try pixels(
        NativeStack(
          .horizontal, views: [SizedContent(OttoView().makeView(), width: 60, height: 120)]))
      #expect(image.pixelsWide > 0)
      let tall = try bytes(
        NativeStack(
          .horizontal, views: [SizedContent(OttoView().makeView(), width: 60, height: 120)]))
      #expect(try tall != bytes(OttoView().makeView()))
    }

    private func color(_ image: NSBitmapImageRep, atFraction fraction: CGFloat) throws -> NSColor {
      let row = Int(CGFloat(image.pixelsHigh - 1) * fraction)
      return try #require(image.colorAt(x: image.pixelsWide / 2, y: row))
    }

    @Test("a sidebar takes its theme's tint, with the wash growing downward")
    func sidebarTint() throws {
      let theme = try #require(
        OmnigentTheme.builtIn.first { $0.palette(for: .dark).sidebarWash != nil })
      let plain = try pixels(NSView())
      let context = NativeViewContext().setting(\.isDark, true).setting(\.omnigentTheme, theme)
      let tinted = try pixels(ThemeBackdrop(.sidebar, in: context))
      #expect(try color(tinted, atFraction: 0.05) != color(plain, atFraction: 0.05))
      #expect(try color(tinted, atFraction: 0.05) != color(tinted, atFraction: 0.95))
    }

    @Test("a theme with no sidebar tint leaves the material alone until transparency is reduced")
    func sidebarWithoutTint() throws {
      var custom = CustomTheme.default
      custom.translucentSidebar = true
      let theme = custom.theme()
      #expect(theme.palette(for: .dark).sidebarTint == nil)
      let plain = try bytes(NSView())
      var context = NativeViewContext().setting(\.isDark, true).setting(\.omnigentTheme, theme)
      let view = ThemeBackdrop(.sidebar, in: context)
      #expect(try bytes(view) == plain)
      context.accessibilityReduceTransparency = true
      view.configure(.sidebar, in: context)
      #expect(try bytes(view) != plain)
    }

    @Test("selection fills only what's selected")
    func selection() throws {
      let context = NativeViewContext()
      let row = NSView()
      row.wantsLayer = true
      let plain = try bytes(row)
      row.layer?.backgroundColor = ThemeColor.rowSelection.resolve(in: context).cgColor
      #expect(try bytes(row) != plain)
      row.layer?.backgroundColor = nil
      #expect(try bytes(row) == plain)
    }

    @Test("glass transitions preserve the content with motion enabled and disabled")
    func glassTransition() throws {
      let content = NSView()
      content.wantsLayer = true
      content.layer?.backgroundColor = NSColor.red.cgColor
      let plain = try bytes(content)
      for reduced in [false, true] {
        let context = NativeViewContext().setting(\.accessibilityReduceMotion, reduced)
        let card = NativeStack()
        card.backdrop = ThemeBackdrop(.glass(), in: context)
        card.append(content, share: 1)
        #expect(try bytes(card) == plain)
      }
    }

    @Test("a caption reads the same with or without its symbol")
    func pill() throws {
      let context = NativeViewContext()
      let screen = OffscreenWindow(
        NativeStack(views: [
          contentLabel("Beta", font: context.font(.caption1)),
          contentCaption(
            "Gamma", symbol: "star", in: context, color: Theme.accent.resolve(in: context)),
          HarnessGlyph(harness: "codex").makeView(in: context),
        ]), width: 200, height: 100)
      defer { screen.close() }
      #expect(try screen.shows("Beta"))
      #expect(try screen.shows("Gamma"))
    }

    @Test("Copy copies, says so, and the label can be shown or only named")
    func copyButton() throws {
      SystemSideEffects.reset()
      let screen = OffscreenWindow(
        CopyButton(text: "payload", showsLabel: true).makeView(in: .init()), width: 200, height: 40)
      defer { screen.close() }
      #expect(try screen.shows("Copy"))
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "payload")
      #expect(try screen.shows("Copied"))
    }

    @Test("a hidden label stays off the screen")
    func copyWithoutLabel() throws {
      let screen = OffscreenWindow(
        CopyButton(text: "payload", label: "Copy it").makeView(in: .init()), width: 200, height: 40)
      defer { screen.close() }
      #expect(try !screen.shows("Copy it"))
    }
  }

  @Suite("Relative dates and turn status")
  struct DesignSystemLogicMoreTests {
    @Test("lines are counted from their breaks")
    func lineCount() {
      #expect(Theme.lineCount("") == 1)
      #expect(Theme.lineCount("one") == 1)
      #expect(Theme.lineCount("one\ntwo\n") == 3)
      #expect(Theme.lineCount("café\r\ntwo\n") == 3)
      #expect(Theme.lineCount("one\ntwo\nthree", upTo: 2) == 2)
      #expect(Theme.lineCount("\n", upTo: 1) == 1)
    }

    private func date(_ days: Int, from now: Date) throws -> Date {
      try #require(Calendar.current.date(byAdding: .day, value: days, to: now))
    }

    private func formatted(_ date: Date, template: String) -> String {
      let formatter = DateFormatter()
      formatter.setLocalizedDateFormatFromTemplate(template)
      return formatter.string(from: date)
    }

    @Test("today is a time, this week a weekday, and older a date")
    func pastDates() throws {
      let now = try #require(
        Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))
      let earlier = now.addingTimeInterval(-3_600)
      #expect(
        Theme.relativeDate(earlier, now: now)
          == earlier.formatted(date: .omitted, time: .shortened))
      let yesterday = try date(-1, from: now)
      #expect(Theme.relativeDate(yesterday, now: now) == formatted(yesterday, template: "EEE"))
      let lastMonth = try date(-30, from: now)
      #expect(Theme.relativeDate(lastMonth, now: now) == formatted(lastMonth, template: "MMMd"))
    }

    @Test("a date ahead of the clock is a date, not a weekday that reads as last week")
    func futureDates() throws {
      let now = try #require(
        Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))
      let later = try date(40, from: now)
      #expect(Theme.relativeDate(later, now: now) == formatted(later, template: "MMMd"))
      let tomorrow = try date(2, from: now)
      #expect(Theme.relativeDate(tomorrow, now: now) == formatted(tomorrow, template: "MMMd"))
    }

    @Test("a loading caption shows its text, and reads out as a spinner named by it")
    func loadingCaption() throws {
      let caption = LoadingCaptionView(title: "Loading things…")
      let screen = OffscreenWindow(caption, width: 300, height: 200)
      defer { screen.close() }
      let spinner = try #require(screen.allViews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(try screen.shows("Loading things…"))
      #expect(spinner.accessibilityLabel() == "Loading things…")
      #expect(spinner.accessibilityRole() == .progressIndicator)
    }

    @Test(
      "turn status reads from the header",
      arguments: [
        (TurnStatus.idle, 0, "Idle"), (.running, 0, "Running"),
        (.needsResponse, 0, "Needs you"), (.idle, 2, "Needs you"),
      ])
    func turnStatus(status: TurnStatus, pending: Int, label: String) {
      let header = SessionHeader(
        id: "s", title: "T", status: status, permissionLevel: 0, settings: PreviewData.settings)
      #expect(StatusPresentation.turn(header, pending: pending).label == label)
    }
  }
#endif
