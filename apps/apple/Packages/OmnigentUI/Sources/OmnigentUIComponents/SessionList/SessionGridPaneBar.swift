public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
  import CoreTransferable
#endif

/// The title and actions at the top of one conversation in a saved session grid.
public struct SessionGridPaneBar {
  let cell: SidebarGrid
  let number: Int?
  let grid: String
  let account: String?
  let focused: Bool
  let mode: SessionViewMode?
  let select: () -> Void
  let switchMode: (SessionViewMode) -> Void
  let expand: () -> Void
  let remove: () -> Void

  /// Creates the controls for a session. A missing mode hides the terminal switch.
  public init(
    cell: SidebarGrid, number: Int?, grid: String, account: String?, focused: Bool,
    mode: SessionViewMode?, select: @escaping () -> Void,
    switchMode: @escaping (SessionViewMode) -> Void, expand: @escaping () -> Void,
    remove: @escaping () -> Void
  ) {
    self.cell = cell
    self.number = number
    self.grid = grid
    self.account = account
    self.focused = focused
    self.mode = mode
    self.select = select
    self.switchMode = switchMode
    self.expand = expand
    self.remove = remove
  }

  /// The grid pane header.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      MacGridPaneBar(source: self).makeView(in: context)
    #else
      MobileGridPaneBar(source: self, context: context)
    #endif
  }

  /// Keeps the controls and drag source current as focus and pane content change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? BoundControl<MacGridPaneBar>)?.apply(.init(source: self), in: context)
    #else
      (view as? MobileGridPaneBar)?.show(self, in: context)
    #endif
  }
}

#if os(iOS)
  private final class MobileGridPaneBar: NativeLayoutView, UIDragInteractionDelegate {
    private let row = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 8, vertical: 4))
    private let title = TouchPrimaryActionButton(type: .custom)
    private let badge = NativeSlot(frame: .zero)
    private let mode = TouchPrimaryActionButton(type: .system)
    private let expand = TouchPrimaryActionButton(type: .system)
    private let remove = TouchPrimaryActionButton(type: .system)
    private var source: SessionGridPaneBar

    init(source: SessionGridPaneBar, context: NativeViewContext) {
      self.source = source
      super.init(frame: .zero)
      addSubview(row)
      row.append(badge)
      row.append(title, share: 1)
      for action in [mode, expand, remove] { row.append(action) }
      title.titleLabel?.lineBreakMode = .byTruncatingTail
      title.contentHorizontalAlignment = .leading
      title.addTarget(self, action: #selector(selected), for: .primaryActionTriggered)
      expand.addTarget(self, action: #selector(expanded), for: .primaryActionTriggered)
      remove.addTarget(self, action: #selector(removed), for: .primaryActionTriggered)
      mode.addTarget(self, action: #selector(toggled), for: .primaryActionTriggered)
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      title.addInteraction(drag)
      show(source, in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ next: SessionGridPaneBar, in context: NativeViewContext) {
      source = next
      let name = next.cell.title
      let locale = context.locale
      backgroundColor = next.focused ? context.controlAccent.withAlphaComponent(0.16) : .clear
      badge.isHidden = next.number == nil
      badge.content = next.number.map { PaneNumberBadge($0).makeView(in: context) }
      title.setTitle(name, for: .normal)
      title.setTitleColor(.label, for: .normal)
      title.titleLabel?.font = context.font(.body)
      title.accessibilityIdentifier = "grid-pane-title-\(next.cell.id)"
      title.isEnabled = context.isEnabled
      mode.isHidden = next.mode == nil
      let terminal = next.mode == .terminal
      func configure(_ button: UIButton, _ id: String, _ symbol: String, _ label: String) {
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: symbol)
        style.contentInsets = .init(top: 6, leading: 4, bottom: 6, trailing: 4)
        button.configuration = style
        button.accessibilityLabel = label
        button.accessibilityIdentifier = "grid-pane-\(id)-\(next.cell.id)"
        button.tintColor = context.controlAccent
        button.isEnabled = context.isEnabled
      }
      configure(
        mode, "mode", terminal ? "bubble.left" : "terminal",
        terminal
          ? String(localized: "Chat", locale: locale)
          : String(localized: "Terminal", locale: locale))
      configure(
        expand, "expand", "arrow.up.left.and.arrow.down.right",
        String(localized: "Open Full Screen", locale: locale))
      configure(
        remove, "remove", "xmark", String(localized: "Remove \(name) from Grid", locale: locale))
      remove.accessibilityHint = String(localized: "Remove \(name) from this grid", locale: locale)
      row.invalidateMeasurement()
    }

    @objc private func selected() { source.select() }
    @objc private func expanded() { source.expand() }
    @objc private func removed() { source.remove() }
    @objc private func toggled() { source.switchMode(source.mode == .terminal ? .chat : .terminal) }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      row.preferredSize(in: limit)
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let account = source.account, title.isEnabled else { return [] }
      let provider = NSItemProvider()
      let drag = GridCellDrag(id: source.cell.id, grid: source.grid, account: account)
      provider.register(drag)
      return [UIDragItem(itemProvider: provider)]
    }
  }
#endif
