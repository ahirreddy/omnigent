import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias SessionSummary = OmnigentUIComponents.SessionSummary

#if os(macOS)
  import AppKit
  import OmnigentViewTextReading
  import QuartzCore
#elseif os(iOS)
  import UIKit
#endif

@Suite("Themes, adaptive layout, terminal split & canvas geometry")
@MainActor struct ComponentCrossPlatformTests {
  @Test func themesStatusCustomAndSystemAccent() throws {
    var env = NativeViewContext().setting(\.omnigentTheme, .dracula).setting(\.colorScheme, .light)
    let light = ThemeColor.accent.resolve(in: env).components
    env.colorScheme = .dark
    let dark = ThemeColor.accent.resolve(in: env).components
    env.omnigentTheme = .omni
    let faded = ThemeColor.failure.opacity(0.5).opacity(0.5)
    let statusCases: [(SessionListStatus, Bool, String?, Int, String)] = [
      (.idle, false, "x", 1, "Needs you"), (.needsResponse, false, nil, 0, "Needs you"),
      (.running, false, "x", 0, "Running"), (.idle, true, "x", 0, "Needs attention"),
      (.idle, true, nil, 0, "Read only"), (.idle, false, nil, 0, "Idle"),
    ]
    #expect(
      light != dark && ThemeColor.accent.resolve(in: env).components != dark && faded.alpha == 0.25
        && faded.role == ThemeColor.failure.role
        && OmnigentTheme.builtIn.map(\.id) == [
          "omni", "dracula", "github", "catppuccin", "gruvbox", "solarized", "nord", "graphite",
        ] && !OmnigentTheme.graphite.dark.canvasGlow
        && OmnigentTheme.named("does-not-exist") == .omni
        && OmnigentTheme.named(OmnigentTheme.omni.id) == .omni
        && AppearancePreference.system.colorScheme == nil
        && AppearancePreference.dark.colorScheme == .dark
        && [
          OmnigentTheme.graphite.dark.link, OmnigentTheme.omni.light.accent,
          OmnigentTheme.dracula.dark.brandAccent, OmnigentTheme.nord.light.link,
        ].map(ThemeSettingsView.hex) == ["#6585cc", "#df3c85", "#ff79c6", "#355e86"]
        && statusCases.allSatisfy {
          StatusPresentation.session(status: $0.0, isReadOnly: $0.1, failure: $0.2, pending: $0.3)
            .label == $0.4
        })
    try withScratchDefaults("theme-persist") { store in
      let prefs = ThemePreferences(defaults: store)
      var checks = prefs.paletteID == "omni" && prefs.readErrors.isEmpty
      (prefs.mode, prefs.paletteID, prefs.terminal) = (.dark, "dracula", .light)
      checks =
        checks && store.string(forKey: "web-theme") == "dark"
        && store.string(forKey: "omnigent:ui-theme-palette") == "\"dracula\""
        && store.string(forKey: "omnigent:terminal-theme") == "light"
      (prefs.paletteID, prefs.custom.contrast) = ("omni", 80)
      checks =
        checks && store.string(forKey: "omnigent:ui-theme-palette") == nil
        && store.string(forKey: "omnigent:custom-theme")?.contains("\"contrast\":80") == true
        && ThemePreferences(defaults: store).custom.contrast == 80
      for (key, val) in [
        (ThemePreferences.modeKey, "dark"), (ThemePreferences.terminalKey, "light"),
        (ThemePreferences.paletteKey, #""nord""#),
      ] { store.set(val, forKey: key) }
      prefs.reload(from: store)
      checks =
        checks && prefs.mode == .dark && prefs.terminal == .light && prefs.paletteID == "nord"
        && prefs.theme.id == "nord" && prefs.themes.last?.id == "custom"
      prefs.paletteID = #"we"ird\"#
      checks = checks && store.string(forKey: ThemePreferences.paletteKey) == #""we\"ird\\""#
      prefs.paletteID = OmnigentTheme.omni.id
      checks = checks && store.object(forKey: ThemePreferences.paletteKey) == nil
      let malformed = ThemePreferences.ReadError.malformed(key: ThemePreferences.paletteKey)
      for (key, badVal) in [
        (ThemePreferences.modeKey, "purple"), (ThemePreferences.customKey, "{"),
        (ThemePreferences.terminalKey, "neon"), (ThemePreferences.paletteKey, "not-json"),
      ] { store.set(badVal, forKey: key) }
      prefs.reload(from: store)
      checks =
        checks && malformed.description.contains(ThemePreferences.paletteKey)
        && prefs.readErrors.count == 4 && prefs.mode == .system && prefs.terminal == .auto
        && prefs.paletteID == OmnigentTheme.omni.id
        && prefs.readErrors.contains(.malformed(key: "omnigent:ui-theme-palette"))
        && prefs.readErrors.contains(.malformed(key: "web-theme"))
      SettingsPortability.resetAppearance(store)
      prefs.reload(from: store)
      let decodedOK = try [
        (nil as String?, OmnigentTheme.omni.id), (#""nord""#, "nord"), (#""custom""#, "custom"),
      ].allSatisfy { try ThemePreferences.decodePalette($0.0).get() == $0.1 }
      let prefsOK =
        checks && decodedOK && prefs.readErrors.isEmpty
        && ["nord", #""not-a-theme""#, "", "{}", "1", "\u{0}"].allSatisfy {
          ThemePreferences.decodePalette($0) == .failure(malformed)
        }
      #expect(prefsOK)
    }
  }

  @Test func customThemeSystemAccentAndCanvasGeometry() throws {
    let base = CustomTheme.default.theme()
    var (translucent, unknownBase) = (CustomTheme.default, CustomTheme.default)
    (translucent.translucentSidebar, unknownBase.basePalette) = (true, "no-such-palette")
    try withScratchDefaults("system-accent") { store in
      let (key, prefs) = (ThemePreferences.systemAccentKey, ThemePreferences(defaults: store))
      let initOK =
        !prefs.usesSystemAccent && store.object(forKey: key) == nil
        && !SettingsPortability.exportableKeys.contains(key)
      prefs.usesSystemAccent = true
      let savedAccent =
        store.object(forKey: key) as? Bool == true
        && ThemePreferences(defaults: store).usesSystemAccent
      SettingsPortability.resetAppearance(store)
      prefs.reload(from: store)
      store.set("yes", forKey: key)
      let bad = ThemePreferences(defaults: store)
      let accentOK =
        initOK && savedAccent && !prefs.usesSystemAccent && prefs.readErrors.isEmpty
        && !bad.usesSystemAccent && bad.readErrors == [.malformed(key: key)]
      #expect(accentOK)
    }
    let swapped = OmnigentTheme.omni.withSystemAccent()
    func card(_ id: String, _ left: Int, _ top: Int) -> CanvasCard {
      .init(id: id, title: id, state: .idle, workspace: "/repo", left: left, top: top)
    }
    let bounds = CanvasGeometry(cards: [card("a", -320, 0), card("b", 320, 160)])
    let wide = CanvasGeometry(cards: [card("a", 0, 0), card("b", 3_200, 0)])
    let (content, view, small) = (
      CGSize(width: 4_000, height: 3_000), CGSize(width: 800, height: 600),
      CGSize(width: 1_000, height: 700)
    )
    func scroll(_ left: CGFloat, _ top: CGFloat, content: CGSize = content) -> CanvasScroll {
      .init(
        offset: CGPoint(x: left, y: top), content: content, container: view,
        visible: CGRect(x: left, y: top, width: view.width, height: view.height))
    }
    let contrastOK = [-1e9, 0, 50, 100, 1e9, Double.nan, Double.infinity].allSatisfy {
      var custom = CustomTheme.default
      custom.contrast = $0
      let theme = custom.theme()
      return theme.id == "custom" && theme.light.sidebarTint != nil
    }
    let snappedOK =
      ([
        (0, 47, 32), (0, 48, 64), (0, -16, 0), (0, -17, -32), (320, 15.4, 320),
        (.max, 10, CanvasGeometry.maxCoordinate), (.min, .nan, -CanvasGeometry.maxCoordinate),
      ] as [(Int, CGFloat, Int)]).allSatisfy { CanvasGeometry.snapped($0.0, by: $0.1) == $0.2 }
    let accentPairs = [
      (swapped.light, OmnigentTheme.omni.light), (swapped.dark, OmnigentTheme.omni.dark),
    ]
    let accentSwapped = accentPairs.allSatisfy { pair in
      let (a, b) = pair
      return a.accent == OmnigentTheme.systemAccent && a.selection != b.selection
        && a.brandAccent == b.brandAccent && a.link == b.link && a.canvas == b.canvas
    }
    #expect(
      accentSwapped && contrastOK && ThemeSettingsView.hex(base.light.canvas ?? .black) == "#fffeff"
        && ThemeSettingsView.hex(base.dark.canvas ?? .white) == "#0e0b19"
        && translucent.theme().light.sidebarTint == nil
        && translucent.theme().dark.sidebarTint == nil && unknownBase.theme().id == "custom"
        && snappedOK && bounds.origin == CGPoint(x: -384, y: -64)
        && bounds.size == CGSize(width: 640 + 280 + 128, height: 160 + 132 + 128)
        && bounds.offset(of: card("a", -320, 0)) == CGSize(width: 64, height: 64)
        && wide.fitZoom(CGSize(width: 10_000, height: 10_000)) == 1
        && wide.fitZoom(CGSize(width: 1, height: 1)) == CanvasGeometry.minZoom
        && wide.fitZoom(.zero) == 1
        && abs(wide.fitZoom(CGSize(width: wide.size.width / 2, height: 10_000)) - 0.5) < 0.0001
        && CanvasGeometry.snappedOffset(left: 64, top: 0, by: CGSize(width: 50, height: -20))
          == CGSize(width: 64, height: -32)
        && CanvasGeometry.recentered(
          CGPoint(x: 500, y: 300), from: view, to: CGSize(width: 1_000, height: 500))
          == CGPoint(x: 400, y: 350)
        && CanvasGeometry.recentered(
          CGPoint(x: 20, y: 0), from: view, to: CGSize(width: 1_200, height: 600)) == .zero
        && CanvasGeometry.isUserScroll(from: scroll(0, 0), to: scroll(0, 120))
        && !CanvasGeometry.isUserScroll(from: scroll(0, 0), to: scroll(0, 0))
        && !CanvasGeometry.isUserScroll(
          from: scroll(0, 0), to: scroll(40, 0, content: CGSize(width: 5_000, height: 3_000)))
        && !CanvasGeometry.isUserScroll(
          from: scroll(900, 600, content: small), to: scroll(200, 100, content: small))
    )
  }

