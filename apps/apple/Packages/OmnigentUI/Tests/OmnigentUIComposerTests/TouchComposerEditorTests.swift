#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension ComposerTouchTests {
    @MainActor
    @Observable
    fileprivate final class Draft {
      var value = "a🙂c"
      var calls: [String] = []
    }

    @MainActor
    private func editor(_ model: Draft, width: Int) throws -> (
      UIWindow, TouchComposerTextEditor.Input
    ) {
      @Bindable var draft = model
      var state = ComposerSamples.idle
      state.slashCommands = [SlashCommand(name: "compact")]
      state.mentions = ["🙂.swift"]
      state.isRunning = true
      state.canSteer = true
      state.submitWithCommandReturn = true
      state.queue = [QueuedMessage(id: "first", text: "queued")]
      var extras = ComposerExtraActions(queueDraft: { model.calls.append("queue") })
      extras.history = ComposerHistoryActions(prompts: { ["first prompt"] })
      let actions = ComposerActions(
        send: { model.calls.append("send") }, interrupt: { model.calls.append("stop") },
        extras: extras)
      let root = ComposerView(draft: $draft.value, state: state, actions: actions)
        .environment(\.composerLayoutStyle, .touch)
        .environment(\.layoutWidth, width < 600 ? .compact : .regular)
        .environment(\.dynamicTypeSize, width < 600 ? .large : .accessibility1)
      let host = UIHostingController(rootView: root)
      let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: 850)
      let window: UIWindow
      if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
      {
        window = UIWindow(windowScene: scene)
        window.frame = bounds
      } else {
        let type: UIView.Type = UIWindow.self
        window = try #require(type.init(frame: bounds) as? UIWindow)
      }
      window.rootViewController = host
      window.makeKeyAndVisible()
      host.view.layoutIfNeeded()
      guard let input: TouchComposerTextEditor.Input = control(in: window) else {
        window.isHidden = true
        throw EditorMissing()
      }
      return (window, input)
    }

    @MainActor
    private func control<Control: UIView>(in root: UIView, id: String? = nil) -> Control? {
      var pending = [root]
      while let view = pending.popLast() {
        if let match = view as? Control, id == nil || match.accessibilityIdentifier == id {
          return match
        }
        pending.append(contentsOf: view.subviews)
      }
      return nil
    }

    private struct EditorMissing: Error {}

    @Test(
      "Touch submits the primary Queue action and exposes Send now to the menu and VoiceOver",
      arguments: [390, 820])
    @MainActor
    func nativeTouchSubmit(width: Int) throws {
      let model = Draft()
      let (window, input) = try editor(model, width: width)
      defer { window.isHidden = true }
      let send: ComposerActionButton = try #require(control(in: window, id: "composer-send"))
      let stop: ComposerActionButton = try #require(control(in: window, id: "composer-stop"))
      #expect(stop.bounds.width >= 44 && stop.bounds.height >= 44)
      #expect(send.bounds.width >= 44 && send.bounds.height >= 44)
      input.becomeFirstResponder()
      input.selectedRange = NSRange(location: 1, length: 2)
      #expect(send.accessibilityLabel == "Queue after this turn")
      #expect(send.menu?.children.first?.title == ComposerSendIntent.steer.label)
      #expect(!send.showsMenuAsPrimaryAction)
      send.sendActions(for: .primaryActionTriggered)
      let other = try #require(send.accessibilityCustomActions?.first)
      #expect(other.name == ComposerSendIntent.steer.label)
      #expect(other.actionHandler?(other) == true)
      stop.sendActions(for: .primaryActionTriggered)
      #expect(model.calls == ["queue", "send", "stop"])
      #expect(input.isFirstResponder)
      #expect(input.selectedRange == NSRange(location: 1, length: 2))
    }

    @Test(
      "iPhone and iPad edit selected text, preserve text undo, and distinguish software Return from keyboard submit",
      arguments: [390, 820])
    @MainActor
    func nativeTouchEditing(width: Int) throws {
      let model = Draft()
      let (window, input) = try editor(model, width: width)
      defer { window.isHidden = true }
      #expect(input.accessibilityIdentifier == "composer-input")
      #expect(!input.allowsEditingTextAttributes)
      if width >= 600 { #expect(try #require(input.font).pointSize > Theme.Typography.proseSize) }
      input.becomeFirstResponder()
      input.selectedRange = NSRange(location: 1, length: 2)
      input.insertText("β")
      #expect(model.value == "aβc")
      #expect(input.selectedRange == NSRange(location: 2, length: 0))
      #expect(input.undoManager?.canUndo == true)
      input.undoManager?.undo()
      #expect(model.value == "a🙂c")
      input.selectedRange = NSRange(location: input.textStorage.length, length: 0)
      input.insertText("\n")
      #expect(model.value == "a🙂c\n")
      #expect(model.calls.isEmpty)
      #expect(input.handle(.keyboardReturnOrEnter, flags: [.command]))
      #expect(input.handle(.keyboardReturnOrEnter, flags: [.alternate, .command]))
      #expect(model.calls == ["queue", "send"])
    }

    @Test("Toolbar completions and prompt history use the native editor's caret")
    @MainActor
    func nativeTouchCompletionsAndHistory() throws {
      let model = Draft()
      model.value = "/com"
      let (window, input) = try editor(model, width: 820)
      defer { window.isHidden = true }
      input.becomeFirstResponder()
      #expect(input.handle(.keyboardTab, flags: []))
      #expect(model.value == "/compact ")
      model.value = "read @🙂.swift now"
      input.owner?.update(input, enabled: true)
      let range = try #require(model.value.range(of: "@🙂.swift"))
      let token = NSRange(range, in: model.value)
      let fill = unsafe input.textStorage.attribute(
        .backgroundColor, at: token.location, effectiveRange: nil)
      #expect(fill is UIColor)
      input.selectedRange = NSRange(location: 3, length: 0)
      #expect(!input.handle(.keyboardUpArrow, flags: []))
      model.value = ""
      input.owner?.update(input, enabled: true)
      #expect(input.handle(.keyboardUpArrow, flags: []))
      #expect(model.value == "first prompt")
    }

    @Test("Marked text survives a refresh and owns Return until the IME commits")
    @MainActor
    func markedTouchEditing() throws {
      let model = Draft()
      let (window, input) = try editor(model, width: 390)
      defer { window.isHidden = true }
      input.becomeFirstResponder()
      input.selectedRange = NSRange(location: input.textStorage.length, length: 0)
      input.setMarkedText("仮", selectedRange: NSRange(location: 1, length: 0))
      #expect(input.composing)
      #expect(model.value == "a🙂c")
      input.owner?.update(input, enabled: true)
      #expect(input.composing)
      #expect(!input.handle(.keyboardReturnOrEnter, flags: .command))
      input.unmarkText()
      #expect(!input.composing)
      #expect(model.value == "a🙂c仮")
      model.value = "recalled"
      input.owner?.update(input, enabled: false)
      #expect(input.text == "recalled")
      #expect(input.selectedRange == NSRange(location: 8, length: 0))
      #expect(input.undoManager?.canUndo == false)
      #expect(!input.isEditable)
      #expect(!input.handle(.keyboardReturnOrEnter, flags: .command))
    }
  }
#endif
