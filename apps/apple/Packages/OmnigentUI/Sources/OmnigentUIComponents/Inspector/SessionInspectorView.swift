import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias SessionControl = MacSessionInspector
#else
  public import UIKit
  private typealias SessionControl = MobileSessionInspector
#endif

/// The session inspector: configuration, usage, plan, viewers, changed files, subagents,
/// environment, other sections the core reports, and the lifecycle history.
public struct SessionInspectorView {
  private let sections: SessionInspectorSections
  private let actions: ConversationActions

  /// Creates the inspector.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - actions: Host actions (`openSession` for subagents).
  public init(state: ConversationViewState, actions: ConversationActions = ConversationActions()) {
    sections = SessionInspectorSections(state)
    self.actions = actions
  }

  /// Builds the session information panel from its sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SessionInspectorContent(sections: sections, in: environment(context))
  }

  /// Refreshes the displayed session details and their available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionInspectorContent)?.show(sections, in: environment(context))
  }

  private func environment(_ input: NativeViewContext) -> NativeViewContext {
    var context = input
    context.conversationActions = actions
    return context
  }
}

private final class SessionInspectorContent: NativeLayoutView {
  private let panel: BoundControl<SessionControl>
  private var observer: NativeDefaultsObservation?
  private var wrapsCode: Bool
  private static let wrap = NativeValue(
    get: { UserDefaults.standard.object(forKey: codeBlockWordWrapKey) as? Bool ?? true },
    set: { UserDefaults.standard.set($0, forKey: codeBlockWordWrapKey) })

  init(sections: SessionInspectorSections, in context: NativeViewContext) {
    wrapsCode = Self.wrap.value
    panel = SessionControl(sections: sections, wrap: Self.wrap).makeView(in: context)
    super.init(frame: .zero)
    addSubview(panel)
    #if os(macOS)
      identify("session-inspector")
    #endif
    observer = NativeDefaultsObservation(.standard) { [weak self] in
      guard let self, self.wrapsCode != Self.wrap.value else { return }
      self.show(self.panel.configuration.sections, in: self.panel.context.environment)
    }
  }

  func show(_ sections: SessionInspectorSections, in context: NativeViewContext) {
    wrapsCode = Self.wrap.value
    panel.apply(SessionControl(sections: sections, wrap: Self.wrap), in: context)
  }
}