  @Test func shortWindowAndTerminalSplit() throws {
    let sizeCases: [(WindowSizeClass?, WindowSizeClass?, WindowSizeClass?)] = [
      (.regular, .compact, .compact), (.compact, .compact, .compact),
      (.regular, .regular, .regular), (.compact, .regular, .compact), (.regular, nil, .regular),
    ]
    let right = try #require(TerminalSplitState.splitting(nil, with: "zsh_1", axis: .columns))
    let down = try #require(TerminalSplitState.splitting(right, with: "bash_2", axis: .rows))
    guard case .split(_, _, let first, let second) = down.layout else {
      Issue.record("not a split")
      return
    }
    let closed = try #require(down.removing(.shell("bash_2")))
    let geom = right.layout.geometry(in: CGRect(x: 0, y: 0, width: 400, height: 300))
    let divider = try #require(geom.dividers.first)
    #expect(
      sizeCases.allSatisfy {
        ShortWindowLayout.horizontalClass(horizontal: $0.0, vertical: $0.1) == $0.2
      }
        && right.layout
          == .split(
            axis: .columns, ratio: 0.5, first: .pane(.agent), second: .pane(.shell("zsh_1")))
        && right.focused == .shell("zsh_1")
        && down.layout.keys == [.agent, .shell("zsh_1"), .shell("bash_2")] && first == .pane(.agent)
        && second
          == .split(
            axis: .rows, ratio: 0.5, first: .pane(.shell("zsh_1")), second: .pane(.shell("bash_2")))
        && TerminalSplitState.splitting(down, with: "zsh_1", axis: .rows) == down
        && down.focused == .shell("bash_2") && down.cycling(by: 1).focused == .agent
        && down.cycling(by: -1).focused == .shell("zsh_1") && down.focusing(.shell("gone")) == down
        && closed.layout.keys == [.agent, .shell("zsh_1")] && closed.focused == .agent
        && closed.removing(.shell("zsh_1")) == nil && TerminalSplitLayout.clamped(.nan) == 0.5
        && geom.panes.map(\.frame.width) == [200, 200] && divider.offset == 200
        && divider.ratio(at: CGPoint(x: 300, y: 10)) == 0.75
        && divider.ratio(at: CGPoint(x: 390, y: 10)) == 0.75
        && [(0.9, 0.75), (0.1, 0.25), (0.6, 0.6)].allSatisfy { val, want in
          if case .split(_, let ratio, _, _) = right.resizing(at: [], to: val).layout {
            ratio == want
          } else {
            false
          }
        })
    let store = try makeScratchDefaults("terminal-split")
    let panes = TerminalSplitPanes(sessionID: "conv_a", defaults: store)
    let initNil = panes.state == nil
    panes.split(with: "a", axis: .rows)
    panes.resize(at: [], to: 0.3)
    store.set(Data("{}".utf8), forKey: TerminalSplitPanes.keyPrefix + "conv_c")
    let persistOK =
      initNil && TerminalSplitPanes(sessionID: "conv_a", defaults: store).state == panes.state
      && TerminalSplitPanes(sessionID: "conv_b", defaults: store).state == nil
      && TerminalSplitPanes(sessionID: "conv_c", defaults: store).state == nil
    panes.remove(.shell("a"))
    let tracked = TerminalSplitPanes(sessionID: "conv_t", defaults: try makeScratchDefaults("ts-t"))
    for shell in ["a", "b"] { tracked.split(with: shell, axis: .columns) }
    let restored = TerminalSplitPanes(
      sessionID: "conv_r", defaults: try makeScratchDefaults("ts-r"))
    restored.split(with: "x", axis: .columns)
    restored.follow(listedTerminalIDs: ["agent"])
    for ids: Set<String> in [["agent", "a", "b"], ["agent", "a"], [], ["agent"]] {
      tracked.follow(listedTerminalIDs: ids)
    }
    let trackedOK = tracked.state?.layout.keys == [.agent, .shell("a")]
    tracked.prune(keeping: ["agent"])
    var (splits, closedPanes): ([(TerminalSplitAxis, String)], [TerminalPaneKey]) = ([], [])
    let controls = TerminalSplitControls(
      panes: tracked, shells: ["zsh", "bash"], isBusy: false, split: { splits.append(($0, $1)) },
      close: { closedPanes.append($0) })
    var (hidden, shown, split) = (
      SessionCommandActions(), SessionCommandActions(), SessionCommandActions()
    )
    controls.addCommands(to: &hidden, isShown: false)
    controls.addCommands(to: &shown, isShown: true)
    shown.splitTerminalDown?()
    let prunedNil = tracked.state == nil
    tracked.split(with: "a", axis: .columns)
    controls.addCommands(to: &split, isShown: true)
    split.closeTerminalPane?()
    split.nextTerminalPane?()
    #expect(
      persistOK && store.data(forKey: TerminalSplitPanes.keyPrefix + "conv_a") == nil
        && restored.state?.layout.keys.contains(.shell("x")) == true && trackedOK && prunedNil
        && hidden.offersTerminalSplit && hidden.splitTerminalRight == nil
        && splits.map(\.0) == [.rows] && splits.map(\.1) == ["zsh"]
        && shown.closeTerminalPane == nil && shown.nextTerminalPane == nil
        && closedPanes == [.shell("a")] && tracked.state?.focused == .agent)
  }
}

