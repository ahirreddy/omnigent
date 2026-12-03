#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension MacComposerEditorTests {
    enum Remount: CaseIterable {
      case sameDraft, differentOwner, differentText, anotherResponder, marked
    }

    @Test(
      "Only the same active window draft regains the insertion range", arguments: Remount.allCases)
    func restoredEditor(_ change: Remount) async throws {
      let draft = "Type 🙂 here"
      let model = ComposerScreenModel(draft: draft, state: ComposerSamples.idle)
      let focus = MacWorkspaceComposerFocus()
      func root(_ owner: AnyObject) -> AnyView {
        AnyView(
          pane(model, owner: owner)
            .restoresWorkspaceComposer(focus))
      }
      let screen = OffscreenWindow(root(model))
      defer { screen.close() }
      screen.focusEditor()
      let original = try #require(screen.textView as? MacComposerTextEditor.Input)
      let selection = NSRange(location: 5, length: 2)
      original.setSelectedRange(selection)
      if change == .marked {
        original.setMarkedText(
          "仮", selectedRange: NSRange(location: 1, length: 0), replacementRange: selection)
      }
      let other = NSTextView(frame: CGRect(x: 0, y: 0, width: 40, height: 20))
      screen.host.rootView = AnyView(Color.clear)
      await screen.settleTasks()
      if change == .differentText { model.draft += "!" }
      if change == .anotherResponder {
        screen.window.contentView?.addSubview(other)
        try #require(screen.window.makeFirstResponder(other))
      }
      screen.host.rootView = root(change == .differentOwner ? NSObject() : model)
      await screen.settleTasks()
      let replacement = try #require(
        screen.allViews.compactMap { $0 as? MacComposerTextEditor.Input }.first)
      #expect(replacement !== original)
      if change == .sameDraft {
        #expect(screen.window.firstResponder === replacement)
        #expect(replacement.selectedRange() == selection)
        try screen.type("X")
        #expect(model.draft == "Type X here")
      } else {
        #expect(replacement.selectedRange() != selection)
        if change == .anotherResponder { #expect(screen.window.firstResponder === other) }
      }
    }

    private func pane(_ model: ComposerScreenModel, owner: AnyObject) -> some View {
      ComposerScreen(model: model, actions: ComposerActionLog().actions)
        .environment(\.usesAppKitComposer, true)
        .workspaceComposerOwner(owner)
    }

    private func input(_ model: ComposerScreenModel, in screen: OffscreenWindow<AnyView>) throws
      -> MacComposerTextEditor.Input
    {
      try #require(
        screen.allViews.compactMap { $0 as? MacComposerTextEditor.Input }
          .first { $0.string == model.draft })
    }

    @Test("Both pane orders restore the focused draft", arguments: [false, true])
    func paneOrder(_ focusedLeading: Bool) async throws {
      let leading = ComposerScreenModel(draft: "First draft", state: ComposerSamples.idle)
      let trailing = ComposerScreenModel(draft: "Second draft", state: ComposerSamples.idle)
      let target = focusedLeading ? leading : trailing
      let focus = MacWorkspaceComposerFocus()
      func root() -> AnyView {
        AnyView(
          HStack {
            pane(leading, owner: leading)
            pane(trailing, owner: trailing)
          }.restoresWorkspaceComposer(focus))
      }
      let screen = OffscreenWindow(root(), width: 1600, height: 600)
      defer { screen.close() }
      let before = try input(target, in: screen)
      let range = NSRange(location: 1, length: 2)
      try #require(screen.window.makeFirstResponder(before))
      before.setSelectedRange(range)
      screen.host.rootView = AnyView(Color.clear)
      await screen.settleTasks()
      screen.host.rootView = root()
      await screen.settleTasks()
      let after = try input(target, in: screen)
      #expect(after !== before)
      #expect(screen.window.firstResponder === after)
      #expect(after.selectedRange() == range)
      let sibling = try input(focusedLeading ? trailing : leading, in: screen)
      #expect(sibling.selectedRange() != range)
    }

    @Test("A later visit cannot claim an earlier draft selection", arguments: [false, true])
    func laterVisit(_ visitsEmptyPage: Bool) async throws {
      let original = ComposerScreenModel(draft: "First draft", state: ComposerSamples.idle)
      let other = ComposerScreenModel(draft: "Other draft", state: ComposerSamples.idle)
      let focus = MacWorkspaceComposerFocus()
      func root(_ model: ComposerScreenModel?, tab: String?) -> AnyView {
        AnyView(
          Group {
            if let model {
              pane(model, owner: model).id(ObjectIdentifier(model))
            } else {
              Color.clear
            }
          }.restoresWorkspaceComposer(focus, selectedTab: { tab }))
      }
      let screen = OffscreenWindow(root(original, tab: "first"))
      defer { screen.close() }
      let before = try input(original, in: screen)
      let range = NSRange(location: 1, length: 2)
      try #require(screen.window.makeFirstResponder(before))
      before.setSelectedRange(range)
      screen.host.rootView = AnyView(Color.clear)
      await screen.settleTasks()
      screen.host.rootView = root(
        visitsEmptyPage ? nil : other, tab: visitsEmptyPage ? nil : "first")
      await screen.settleTasks()
      screen.host.rootView = root(original, tab: "first")
      await screen.settleTasks()
      let after = try input(original, in: screen)
      #expect(after !== before)
      #expect(after.selectedRange() != range)
      #expect(screen.window.firstResponder !== after)
    }
  }
#endif
