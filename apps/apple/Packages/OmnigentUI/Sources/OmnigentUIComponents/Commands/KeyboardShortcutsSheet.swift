public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Grouped keyboard help for the active server and the composer's current send preference.
public final class KeyboardShortcutsSheet: NativeLayoutView {
  private var nestedAgents: Bool
  private var terminalSplit: Bool
  private let quickPick: Bool
  private let defaults: UserDefaults
  private var context: NativeViewContext
  #if os(macOS)
    private var changes: NativeDefaultsObservation?
    let guide = MacShortcutReference()
  #else
    private var guide: BoundControl<MobileShortcutGuide>?
    private var standalone = true
  #endif

  /// Creates shortcut help for the server features available in this window.
  public init(
    nestedAgents: Bool = false, terminalSplit: Bool = false, quickPick: Bool = false,
    defaults: UserDefaults = .standard, context: NativeViewContext = .init()
  ) {
    self.nestedAgents = nestedAgents
    self.terminalSplit = terminalSplit
    self.quickPick = quickPick
    self.defaults = defaults
    self.context = context
    super.init(frame: .zero)
    #if os(macOS)
      addSubview(guide)
      changes = NativeDefaultsObservation(defaults) { [weak self] in self?.refresh() }
    #else
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] attached in
        if attached { self?.refresh() }
      }
    #endif
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Keeps the guide and its scroll position when the window changes servers.
  public func update(nestedAgents: Bool, terminalSplit: Bool) {
    self.nestedAgents = nestedAgents
    self.terminalSplit = terminalSplit
    refresh()
  }

  /// Shows shortcut help as a sheet of the requesting window.
  public func present(
    in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void = {}
  ) {
    self.context = context
    #if os(macOS)
      guard let parent = unsafe context.presentationAnchor?.window, parent.attachedSheet == nil
      else { return }
      let panel = MacShortcutPanel(self)
      self.context.dismiss = { [weak parent, weak panel] in
        if let panel, panel.sheetParent === parent { parent?.endSheet(panel) }
      }
      refresh()
      parent.beginSheet(panel) { _ in onDismiss() }
    #else
      context.presentSheet(
        String(localized: "Keyboard shortcuts", locale: context.locale),
        size: CGSize(width: 540, height: 620), onDismiss: onDismiss
      ) { sheet in
        self.context = sheet
        self.standalone = false
        self.refresh()
        return self
      }
    #endif
  }

  private func refresh() {
    let sends = defaults.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)
    #if os(macOS)
      guide.dismiss = context.dismiss
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: sends, isMac: true, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit, quickPick: quickPick)
      guide.show(groups, locale: context.locale)
    #else
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: sends, isMac: false, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit && traitCollection.horizontalSizeClass == .regular)
      let content = MobileShortcutGuide(
        groups: groups, dismiss: context.dismiss, standalone: standalone)
      if let guide, guide.configuration.standalone == standalone {
        guide.apply(content, in: context)
      } else {
        guide?.removeFromSuperview()
        let view = content.makeView(in: context)
        guide = view
        addSubview(view)
      }
    #endif
  }
}
