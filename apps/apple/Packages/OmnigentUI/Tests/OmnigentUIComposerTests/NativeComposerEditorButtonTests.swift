import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  @testable import OmnigentUITestSupport
#endif

@Suite("Native composer editor controls")
@MainActor
struct NativeComposerEditorButtonTests {
  @Test("A retained editor control uses the current action, label and enabled state")
  func updatesNativeButton() {
    let button = ComposerEditorButtonView(frame: .zero)
    var environment = EnvironmentValues()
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

  #if os(macOS)
    @Test("Expanding by mouse and collapsing by shortcut preserve marked text and focus")
    func expansionDuringComposition() throws {
      let model = ComposerScreenModel(draft: "draft", state: ComposerViewState())
      let log = ComposerActionLog()
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: log.actions, layout: .touch)
          .environment(\.usesAppKitComposer, true))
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
      #expect(MainLoop.settle(until: { expand.accessibilityLabel() == "Collapse Editor" }))
      #expect(
        try screen.pressShortcut(keyCode: 14, characters: "e", modifiers: [.command, .shift]))
      #expect(MainLoop.settle(until: { expand.accessibilityLabel() == "Expand Editor" }))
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
        HStack {
          ComposerEditorButtons(
            dictate: { presses += 1 }, isEditable: true, showsExpand: true,
            isExpanded: Binding(get: { expanded }, set: { expanded = $0 }))
        }, width: 820, horizontalSizeClass: .regular)
      defer { screen.close() }
      try await screen.activate("composer-mic")
      try await screen.activate("composer-expand")
      #expect(presses == 1)
      #expect(expanded)
    }
  #endif
}
