import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  @testable import OmnigentUITestSupport
#else
  import UIKit
#endif

@Suite("Native composer editor controls")
@MainActor
struct NativeComposerEditorButtonTests {
  @Test("A retained editor control uses the current action, label and enabled state")
  func updatesNativeButton() {
    #if os(macOS)
      _ = NSApplication.shared
    #endif
    let button = ComposerEditorButtonView(frame: .zero)
    var environment = NativeViewContext()
    var events: [String] = []
    func configure(_ command: ComposerEditorCommand, _ event: String) {
      button.update(
        NativeComposerEditorButton(command: command) { events.append(event) },
        environment: environment)
    }
    func activate() {
      #if os(macOS)
        _ = button.accessibilityPerformPress()
      #else
        button.sendActions(for: .primaryActionTriggered)
      #endif
    }
    configure(.dictate(listening: false), "previous")
    configure(.dictate(listening: false), "listen")
    activate()
    configure(.dictate(listening: true), "stop")
    #if os(macOS)
      #expect(button.accessibilityLabel() == "Stop Dictation")
    #else
      #expect(button.accessibilityLabel == "Stop Dictation")
    #endif
    activate()
    environment.isEnabled = false
    configure(.dictate(listening: false), "disabled")
    activate()
    #expect(events == ["listen", "stop"])
    #expect(button.intrinsicContentSize.width >= Theme.Control.target)
  }

  @Test("The primary row mirrors its controls and reuses the microphone in both positions")
  func actionOrder() throws {
    let view = ComposerActionGroupView(frame: .zero)
    var group = ComposerActionGroup(
      stop: nil, send: .init(kind: .submit(.send), title: "Send", help: "Send"),
      caption: nil, perform: { _ in }, interrupt: nil,
      editor: .init(dictate: .init(command: .dictate(listening: false)) {}))
    var environment = NativeViewContext()
    func place() {
      view.update(group, environment: environment)
      view.frame.size = view.size(fitting: nil)
      #if os(macOS)
        view.layoutSubtreeIfNeeded()
      #else
        view.setNeedsLayout()
        view.layoutIfNeeded()
      #endif
    }
    place()
    let microphone = try #require(
      view.subviews.compactMap { $0 as? ComposerEditorButtonView }.first { !$0.isHidden })
    let send = try #require(
      view.subviews.compactMap { $0 as? ComposerActionButton }.first { !$0.isHidden })
    #expect(send.frame.maxX <= microphone.frame.minX)
    group.editor?.beforeSend = true
    place()
    #expect(microphone.frame.maxX <= send.frame.minX)
    environment.isRightToLeft = true
    place()
    #expect(send.frame.maxX <= microphone.frame.minX)
    group.editor?.dictateEnabled = false
    place()
    #expect(!microphone.isEnabled)
    #expect(send.isEnabled)
  }

  #if os(macOS)
    @Test("The compact editor keeps the expand shortcut without drawing over Send")
    func shortcutOnlyButton() {
      let button = ComposerEditorButtonView(frame: .zero)
      let command = ComposerEditorCommand.expand(expanded: false)
      button.update(.init(command: command, shortcutOnly: true) {}, environment: .init())
      #expect(button.intrinsicContentSize == .zero)
      #expect(button.image == nil)
      #expect(!button.keyEquivalent.isEmpty)
      button.update(.init(command: command) {}, environment: .init())
      #expect(button.image != nil)
      #expect(button.intrinsicContentSize.width > 0)
    }

    @Test("Expanding by mouse and collapsing by shortcut preserve marked text and focus")
    func expansionDuringComposition() async throws {
      let model = ComposerScreenModel(draft: "draft", state: ComposerViewState())
      let log = ComposerActionLog()
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: log.actions, layout: .touch))
      defer { screen.close() }
      screen.focusEditor()
      let editor = try #require(screen.textView)
      let expand = try #require(
        screen.allViews.compactMap { $0 as? ComposerEditorButtonView }.first {
          $0.accessibilityIdentifier() == "composer-expand" && !$0.isHiddenOrHasHiddenAncestor
        })
      editor.setMarkedText(
        "文", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      let caret = editor.selectedRange()
      try screen.click(expand)
      #expect(await screen.waitUntil { expand.accessibilityLabel() == "Collapse Editor" })
      #expect(
        try screen.pressShortcut(keyCode: 14, characters: "e", modifiers: [.command, .shift]))
      #expect(await screen.waitUntil { expand.accessibilityLabel() == "Expand Editor" })
      #expect(screen.window.firstResponder === editor)
      #expect(editor.hasMarkedText())
      #expect(editor.selectedRange() == caret)
      #expect(log.events.isEmpty)
    }
  #else
    @Test("VoiceOver activates the mounted microphone and Expand controls on iPad")
    func touchControls() async throws {
      var presses = 0
      var expanded = false
      let screen = try InProcessWindow(
        view: ComposerActionGroup(
          stop: nil, send: nil, caption: nil, perform: { _ in }, interrupt: nil,
          editor: .init(
            dictate: .init(command: .dictate(listening: false)) { presses += 1 },
            expand: .init(command: .expand(expanded: false)) { expanded.toggle() },
            beforeSend: true)
        ).makeView(in: .init()),
        width: 820, horizontalSizeClass: .regular)
      defer { screen.close() }
      try await screen.activate("composer-mic")
      try await screen.activate("composer-expand")
      #expect(presses == 1)
      #expect(expanded)
    }
  #endif
}
