#if os(macOS)
  import AppKit
  public import SwiftUI

  /// The editor that was active when a server window's content host was removed.
  public final class MacWorkspaceComposerFocus {
    fileprivate var saved: Selection?
    /// Starts with no pending editor for this window.
    public init() {}

    fileprivate final class Selection {
      weak var input: NSTextView?
      weak var window: NSWindow?
      weak var owner: AnyObject?
      let host: MacComposerHost
      let tab: String?
      let text: String
      let ranges: [NSValue]
      var awaitingOtherPanes = false

      init(
        _ input: NSTextView, window: NSWindow, owner: AnyObject, host: MacComposerHost, tab: String?
      ) {
        self.input = input
        self.window = window
        self.owner = owner
        self.host = host
        self.tab = tab
        text = input.string
        ranges = input.selectedRanges
      }
    }
  }

  private final class MacComposerHost {
    var disappeared = false
  }

  struct MacComposerFocusBinding {
    let focus: MacWorkspaceComposerFocus
    fileprivate let host: MacComposerHost
    let tab: String?
    var owner: AnyObject?

    func save(_ input: NSTextView) {
      guard let owner, let window = unsafe input.window, window.firstResponder === input,
        input.isEditable, !input.hasMarkedText()
      else { return }
      let saved = MacWorkspaceComposerFocus.Selection(
        input, window: window, owner: owner, host: host, tab: tab)
      focus.saved = saved
      // An ordinary editor removal inside the same host must not leave a restoration request.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, !saved.host.disappeared, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    private func finishOffering(_ saved: MacWorkspaceComposerFocus.Selection) {
      guard !saved.awaitingOtherPanes else { return }
      saved.awaitingOtherPanes = true
      // Sibling editors already mounting in this pass may still claim the selection.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    func restore(_ input: NSTextView, in window: NSWindow) -> Bool {
      guard let saved = focus.saved, saved.host !== host, saved.host.disappeared,
        saved.window === window, let owner
      else { return false }
      guard saved.tab == tab else {
        focus.saved = nil
        return false
      }
      guard saved.owner === owner else {
        finishOffering(saved)
        return false
      }
      focus.saved = nil
      let responder = window.firstResponder
      guard input.isEditable, !input.hasMarkedText(),
        window.attachedSheet == nil,
        responder == nil || responder === window || responder === window.contentView
          || responder === saved.input || responder === input,
        input.string.utf16.elementsEqual(saved.text.utf16),
        window.makeFirstResponder(input)
      else { return false }
      input.selectedRanges = saved.ranges
      input.scrollRangeToVisible(input.selectedRange())
      return true
    }
  }

  extension EnvironmentValues {
    @Entry var workspaceComposerFocus: MacComposerFocusBinding?
    @Entry var workspaceComposerOwner: AnyObject?
  }

  extension View {
    /// Preserves a focused native draft editor while this server window replaces its content.
    public func restoresWorkspaceComposer(
      _ focus: MacWorkspaceComposerFocus, selectedTab: @escaping () -> String? = { nil }
    ) -> some View {
      modifier(WorkspaceComposerHost(focus: focus, selectedTab: selectedTab))
    }

    /// Identifies the live conversation whose native composer is displayed.
    public func workspaceComposerOwner(_ owner: AnyObject) -> some View {
      environment(\.workspaceComposerOwner, owner)
    }
  }

  private struct WorkspaceComposerHost: ViewModifier {
    let focus: MacWorkspaceComposerFocus
    let selectedTab: () -> String?
    @State private var host = MacComposerHost()

    func body(content: Content) -> some View {
      let tab = selectedTab()
      return
        content
        .environment(
          \.workspaceComposerFocus, MacComposerFocusBinding(focus: focus, host: host, tab: tab)
        )
        .onChange(of: tab, initial: true) { _, tab in
          if let saved = focus.saved, saved.tab != tab { focus.saved = nil }
        }
        .onAppear { host.disappeared = false }
        .onDisappear { host.disappeared = true }
    }
  }
#endif
