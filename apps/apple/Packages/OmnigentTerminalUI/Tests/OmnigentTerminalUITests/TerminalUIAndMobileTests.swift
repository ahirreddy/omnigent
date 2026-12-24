#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  @MainActor
  private final class ListActions {
    var created: [String] = []
    var closed: [String] = []
    var selection: String?
  }

  extension OffscreenWindow {
    fileprivate var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }.map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }.map { CGPoint(x: $0.midX, y: $0.midY) }
    }
    fileprivate func button(_ title: String) throws -> NSButton {
      try #require(allViews.compactMap { $0 as? NSButton }.first { $0.title == title })
    }
    fileprivate func settingsMenu(_ suffix: String) throws -> NSMenu {
      let pop = allViews.compactMap { $0 as? NSPopUpButton }.first {
        $0.accessibilityIdentifier() == "settings.terminal-" + suffix
      }
      return try #require(pop?.menu)
    }
  }

  @Suite("Terminal list, settings, overlays, and find bar", .serialized)
  struct TerminalMacUITests {
    private func listScreen(
      items: [TerminalListItem], canEdit: Bool = true, error: String? = nil,
      actions: ListActions = ListActions()
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let sel = NativeValue(get: { actions.selection }, set: { actions.selection = $0 })
      let view = TerminalListView(
        items: items, shellChoices: ["zsh", "bash"], canEdit: canEdit, errorMessage: error,
        selection: sel, onCreate: { actions.created.append($0) },
        onClose: { actions.closed.append($0) })
      let screen = OffscreenWindow(view, width: 500, height: 400)
      screen.settle()
      return screen
    }

    @Test func terminalListAndNewMenu() throws {
      let shell = TerminalListItem(
        id: "terminal_zsh", title: "zsh · one", status: .active, isAgentTerminal: false)
      let agent = TerminalListItem(
        id: "terminal_agent", title: "agent · two", status: .idle, isAgentTerminal: true)
      let empty = listScreen(items: [], error: "could not load")
      defer { empty.close() }
      let hasEmpty = try empty.shows("No terminals yet.")
      let hasErr = try empty.shows("could not load")
      #expect(hasEmpty && hasErr)
      let actions = ListActions()
      let screen = listScreen(items: [shell, agent], actions: actions)
      defer {
        screen.close()
        SystemSideEffects.answer()
      }
      let hasShell = try screen.shows("zsh · one")
      let hasAgent = try screen.shows("agent · two")
      let shellMenu = try #require(try screen.contextMenu(at: screen.rowPoints[0]))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      #expect(hasShell && hasAgent && actions.closed.isEmpty)
      SystemSideEffects.answer()
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      let agentMenu = try screen.contextMenu(at: screen.rowPoints[1])
      let agentClose = agentMenu?.items.contains { $0.title == "Close Terminal" } == true
      #expect(actions.closed == ["terminal_zsh"] && !agentClose)
      let readOnly = listScreen(items: [shell], canEdit: false)
      defer { readOnly.close() }
      let roMenu = try readOnly.contextMenu(at: readOnly.rowPoints[0])
      #expect(roMenu?.items.contains { $0.title == "Close Terminal" } != true)
      var created: [String] = []
      let newMenu = NewTerminalMenu(shellChoices: ["zsh", "bash"]) { created.append($0) }
      let newWin = OffscreenWindow(newMenu, width: 200, height: 60)
      defer { newWin.close() }
      newWin.settle()
      let menu = try #require(newWin.allViews.compactMap { $0 as? NSPopUpButton }.first?.menu)
      try newWin.choose("bash", in: menu)
      let titles = menu.items.map(\.title).filter { !$0.isEmpty }
      #expect(titles.suffix(2) == ["zsh", "bash"] && created == ["bash"])
    }

    @Test func terminalSettingsControlsAndPaletteEditor() async throws {
      let runtime = try GhosttyRuntime.shared()
      let prevApp = runtime.appearance
      let keys = [
        TerminalPreferences.presetKey, TerminalPreferences.customConfigKey, TerminalThemeMode.key,
        TerminalPreferences.fontSizeKey, TerminalPreferences.fontFamilyKey,
        TerminalPreferences.scrollbackKey, TerminalPreferences.optionAsAltKey,
        TerminalPreferences.cursorBlinkKey, TerminalClipboardPolicy.key,
      ]
      let prevVals = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
      defer {
        try? runtime.update(appearance: prevApp)
        for (key, val) in prevVals { UserDefaults.standard.set(val, forKey: key) }
      }
      SystemSideEffects.install()
      let screen = OffscreenWindow(TerminalSettingsView(), width: 600, height: 760)
      defer { screen.close() }
      await screen.settleTasks()
      func pick(_ title: String, _ suffix: String) throws {
        try screen.choose(title, in: try screen.settingsMenu(suffix))
        screen.settle()
      }
      try pick("24 pt", "font-size-choices")
      #expect(runtime.appearance.fontSize == 24)
      let titles = try screen.settingsMenu("font-family").items.map(\.title).filter { !$0.isEmpty }
      try pick(try #require(titles.first { !$0.hasPrefix("System") }), "font-family")
      #expect(runtime.appearance.fontFamily != nil)
      try pick(try #require(titles.first { $0.hasPrefix("System") }), "font-family")
      #expect(runtime.appearance.fontFamily == nil)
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
      #expect(
        runtime.appearance.scrollback == scrollback && runtime.appearance.optionAsAlt != prevAlt)
      #expect(TerminalClipboardPolicy.current() == .block && runtime.appearance.preset == .ghostty)
      let wells = screen.allViews.compactMap { $0 as? NSColorWell }
      let editor = try #require(screen.allViews.compactMap { $0 as? TerminalConfigEditor }.first)
      let apply = try screen.button("Apply")
      func submit(_ draft: String) {
        editor.draft = draft
        apply.performClick(nil)
        screen.settle()
      }
      let before = runtime.appearance
      editor.draft = "unknown-terminal-setting = 3"
      #expect(wells.allSatisfy { !$0.isEnabled })
      submit(editor.draft)
      #expect(runtime.appearance == before && editor.isDirty)
      submit("cursor-style = bar\npalette = 1=#223344")
      #expect(runtime.appearance.colorHex(.ansi(1)) == "#223344" && !editor.isDirty)
      let red = try #require(wells.first { $0.accessibilityLabel() == "Red" })
      red.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
      #expect(red.sendAction(red.action, to: red.target))
      screen.settle()
      #expect(runtime.appearance.colorHex(.ansi(1)) == "#ff0000")
      try screen.button("Reset colors").performClick(nil)
      screen.settle()
      #expect(editor.draft == "cursor-style = bar")
    }

    @Test func attachedOverlaysPaneMoveEditMenuAndFindBar() async throws {
      let surface = try NeverShownSurface()
      let ctl = surface.controller
      #expect(await surface.ready())
      let screen = OffscreenWindow(SessionTerminalView(controller: ctl), width: 600, height: 400)
      defer { screen.close() }
      screen.settle(0.2)
      surface.connection.simulateExit()
      let ended = try await screen.waitUntil(idleRecheck: .milliseconds(50)) {
        try screen.shows("Terminal ended")
      }
      #expect(ended)
      try screen.click(try screen.button("Reattach"))
      #expect(await wait { ctl.state == .attached(readOnly: false) })
      await screen.settleTasks()
      let stillEnded = try screen.shows("Terminal ended")
      #expect(!stillEnded)
      let roSurf = try NeverShownSurface(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready", readOnly: true))
      #expect(await roSurf.ready())
      let roWin = OffscreenWindow(
        SessionTerminalView(controller: roSurf.controller), width: 600, height: 400)
      defer { roWin.close() }
      roWin.settle(0.2)
      roSurf.controller.report("something broke")
      await roWin.settleTasks()
      let hasErr = try roWin.shows("something broke")
      let hasRO = try await roWin.waitUntil(idleRecheck: .milliseconds(50)) {
        try roWin.shows("Read-only")
      }
      #expect(hasErr && hasRO)
      let dismiss = try #require(roWin.controlFrames.first)
      try roWin.click(CGPoint(x: dismiss.midX, y: dismiss.midY))
      await roWin.settleTasks()
      #expect(roSurf.controller.lastError == nil)
      var dest = ""
      func opener(_ name: String) -> TerminalLinkOpener {
        TerminalLinkOpener { _ in
          dest = name
          return true
        }
      }
      let firstWin = OffscreenWindow(
        SessionTerminalView(controller: ctl, opener: opener("first")), width: 480, height: 180)
      firstWin.settle()
      let secWin = OffscreenWindow(
        SessionTerminalView(controller: ctl, opener: opener("second")), width: 360, height: 220)
      defer { secWin.close() }
      secWin.settle()
      let current = try #require(secWin.allViews.compactMap { $0 as? MacTerminalPage }.first)
      firstWin.close()
      secWin.settle()
      let link = try #require(URL(string: "https://example.com"))
      let opened = await ctl.linkHandler?.open?(link)
      let parent = unsafe surface.view.superview
      #expect(parent === current && opened == true && dest == "second")
      ctl.feed(Array("needle one\r\nneedle two\r\nneedle three\r\n".utf8))
      #expect(await wait { ctl.visibleText().contains("needle three") })
      ctl.startSearch()
      await secWin.settleTasks()
      try secWin.type("needle")
      #expect(await wait { ctl.search?.total == 3 })
      secWin.settle()
      let showsThree = try secWin.shows("3 matches")
      let field = try #require(
        secWin.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityLabel() == "Find in terminal"
        })
      let editor = try #require(field.currentEditor() as? NSTextView)
      let sel = NSRange(location: 1, length: 3)
      editor.setSelectedRange(sel)
      let nextBtn = try #require(
        secWin.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Next match"
        })
      try secWin.click(nextBtn)
      let selected = await wait { ctl.search?.selected != nil }
      #expect(showsThree && selected)
      ctl.search = TerminalSearch(needle: "needle", total: 5, selected: 2)
      await secWin.settleTasks()
      #expect(field.currentEditor() === editor && editor.selectedRange() == sel)
      try secWin.press(keyCode: 53, characters: "\u{1b}")
      await secWin.settleTasks()
      let ctlWin = unsafe ctl.view.window
      let win = try #require(ctlWin)
      #expect(ctl.search == nil && win.firstResponder === ctl.view)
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
        let win = OffscreenWindow(view, width: 500, height: 320)
        win.settle()
        return win
      }
      let gone = overlay(
        .failed(TerminalFailure(message: "runner attach factory failed: no process")))
      defer { gone.close() }
      let notRunning = try gone.shows("This terminal isn't running")
      try gone.click(try #require(gone.allViews.compactMap { $0 as? NSButton }.first))
      #expect(notRunning && retries == 1)
      let signIn = overlay(.failed(TerminalFailure(message: "401", requiresSignIn: true)))
      defer { signIn.close() }
      let signInShown = try signIn.shows("Sign in again")
      let visBtns = signIn.allViews.compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor
      }
      #expect(signInShown && visBtns.isEmpty)
      let recon = TerminalConnectionState.reconnecting(
        failures: 2, retryInMilliseconds: 1500, reason: "lost")
      let cold = overlay(recon)
      defer { cold.close() }
      let coldText = try cold.shows("Reconnecting to the host…")
      let host = OffscreenWindow(NSView(frame: .zero), width: 420, height: 240)
      defer { host.close() }
      let waiting = MacTerminalStatusView(frame: host.host.bounds)
      host.host.addSubview(waiting)
      waiting.show(recon, wasAttached: true) {}
      #expect(coldText && waiting.subviews.isEmpty)
      let showed = await wait(timeout: .milliseconds(2800)) { !waiting.subviews.isEmpty }
      #expect(showed)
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

  @Suite("Terminal on iOS: touch, hardware keys, accessory bar, and IME", .serialized)
  struct MobileTerminalTests {
    @Test func hardwareKeysTouchGesturesAccessoryBarAndIME() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())
      let (ctl, view) = (surface.controller, surface.view)
      let ctrlC = ScriptedKey("c", .keyboardC, .control)
      view.pressesBegan(ctrlC.pressed, with: nil)
      let gotCtrlC = await surface.receives("\u{3}")
      #expect(gotCtrlC && view.heldKeys[.keyboardC] == 0x08)
      view.pressesEnded(ctrlC.pressed, with: nil)
      #expect(view.heldKeys.isEmpty)
      view.pressesBegan(ScriptedKey("\u{F700}", .keyboardUpArrow).pressed, with: nil)
      view.pressesBegan(ScriptedKey("", .keyboardEscape).pressed, with: nil)
      #expect(await surface.receives("\u{3}\u{1b}[A\u{1b}"))
      view.pressesBegan(ScriptedKey("a", .keyboardA, .alternate).pressed, with: nil)
      #expect(await wait { surface.connection.received.last == 0x61 })
      view.pressesCancelled(ctrlC.pressed, with: nil)
      view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      ctl.selectAll()
      let selected = await wait { ctl.hasSelection }
      #expect(view.isFirstResponder && selected)
      view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      #expect(!ctl.hasSelection)
      surface.connection.emit(Array("\u{1b}[?1000h\u{1b}[?1006h".utf8))
      try await Task.sleep(for: .milliseconds(120))
      view.tapped(ScriptedTap(at: CGPoint(x: 4, y: 4)))
      #expect(await wait { surface.sent.hasSuffix("\u{1b}[<0;1;1M\u{1b}[<0;1;1m") })
      let pan = ScriptedPan()
      func doPan(_ phase: UIGestureRecognizer.State, movedY: CGFloat = 0, speedY: CGFloat = 0) {
        (pan.phase, pan.moved, pan.speed) = (
          phase, CGPoint(x: 0, y: movedY), CGPoint(x: 0, y: speedY)
        )
        view.panned(pan)
      }
      doPan(.began)
      doPan(.changed, movedY: 90)
      #expect(await wait { surface.sent.contains("\u{1b}[<64;") })
      doPan(.ended, speedY: 900)
      #expect(view.momentum != nil)
      doPan(.began)
      #expect(view.momentum == nil)
      let press = ScriptedLongPress()
      for (phase, pos): (UIGestureRecognizer.State, CGPoint) in [
        (.began, CGPoint(x: 4, y: 8)), (.changed, CGPoint(x: 200, y: 8)),
      ] {
        (press.phase, press.point) = (phase, pos)
        view.longPressed(press)
      }
      #expect(await wait { ctl.hasSelection })
      press.phase = .ended
      view.longPressed(press)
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
      #expect(
        control.accessibilityValue == "Off" && soft.press("Control")
          && control.accessibilityValue == "On")
      sView.insertText("c")
      let sentCtrlC = await soft.receives("ls\r\u{7f}\u{3}")
      #expect(sentCtrlC && control.accessibilityValue == "Off")
      #expect(soft.press("Option") && soft.press("Left"))
      #expect(await wait { soft.sent.count > 4 })
      #expect(soft.press("Escape") && soft.press("Tab"))
      #expect(await wait { soft.sent.hasSuffix("\u{1b}\t") })
      #expect(
        sView.becomeFirstResponder() && soft.press("Hide keyboard") && !sView.isFirstResponder)
      sView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
      #expect(sView.markedText == "にほ" && sView.text(in: TerminalTextRange(0, 1)) == "に")
      sView.pressesBegan(ScriptedKey("c", .keyboardC, .control).pressed, with: nil)
      #expect(sView.heldKeys.isEmpty)
      sView.unmarkText()
      #expect(sView.markedText.isEmpty && sView.markedTextRange == nil)
      #expect(await wait { soft.sent.hasSuffix("にほ") })
    }
  }
#endif