#if os(macOS)
  @MainActor private func moveEvent(_ screen: OffscreenWindow<NSView>, toX: CGFloat) throws
    -> NSEvent
  { try screen.mouseEvent(.mouseMoved, location: CGPoint(x: toX, y: 100), count: 0, pressure: 0) }

  @Suite("Design system, theme settings & inner scroll views", .serialized)
  @MainActor struct DesignSystemAndScrollTests {
    private final class OuterScroller: NSView, RoutedScroller {
      var taken: [NSEvent.Phase] = []
      var isOutermost: Bool { true }
      func accepts(_ event: NSEvent) -> Bool { true }
      func scroll(for event: NSEvent) { taken.append(event.phase) }
      override func scrollWheel(with event: NSEvent) {
        ScrollGestureRouter.deliver(event, to: self)
      }
    }
    private final class RecordingInnerScrollView: InnerScrollView {
      var taken: [NSEvent.Phase] = []
      override func scroll(for event: NSEvent) {
        taken.append(event.phase)
        super.scroll(for: event)
      }
    }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private struct Nest {
      let window: NSWindow
      let outer = OuterScroller(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
      let inner = RecordingInnerScrollView(frame: CGRect(x: 0, y: 100, width: 200, height: 100))
      init(content: CGSize) {
        (inner.hasVerticalScroller, inner.hasHorizontalScroller) = (
          content.height > 100, content.width > 200
        )
        inner.documentView = FlippedView(frame: CGRect(origin: .zero, size: content))
        outer.addSubview(inner)
        window = NSWindow(
          contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 300),
          styleMask: [.borderless], backing: .buffered, defer: true)
        (window.isReleasedWhenClosed, window.contentView) = (false, outer)
      }
      func close() { window.contentView = nil }
      func reset() { (outer.taken, inner.taken) = ([], []) }
      func send(_ steps: [(CGScrollPhase?, CGMomentumScrollPhase, Int32, Int32, Bool)]) throws {
        for (phase, mom, across, down, toOuter) in steps {
          let evt = try #require(
            CGEvent(
              scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
              wheel2: across, wheel3: 0))
          evt.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
          evt.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(mom.rawValue))
          let nsEvt = try #require(NSEvent(cgEvent: evt))
          if toOuter { outer.scrollWheel(with: nsEvt) } else { inner.scrollWheel(with: nsEvt) }
        }
      }
    }

    @Test func alertFocusBannersCopyConfirmationsAndBoundedScroll() async throws {
      func copyHost(in ctx: NativeViewContext) -> NSView {
        NativeStack(views: [
          ContentAction("Copy", in: ctx) {
            ctx.copyWithConfirmation("the text", confirmation: "Link copied")
          },
          contentMenu("More", iconOnly: false, in: ctx) {
            [
              ConfirmedCopyButton(
                title: "Copy path", systemImage: "doc", text: "/tmp/a", confirmation: "Path copied"
              ).entry(in: ctx)
            ]
          },
        ])
      }
      SystemSideEffects.reset()
      SystemSideEffects.showAlertSheets()
      defer { SystemSideEffects.reset() }
      let (log, withAction, noAction) = (
        ActionLog(),
        EditedValue<TransientBanner?>(TransientBanner(message: "Reply sent", actionTitle: "Open")),
        EditedValue<TransientBanner?>(TransientBanner(message: "Done", actionTitle: "Open"))
      )
      try await withSlot(width: 400, height: 300, resetSideEffects: false) { screen in
        let title = NativeValue.local("Old title")
        let session = NativeValue<SessionSummary?>.local(.init(id: "chosen", title: title.value))
        try #require(
          NativeViewContext(view: screen.host).sessionRenamePrompt(
            session, text: title, rename: nil))
        try await screen.drive(
          .act { scr in
            try #require(
              await scr.waitUntil {
                (scr.window.attachedSheet?.firstResponder as? NSTextView).map {
                  $0.string == "Old title" && $0.selectedRange() == NSRange(location: 0, length: 9)
                } == true
              })
          }, .type("New"), .exp(title.value == "New"),
          .act { scr in
            if let sheet = scr.window.attachedSheet { scr.window.endSheet(sheet) }
            SystemSideEffects.reset()
            scr.window.setContentSize(NSSize(width: 400, height: 200))
          },
          .show(
            NSView().transientBanner(withAction.binding, in: .init()) {
              log.record("run \($0.message)")
            }), .has("Reply sent", "Open"), .ctl(0),
          .exp(log.take() == ["run Reply sent"] && withAction.value == nil),
          .show(NSView().transientBanner(noAction.binding, in: .init())),
          .see(["Done"], hidden: ["Open"]), .show(NativeViewContext().copyConfirmations(copyHost)),
          .ctl(0), .has("Link copied"), .exp(copiedText() == "the text"),
          .act {
            try $0.choose(
              "Copy path", in: try $0.openMenu(try #require($0.controlFrames.last).center))
          }, .has("Path copied"), .exp(copiedText() == "/tmp/a"), .show(copyHost(in: .init())),
          .ctl(0), .not("Link copied"), .exp(copiedText() == "the text"))
        for (height, want): (CGFloat, CGFloat) in [(30, 30), (500, 100)] {
          screen.show(
            NativeStack(views: [
              boundedScrollView(SizedContent(NSView(), height: height), maxHeight: 100)
            ]))
          let scroll = try screen.first(NSScrollView.self)
          #expect(scroll.frame.height == want && (height <= 100 || scroll is InnerScrollView))
        }
      }
    }

    @Test func themeSettingsContrastAndReadErrors() async throws {
      let store = try makeScratchDefaults("theme-settings")
      let (prefs, base) = (
        ThemePreferences(defaults: store), ThemePreferences(defaults: store).theme
      )
      func root(_ target: ThemePreferences) -> NSView {
        settingsFormRoot(store: store, scheme: .dark, ThemeSettingsView(preferences: target))
      }
      try await withSlot(root(prefs), width: 800, height: 1_600) { view in
        let other = try #require(OmnigentTheme.builtIn.last { $0.id != prefs.paletteID })
        let popUp = try view.view(NSPopUpButton.self, id: "settings.theme")
        let titles = try view.titles(inPopUp: popUp)
        @MainActor func pickWell(_ idx: Int, _ color: NSColor) -> UIStep {
          .act { scr in
            let wells = scr.views(NSColorWell.self)
            try #require(wells.count == 2)
            wells[idx].color = color
            _ = wells[idx].sendAction(wells[idx].action, to: wells[idx].target)
            scr.settle()
          }
        }
        try await view.drive(
          .seg(2), .pop(TerminalThemePreference.dark.title, TerminalThemePreference.auto.title),
          .act { try $0.choose(other.name, inPopUp: popUp) }, .wait, .has(other.blurb),
          .act { scr in
            let toggle = try scr.view(NSSwitch.self, id: "settings.translucent-sidebar")
            toggle.scrollToVisible(toggle.bounds)
            scr.settle()
            try scr.click(toggle)
          },
          .exp(
            prefs.mode == AppearancePreference.allCases[2]
              && store.string(forKey: ThemePreferences.modeKey) == prefs.mode.rawValue
              && prefs.terminal == .dark && titles == prefs.themes.map(\.name)
              && prefs.paletteID == "custom" && prefs.custom.translucentSidebar
              && prefs.custom.basePalette == other.id
              && prefs.custom.accent == ThemeSettingsView.hex(other.light.accent)),
          .act { _ in prefs.paletteID = OmnigentTheme.omni.id }, .tick,
          pickWell(1, NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)),
          .exp(
            prefs.paletteID == "custom" && prefs.custom.darkTint == "#0000ff"
              && prefs.custom.darkAccent == ThemeSettingsView.hex(base.dark.accent)
              && prefs.custom.tint == ThemeSettingsView.hex(base.light.canvas ?? .white)),
          pickWell(0, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)),
          .exp(prefs.paletteID == "custom"),
          .act {
            var custom = CustomTheme.default
            custom.contrast = 42.4
            prefs.custom = custom
            $0.show(root(prefs))
          }, .has("42"),
          .act { scr in
            let slider = try scr.first(NSSlider.self)
            let frame = slider.convert(slider.bounds, to: scr.host)
            try scr.click(CGPoint(x: frame.maxX - 2, y: frame.midY))
            store.set(
              ##"{"accent":"#000000","basePalette":"omni","contrast":1e300,"darkAccent":"#000000","darkTint":"#000000","tint":"#ffffff","translucentSidebar":false}"##,
              forKey: ThemePreferences.customKey)
            store.set("not a mode", forKey: ThemePreferences.modeKey)
          },
          .act { scr in
            let bad = ThemePreferences(defaults: store)
            scr.show(root(bad))
            try scr.expectShows("100", try #require(bad.readErrors.first).description)
            #expect(
              prefs.paletteID == "custom" && prefs.custom.contrast > 90
                && bad.custom.contrast == 1e300)
          })
      }
    }

    @Test func innerScrollGestureRoutingAndSidewaysContent() throws {
      typealias Step = (CGScrollPhase?, CGMomentumScrollPhase, Int32, Int32, Bool)
      func step(
        _ phase: CGScrollPhase? = nil, _ mom: CGMomentumScrollPhase = .none, _ hor: Int32 = 0,
        _ ver: Int32 = 0, out: Bool = false
      ) -> Step { (phase, mom, hor, ver, out) }
      let vertical = Nest(content: CGSize(width: 200, height: 500))
      defer { vertical.close() }
      try vertical.send([step(nil, .none, 0, 20)])
      let firstOuter = vertical.outer.taken.count == 1
      try vertical.send([step(nil, .none, 0, -20)])
      #expect(firstOuter && vertical.outer.taken.count == 1 && vertical.inner.taken.count == 1)
      vertical.inner.contentView.scroll(to: .zero)
      let allPhases: [NSEvent.Phase] = [.began, .changed, .changed, .ended]
      for (steps, outerWant, innerWant): ([Step], [NSEvent.Phase], [NSEvent.Phase]) in [
        (
          [
            step(.began, .none, 0, 20), step(.changed, .none, 0, 20), step(.changed, .none, 0, -20),
            step(.ended),
          ], allPhases, []
        ),
        (
          [
            step(.began, .none, 0, -20), step(.changed, .none, 0, -20),
            step(.changed, .none, 0, 20), step(.ended),
          ], [], allPhases
        ),
      ] {
        vertical.reset()
        try vertical.send(steps)
        #expect(vertical.outer.taken == outerWant && vertical.inner.taken == innerWant)
      }
      let horiz = Nest(content: CGSize(width: 600, height: 100))
      defer { horiz.close() }
      for (steps, innerCount, outerCount): ([Step], Int, Int) in [
        (
          [
            step(.began, .none, -20), step(.changed, .none, -20, 30), step(.ended),
            step(nil, .begin, -10), step(nil, .continuous, 0, 10), step(nil, .end),
          ], 6, 0
        ),
        (
          [
            step(.began, .none, 0, 20), step(.changed, .none, -30), step(.ended),
            step(nil, .begin, 0, 10), step(nil, .end),
          ], 0, 5
        ), ([step(.began, .none, -20), step(.ended)], 2, 0),
        (
          [
            step(.began, .none, 0, 20, out: true), step(.changed, .none, -30), step(.ended),
            step(nil, .begin, -10), step(nil, .end),
          ], 0, 5
        ),
      ] {
        horiz.reset()
        try horiz.send(steps)
        #expect(horiz.inner.taken.count == innerCount && horiz.outer.taken.count == outerCount)
      }
      horiz.reset()
      try horiz.send([step(.began)])
      let idleStart = horiz.inner.taken.isEmpty && horiz.outer.taken.isEmpty
      try horiz.send([step(.changed, .none, -20), step(.ended)])
      let lockedInner = horiz.inner.taken == [.began, .changed, .ended]
      horiz.reset()
      try horiz.send([step(.began), step(.changed, .none, 0, 20), step(.ended)])
      #expect(
        idleStart && lockedInner && horiz.inner.taken.isEmpty
          && horiz.outer.taken == [.began, .changed, .ended])
      let slot = LiveSlot(CGFloat(100)) { width, _ in
        NativeStack(views: [
          SidewaysScrollView(content: SizedContent(NSView(), width: width, height: 40))
        ])
      }
      try withWindow(slot, width: 300, height: 200) { screen in
        let initiallyNone = screen.views(NSScrollView.self).isEmpty
        slot.show(600, on: screen)
        let scroll = try screen.first(InnerScrollView.self)
        let scroller =
          scroll.scrollerStyle == .legacy
          ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        #expect(
          initiallyNone && scroll.frame.size == CGSize(width: 300, height: 40 + scroller)
            && scroll.documentView?.frame.width == 600)
      }
    }
  }

  @Suite("Adaptive shell, peek & sidebar slide", .serialized)
  @MainActor struct AdaptiveShellAndSlideTests {
    private struct ShellHarness {
      let spy = SidebarSpy(SidebarFixture.state)
      var tabs: (state: TabsState, actions: TabActions)?
      var toggle: SidebarToggle?
      var width: LayoutWidth = .regular
      var trailingItems: Int?
      func makeView() -> NSView {
        AppShell(
          sidebar: spy.state,
          selection: NativeValue(get: { spy.selection }, set: { spy.selection = $0 }),
          searchText: NativeValue(get: { spy.search }, set: { spy.search = $0 }),
          actions: spy.actions, tabs: tabs
        ) { dest, detailCtx in
          detailCtx.titlebarTrailingItems?(trailingItems)
          return NSTextField(labelWithString: "detail of \(dest.map { "\($0)" } ?? "nothing")")
        }.makeView(
          in: NativeViewContext().setting(\.sidebarToggle, toggle).setting(\.layoutWidth, width))
      }
    }
    private final class WidthLog: NSView {
      var widths: [CGFloat] = []
      override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { widths.append(newSize.width) }
        super.setFrameSize(newSize)
      }
    }
    private final class Split {
      let (window, controller, sidebarItem, column, slide):
        (NSWindow, NSSplitViewController, NSSplitViewItem, WidthLog, SidebarSlide)
      init(mode: SidebarSlideMode) {
        NSApplication.shared.setActivationPolicy(.accessory)
        (controller, column) = (NSSplitViewController(), WidthLog())
        let (sideVC, colVC) = (NSViewController(), NSViewController())
        (sideVC.view, colVC.view) = (
          NSView(frame: CGRect(x: 0, y: 0, width: 248, height: 600)), column
        )
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sideVC)
        let colItem = NSSplitViewItem(viewController: colVC)
        colItem.automaticallyAdjustsSafeAreaInsets = false
        for item in [sidebarItem, colItem] { controller.addSplitViewItem(item) }
        let frame = CGRect(x: -20_000, y: -20_000, width: 1_000, height: 600)
        window = NSWindow(
          contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView],
          backing: .buffered, defer: false)
        (window.isReleasedWhenClosed, window.contentViewController) = (false, controller)
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        slide = SidebarSlide(controller, mode: mode)
        MainLoop.run(for: 0.2)
      }
      func close() {
        slide.finish()
        window.orderOut(nil)
        window.contentViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      var columnFrame: NSRect { column.convert(column.bounds, to: nil) }
      func toggle() { controller.toggleSidebar(nil) }
      var columnMove: CABasicAnimation? {
        column.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation
      }
      var transition: CATransition? {
        controller.splitView.layer?.animation(forKey: kCATransition) as? CATransition
      }
    }
    private func splitItems(_ screen: OffscreenWindow<NSView>) -> [NSSplitViewItem] {
      (screen.views(NSSplitView.self).first?.delegate as? NSSplitViewController)?.splitViewItems
        ?? []
    }

    @Test func peekLifecycleAndSheetBlock() async throws {
      let (columns, ctx) = (ShellColumns(.detailOnly), NativeViewContext())
      let surface = WorkspaceColumns(columns: columns)
      surface.prepare(in: ctx)
      let sidebar = SidebarView(
        state: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()))
      surface.onPeekChange = { [weak surface] in surface?.showSidebar(sidebar, in: ctx) }
      surface.showSidebar(sidebar, in: ctx)
      try await withWindow(surface, width: 800, height: 500, resetSideEffects: false) { screen in
        @MainActor func tracker() -> NSView? {
          screen.allViews.first { $0 is LeadingEdgePointerTracker && !$0.isHidden }
        }
        @MainActor func peeking() -> Bool {
          screen.drawnViews.contains { $0.accessibilityIdentifier() == "sidebar-peek" }
        }
        let view = try #require(tracker())
        @MainActor func ptr(_ kind: Int, _ pos: CGFloat) -> UIStep {
          .act { scr in
            let event = try moveEvent(scr, toX: pos)
            if kind == 0 {
              view.mouseMoved(with: event)
            } else if kind == 1 {
              view.mouseEntered(with: event)
            } else {
              view.mouseExited(with: event)
            }
          }
        }
        @MainActor func pause(_ dur: Duration) -> UIStep {
          .act { scr in
            try await Task.sleep(for: dur + .milliseconds(30))
            scr.settle(0.05)
          }
        }
        let pulse: UIStep = .act { scr in
          scr.settle(0.005)
          for _ in 0..<3 { await Task.yield() }
        }
        try await screen.drive(
          .exp(!peeking()), ptr(0, 2), pulse, ptr(0, 300), pause(SidebarPeek.revealDelay),
          .exp(!peeking()), ptr(1, 2), .slp(0.02),
          .act {
            let before = !peeking()
            let after = await $0.waitUntil { peeking() }
            #expect(before && after)
          }, .has("Beta"),
          ptr(0, 100), pause(SidebarPeek.hideDelay), .exp(peeking()), ptr(2, 0), pulse,
          ptr(0, 100), .slp(0.005), pause(SidebarPeek.hideDelay), .exp(peeking()), ptr(2, 0),
          .act { #expect(await $0.waitUntil { !peeking() }) }, ptr(1, 2),
          .act { #expect(await $0.waitUntil { peeking() }) })
        for (collapsed, expectedNil) in [(false, true), (true, false)] {
          columns.sidebar?.isCollapsed = collapsed
          screen.settle(0.4)
          #expect(!peeking() && (tracker() == nil) == expectedNil)
        }
        let (sheetView, sheet) = (
          try #require(tracker()),
          NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        )
        try sheetView.mouseMoved(with: moveEvent(screen, toX: 2))
        screen.window.beginSheet(sheet, completionHandler: nil)
        defer { screen.window.endSheet(sheet) }
        for _ in 0..<2 {
          try await screen.drive(
            pause(SidebarPeek.revealDelay), .exp(!peeking()),
            .act { try sheetView.mouseMoved(with: moveEvent($0, toX: 2)) })
        }
      }
    }

    @Test func measuredWidthLaunchStateToggleAndToolbars() async throws {
      try withScratchDefaults("adaptive-launch") { defaults in
        #expect(
          SidebarLaunchState.read(defaults) == nil
            && ([("peek", .peek), ("collapsed", .collapsed), ("other", nil)]
              as [(String, SidebarLaunchState?)]).allSatisfy {
                defaults.set($0.0, forKey: SidebarLaunchState.defaultsKey)
                return SidebarLaunchState.read(defaults) == $0.1
              }
        )
      }
      let toggle = SidebarToggle()
      let mainHarness = ShellHarness(toggle: toggle)
      mainHarness.spy.selection = .session("beta")
      try await withSlot(width: 800, height: 300) { screen in
        for (size, forceCompact, want): (CGFloat, Bool, LayoutWidth) in [
          (800, false, .regular), (400, false, .compact), (800, true, .compact),
        ] {
          let columns = WorkspaceColumns(columns: ShellColumns(.detailOnly))
          let ctx = NativeViewContext().setting(\.layoutWidth, forceCompact ? .compact : .regular)
          columns.prepare(in: ctx)
          screen.window.setContentSize(NSSize(width: size, height: 300))
          screen.show(columns)
          #expect(columns.detailContext(ctx).layoutWidth == want)
        }
        screen.window.setContentSize(NSSize(width: 1_100, height: 700))
        screen.show(mainHarness.makeView())
        try screen.expectShows("Beta", "detail of session(\"beta\")")
        #expect(splitItems(screen).first?.isCollapsed == false)
        for hidden in [true, false, true] {
          toggle()
          #expect(MainLoop.settle(until: { splitItems(screen).first?.isCollapsed == hidden }))
        }
        screen.settle(0.3)
        let tracker = try #require(screen.allViews.first { $0 is LeadingEdgePointerTracker })
        let sidebarRows = { try screen.shownText().count { $0 == "Beta" } }
        let rowsBefore = try sidebarRows()
        tracker.mouseMoved(with: try moveEvent(screen, toX: 2))
        let revealed = try await screen.waitUntil { try sidebarRows() > rowsBefore }
        screen.settle(0.3)
        #expect(
          revealed
            && screen.allViews.contains {
              $0.accessibilityIdentifier() == "sidebar-peek" && !$0.isHidden
                && $0.frame.width == AppShellMetrics.sidebarIdealWidth
            })
      }
      let titled: NSWindow.StyleMask = [.titled, .resizable, .fullSizeContentView]
      try await withSlot(ShellHarness().makeView(), width: 1_100, height: 700, styleMask: titled) {
        live in
        let sidebar = try #require(splitItems(live).first)
        let button = {
          live.window.toolbar?.items.first { $0.itemIdentifier.rawValue == "workspace.sidebar" }
        }
        live.window.setContentSize(CGSize(width: 1_100, height: 701))
        let placed = await live.waitUntil { button()?.isVisible == true }
        let view = try #require(placed ? button()?.view : nil)
        for hidden in [true, false] {
          try live.click(view)
          #expect(MainLoop.settle(until: { sidebar.isCollapsed == hidden }, timeout: 1))
        }
        let tabs = (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabSpy().actions)
        for (shell, width, expectedIDs, hiddenIDs, expectsDetail):
          (ShellHarness, CGFloat, [String], [String], Bool) in [
            (
              ShellHarness(tabs: tabs, trailingItems: 2), 1_100,
              ["workspace.sidebar", "workspace.separator", "workspace.tabs", "workspace.controls"],
              [], true
            ),
            (
              ShellHarness(tabs: tabs, width: .compact), 500, ["workspace.controls"],
              ["workspace.tabs"], true
            ),
            (
              ShellHarness(), 1_100, ["workspace.sidebar"],
              ["workspace.tabs", "workspace.controls"], false
            ),
          ]
        {
          live.window.setContentSize(NSSize(width: width, height: 700))
          live.show(shell.makeView())
          live.settle(0.5)
          let items = live.window.toolbar?.items ?? []
          let ids = items.map(\.itemIdentifier.rawValue)
          #expect(
            expectedIDs.allSatisfy(ids.contains) && hiddenIDs.allSatisfy { !ids.contains($0) }
              && (expectedIDs.count != 4
                || (ids.filter { $0.hasPrefix("workspace.") } == expectedIDs
                  && items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view != nil
                  && items.first { $0.itemIdentifier.rawValue == "workspace.controls" }?.view != nil))
          )
          if expectsDetail { try live.expectShows("detail of nothing") }
        }
      }
    }

    @Test func prerenderedInstantSlideAndModeSetting() throws {
      let split = Split(mode: .prerendered)
      defer { split.close() }
      for hiding in [true, false] {
        let (before, start) = (split.column.widths.count, split.columnFrame)
        split.toggle()
        MainLoop.run(for: 0.05)
        let fromX = try #require(split.columnMove?.fromValue as? CGFloat)
        var ok =
          split.sidebarItem.isCollapsed == hiding && split.column.widths.count == before + 1
          && split.slide.isSliding && abs(fromX - (start.midX - split.columnFrame.midX)) < 1
          && (hiding ? fromX > 0 : fromX < 0) && split.transition?.type == .fade
        if hiding {
          ok =
            ok && SidebarSlide.collapsesAtOnce(split.sidebarItem)
            && abs(split.column.frame.width - 1_000) < 1
        } else {
          let sideView = split.sidebarItem.viewController.view
          let sideMove = try #require(
            sideView.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation)
          let sideFrom = try #require(sideMove.fromValue as? CGFloat)
          ok = ok && abs(sideFrom + sideView.convert(sideView.bounds, to: nil).maxX) < 1
        }
        MainLoop.run(for: SidebarSlide.duration + 0.5)
        #expect(
          ok && !split.slide.isSliding && split.columnMove == nil && split.transition == nil
            && split.column.widths.count == before + 1)
      }
      let columns = ShellColumns(.all)
      columns.sidebar = split.sidebarItem
      #expect(
        !columns.applySidebarRequest(.automatic, in: split.window)
          && !columns.applySidebarRequest(.detailOnly, in: nil))
      for vis in [SidebarVisibility.detailOnly, .all] {
        #expect(
          columns.applySidebarRequest(vis, in: split.window)
            && split.sidebarItem.isCollapsed == (vis == .detailOnly)
            && !columns.applySidebarRequest(vis, in: split.window))
        MainLoop.run(for: SidebarSlide.duration + 0.05)
      }
      let instant = Split(mode: .instant)
      defer { instant.close() }
      let beforeInst = instant.column.widths.count
      instant.toggle()
      MainLoop.run(for: 0.05)
      #expect(
        instant.sidebarItem.isCollapsed && instant.column.widths.count == beforeInst + 1
          && !instant.slide.isSliding && instant.columnMove == nil)
      try withScratchDefaults("sidebar-slide") { defaults in
        #expect(
          SidebarSlideMode.read(defaults) == .prerendered
            && [("animated", SidebarSlideMode.animated), ("instant", .instant)].allSatisfy {
              defaults.set($0.0, forKey: "omnigent:sidebar-slide")
              return SidebarSlideMode.read(defaults) == $0.1
            })
      }
    }
  }
#elseif os(iOS)
  @Suite("Bounded iOS scroll views", .serialized)
  @MainActor struct TouchInnerScrollViewTests {
    @Test(arguments: [30, 500])
    func boundedHeight(contentHeight: Int) async throws {
      let height = CGFloat(contentHeight)
      let content = boundedScrollView(SizedContent(UIView(), height: height), maxHeight: 100)
      let measured = content.contentSizeThatFits(width: 200).height
      let window = try InProcessWindow(view: UIView(), width: 320, height: 640)
      defer { window.close() }
      window.controller.view.addSubview(content)
      content.frame = CGRect(x: 0, y: 100, width: 200, height: measured)
      await window.settle()
      let scroll = try #require(window.views(UIScrollView.self).first)
      scroll.scrollRectToVisible(CGRect(x: 0, y: height - 1, width: 1, height: 1), animated: false)
      #expect(
        measured == min(100, height) && scroll.bounds.height == min(100, height)
          && scroll.contentSize.height == height && abs(scroll.bounds.maxY - height) < 1)
    }
  }
#endif
