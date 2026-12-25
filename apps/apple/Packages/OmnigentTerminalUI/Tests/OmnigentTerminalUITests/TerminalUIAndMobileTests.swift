#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  @MainActor private final class ListActions {
    var created: [String] = []
    var closed: [String] = []
    var selection: String?
  }

  extension OffscreenWindow {
    fileprivate var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }.map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }.map { CGPoint(x: $0.midX, y: $0.midY) }
    }
    fileprivate func settingsMenu(_ suffix: String) throws -> NSMenu {
      try #require(
        try firstView(NSPopUpButton.self) {
          $0.accessibilityIdentifier() == "settings.terminal-" + suffix
        }.menu)
    }
  }

  @Suite(.serialized) struct TerminalMacUITests {
    private func listScreen(
      items: [TerminalListItem], canEdit: Bool = true, error: String? = nil,
      actions: ListActions = ListActions()
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let view = TerminalListView(
        items: items, shellChoices: ["zsh", "bash"], canEdit: canEdit, errorMessage: error,
        selection: NativeValue(get: { actions.selection }, set: { actions.selection = $0 }),
        onCreate: { actions.created.append($0) }, onClose: { actions.closed.append($0) })
      return offscreen(view, 500, 400)
    }

    @Test func terminalListAndNewMenu() throws {
      let shell = TerminalListItem(
        id: "terminal_zsh", title: "zsh · one", status: .active, isAgentTerminal: false)
      let agent = TerminalListItem(
        id: "terminal_agent", title: "agent · two", status: .idle, isAgentTerminal: true)
      let empty = listScreen(items: [], error: "could not load")
      defer { empty.close() }
      #expect(try empty.showsAll("No terminals yet.", "could not load"))
      let actions = ListActions()
      let screen = listScreen(items: [shell, agent], actions: actions)
      defer {
        screen.close()
        SystemSideEffects.answer()
      }
      #expect(try screen.showsAll("zsh · one", "agent · two"))
      let shellMenu = try #require(try screen.contextMenu(at: screen.rowPoints[0]))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      let keptOpen = actions.closed.isEmpty
      SystemSideEffects.answer()
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      let agentMenu = try screen.contextMenu(at: screen.rowPoints[1])
      let readOnly = listScreen(items: [shell], canEdit: false)
      defer { readOnly.close() }
      let roMenu = try readOnly.contextMenu(at: readOnly.rowPoints[0])
      #expect(keptOpen && actions.closed == ["terminal_zsh"])
      #expect(agentMenu?.items.contains { $0.title == "Close Terminal" } != true)
      #expect(roMenu?.items.contains { $0.title == "Close Terminal" } != true)
      var created: [String] = []
      let newWin = offscreen(
        NewTerminalMenu(shellChoices: ["zsh", "bash"]) { created.append($0) }, 200, 60)
      defer { newWin.close() }
      let menu = try #require(try newWin.firstView(NSPopUpButton.self).menu)
      try newWin.choose("bash", in: menu)
      #expect(menu.items.map(\.title).filter { !$0.isEmpty }.suffix(2) == ["zsh", "bash"])
      #expect(created == ["bash"])
    }

    @Test func terminalSettingsControlsAndPaletteEditor() async throws {
      let runtime = try GhosttyRuntime.shared()
      let prevApp = runtime.appearance
      let keys = [
        TerminalPreferences.presetKey, TerminalPreferences.customConfigKey, TerminalThemeMode.key,
        TerminalPreferences.fontSizeKey, TerminalPreferences.fontFamilyKey,
        TerminalPreferences.scrollbackKey, TerminalPreferences.optionAsAltKey,
        TerminalPreferences.cursorBlinkKey, TerminalPreferences.smoothScrollingKey,
        TerminalClipboardPolicy.key,
      ]
      let prevVals = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
      defer {
        try? runtime.update(appearance: prevApp)
        for (key, val) in prevVals { UserDefaults.standard.set(val, forKey: key) }
      }
      SystemSideEffects.install()
      let screen = offscreen(TerminalSettingsView(), 600, 760, settle: nil)
      defer { screen.close() }
      await screen.settleTasks()
      func pick(_ title: String, _ suffix: String) throws {
        try screen.choose(title, in: try screen.settingsMenu(suffix))
        screen.settle()
      }
      try pick("24 pt", "font-size-choices")
      let sized24 = runtime.appearance.fontSize == 24
      let titles = try screen.settingsMenu("font-family").items.map(\.title).filter { !$0.isEmpty }
      try pick(try #require(titles.first { !$0.hasPrefix("System") }), "font-family")
      let setFont = runtime.appearance.fontFamily != nil
      try pick(try #require(titles.first { $0.hasPrefix("System") }), "font-family")
      let clearedFont = runtime.appearance.fontFamily == nil
      let scrollback = try #require(
        TerminalScrollback.allCases.first { $0 != runtime.appearance.scrollback })
      try pick(scrollback.label, "scrollback")
      let switches = screen.allViews.compactMap { $0 as? NSSwitch }.map {
        $0.convert($0.bounds, to: screen.host)
      }.sorted { $0.midY < $1.midY }
      let prevAlt = runtime.appearance.optionAsAlt
      try screen.click(CGPoint(x: switches[0].midX, y: switches[0].midY))
      screen.settle()
      try pick(TerminalClipboardPolicy.block.title, "clipboard")
      try pick(TerminalPreset.ghostty.label, "preset")
      #expect(sized24 && setFont && clearedFont && runtime.appearance.scrollback == scrollback)
      #expect(runtime.appearance.optionAsAlt != prevAlt && runtime.appearance.preset == .ghostty)
      #expect(TerminalClipboardPolicy.current() == .block)
      let wells = screen.allViews.compactMap { $0 as? NSColorWell }
      let editor = try screen.firstView(TerminalConfigEditor.self)
      let apply = try screen.button("Apply")
      func submit(_ draft: String) {
        editor.draft = draft
        apply.performClick(nil)
        screen.settle()
      }
      let before = runtime.appearance
      editor.draft = "unknown-terminal-setting = 3"
      let wellsDisabled = wells.allSatisfy { !$0.isEnabled }
      submit(editor.draft)
      let rejectedBad = runtime.appearance == before && editor.isDirty
      submit("cursor-style = bar\npalette = 1=#223344")
      let appliedCustom = runtime.appearance.colorHex(.ansi(1)) == "#223344" && !editor.isDirty
      let red = try #require(wells.first { $0.accessibilityLabel() == "Red" })
      red.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
      let sentRed = red.sendAction(red.action, to: red.target)
      screen.settle()
      let gotRed = runtime.appearance.colorHex(.ansi(1)) == "#ff0000"
      try screen.button("Reset colors").performClick(nil)
      screen.settle()
      #expect(wellsDisabled && rejectedBad && appliedCustom && sentRed && gotRed)
      #expect(editor.draft == "cursor-style = bar")
    }

    @Test func attachedOverlaysPaneMoveEditMenuAndFindBar() async throws {
      let surface = try NeverShownSurface()
      let ctl = surface.controller
      #expect(await surface.ready())
      let screen = offscreen(SessionTerminalView(controller: ctl), settle: 0.2)
      defer { screen.close() }
      surface.connection.simulateExit()
      let ended = try await screen.waitUntil(idleRecheck: .milliseconds(50)) {
        try screen.shows("Terminal ended")
      }
      #expect(ended)
      try screen.click(try screen.button("Reattach"))
      #expect(await wait { ctl.state == .attached(readOnly: false) })
      await screen.settleTasks()
      #expect(try !screen.shows("Terminal ended"))
      let roConn = EchoTerminalConnection(prompt: "$ ", banner: "ready", readOnly: true)
      let roSurf = try NeverShownSurface(connection: roConn)
      #expect(await roSurf.ready())
      let roWin = offscreen(SessionTerminalView(controller: roSurf.controller), settle: 0.2)
      defer { roWin.close() }
      roSurf.controller.report("something broke")
      await roWin.settleTasks()
      #expect(try roWin.shows("something broke"))
      let hasRO = try await roWin.waitUntil(idleRecheck: .milliseconds(50)) {
        try roWin.shows("Read-only")
      }
      let dismiss = try #require(roWin.controlFrames.first)
      try roWin.click(CGPoint(x: dismiss.midX, y: dismiss.midY))
      await roWin.settleTasks()
      #expect(hasRO && roSurf.controller.lastError == nil)
      var dest = ""
      func opener(_ name: String) -> TerminalLinkOpener {
        TerminalLinkOpener { _ in
          dest = name
          return true
        }
      }
      let firstWin = offscreen(
        SessionTerminalView(controller: ctl, opener: opener("first")), 480, 180)
      let secWin = offscreen(
        SessionTerminalView(controller: ctl, opener: opener("second")), 360, 220)
      defer { secWin.close() }
      let current = try secWin.firstView(MacTerminalPage.self)
      firstWin.close()
      secWin.settle()
      let opened = await ctl.linkHandler?.open?(try #require(URL(string: "https://example.com")))
      #expect(unsafe surface.view.superview === current && opened == true && dest == "second")
      ctl.feed(utf8("needle one\r\nneedle two\r\nneedle three\r\n"))
      #expect(await wait { ctl.visibleText().contains("needle three") })
      ctl.startSearch()
      await secWin.settleTasks()
      try secWin.type("needle")
      #expect(await wait { ctl.search?.total == 3 })
      secWin.settle()
      #expect(try secWin.shows("3 matches"))
      let field = try secWin.firstView(NSTextField.self) {
        $0.accessibilityLabel() == "Find in terminal"
      }
      let editor = try #require(field.currentEditor() as? NSTextView)
      let sel = NSRange(location: 1, length: 3)
      editor.setSelectedRange(sel)
      let nextBtn = try secWin.firstView(NSButton.self) { $0.accessibilityLabel() == "Next match" }
      try secWin.click(nextBtn)
      #expect(await wait { ctl.search?.selected != nil })
      ctl.search = TerminalSearch(needle: "needle", total: 5, selected: 2)
      await secWin.settleTasks()
      let keptSel = field.currentEditor() === editor && editor.selectedRange() == sel
      try secWin.press(keyCode: 53, characters: "\u{1b}")
      await secWin.settleTasks()
      let ctlWin = unsafe ctl.view.window
      let win = try #require(ctlWin)
      #expect(keptSel && ctl.search == nil && win.firstResponder === ctl.view)
    }

    @Test func statusOverlaysAndReconnectGrace() async throws {
      #expect(TerminalStatusCard.shellIsGone("attach failed: runner attach factory failed"))
      #expect(!TerminalStatusCard.shellIsGone("attach failed: busy"))
      var retries = 0
      func overlay(_ state: TerminalConnectionState, wasAttached: Bool = false) -> OffscreenWindow<
        NSView
      > {
        SystemSideEffects.install()
        let view = MacTerminalStatusView(frame: .zero)
        view.show(state, wasAttached: wasAttached) { retries += 1 }
        return offscreen(view, 500, 320)
      }
      let gone = overlay(.failed(.init(message: "runner attach factory failed: no process")))
      defer { gone.close() }
      #expect(try gone.shows("This terminal isn't running"))
      try gone.click(try gone.firstView(NSButton.self))
      let signIn = overlay(.failed(.init(message: "401", requiresSignIn: true)))
      defer { signIn.close() }
      #expect(try signIn.shows("Sign in again"))
      let visBtns = signIn.allViews.compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor
      }
      let recon = TerminalConnectionState.reconnecting(
        failures: 2, retryInMilliseconds: 1_500, reason: "lost")
      let cold = overlay(recon)
      defer { cold.close() }
      #expect(try cold.shows("Reconnecting to the host…"))
      let host = offscreen(NSView(frame: .zero), 420, 240, settle: nil)
      defer { host.close() }
      let waiting = MacTerminalStatusView(frame: host.host.bounds)
      host.host.addSubview(waiting)
      waiting.show(recon, wasAttached: true) {}
      let emptyAtStart = waiting.subviews.isEmpty
      let showed = await wait(timeout: .milliseconds(2_800)) { !waiting.subviews.isEmpty }
      #expect(retries == 1 && visBtns.isEmpty && emptyAtStart && showed)
    }
  }
#endif

#if os(iOS)
  import Foundation
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentTerminalUI

  @Suite(.serialized) struct MobileTerminalTests {
    @Test func hardwareKeysTouchGesturesAccessoryBarAndIME() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())
      let (ctl, view) = (surface.controller, surface.view)
      let ctrlC = ScriptedKey("c", .keyboardC, .control)
      view.pressesBegan(ctrlC.pressed, with: nil)
      let gotCtrlC = await surface.receives("\u{3}")
      let heldC = view.heldKeys[.keyboardC] == 0x08
      view.pressesEnded(ctrlC.pressed, with: nil)
      let clearedHeld = view.heldKeys.isEmpty
      surface.sendKey("\u{F700}", .keyboardUpArrow)
      surface.sendKey("", .keyboardEscape)
      let gotSeq = await surface.receives("\u{3}\u{1b}[A\u{1b}")
      surface.sendKey("a", .keyboardA, .alternate)
      let gotAltA = await wait { surface.connection.received.last == 0x61 }
      view.pressesCancelled(ctrlC.pressed, with: nil)
      view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      ctl.selectAll()
      let selected = await wait { ctl.hasSelection }
      view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      #expect(gotCtrlC && heldC && clearedHeld && gotSeq && gotAltA)
      #expect(view.isFirstResponder && selected && !ctl.hasSelection)
      surface.connection.emit(utf8("\u{1b}[?1000h\u{1b}[?1006h"))
      try await Task.sleep(for: .milliseconds(120))
      view.tapped(ScriptedTap(at: CGPoint(x: 4, y: 4)))
      #expect(await wait { surface.sent.hasSuffix("\u{1b}[<0;1;1M\u{1b}[<0;1;1m") })
      let pan = ScriptedPan()
      func doPan(_ phase: UIGestureRecognizer.State, movedY: CGFloat = 0, speedY: CGFloat = 0) {
        (pan.phase, pan.moved) = (phase, CGPoint(x: 0, y: movedY))
        pan.speed = CGPoint(x: 0, y: speedY)
        view.panned(pan)
      }
      doPan(.began)
      doPan(.changed, movedY: 90)
      let panned = await wait { surface.sent.contains("\u{1b}[<64;") }
      doPan(.ended, speedY: 900)
      let hasMom = view.momentum != nil
      doPan(.began)
      let press = ScriptedLongPress()
      for (phase, pos): (UIGestureRecognizer.State, CGPoint) in [
        (.began, CGPoint(x: 4, y: 8)), (.changed, CGPoint(x: 200, y: 8)),
      ] {
        (press.phase, press.point) = (phase, pos)
        view.longPressed(press)
      }
      let longSel = await wait { ctl.hasSelection }
      press.phase = .ended
      view.longPressed(press)
      #expect(panned && hasMom && view.momentum == nil && longSel)
      #expect(surface.editMenu.presentedAt == [CGPoint(x: 200, y: 8)])
      #expect(view.canPerformAction(#selector(UIResponder.copy(_:)), withSender: nil))
      let soft = try TouchSurface()
      let sView = soft.view
      defer { soft.close() }
      #expect(await soft.ready())
      sView.insertText("ls\n")
      sView.deleteBackward()
      #expect(await soft.receives("ls\r\u{7f}"))
      let control = try #require(soft.accessory("Control"))
      let ctrlOn = control.accessibilityValue == "Off" && soft.press("Control")
      let ctrlVal = control.accessibilityValue == "On"
      sView.insertText("c")
      let sentCtrlC = await soft.receives("ls\r\u{7f}\u{3}")
      let ctrlOff =
        control.accessibilityValue == "Off" && soft.press("Option") && soft.press("Left")
      let sentOpt = await wait { soft.sent.count > 4 }
      let escTab = soft.press("Escape") && soft.press("Tab")
      let gotEscTab = await wait { soft.sent.hasSuffix("\u{1b}\t") }
      let hidKbd =
        sView.becomeFirstResponder() && soft.press("Hide keyboard") && !sView.isFirstResponder
      sView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
      let marked = sView.markedText == "にほ" && sView.text(in: TerminalTextRange(0, 1)) == "に"
      soft.sendKey("c", .keyboardC, .control)
      let ignoredKey = sView.heldKeys.isEmpty
      sView.unmarkText()
      let committed = await wait { soft.sent.hasSuffix("にほ") }
      #expect(ctrlOn && ctrlVal && sentCtrlC && ctrlOff && sentOpt && escTab && gotEscTab && hidKbd)
      #expect(marked && ignoredKey && sView.markedText.isEmpty && sView.markedTextRange == nil)
      #expect(committed)
    }
  }
#endif
