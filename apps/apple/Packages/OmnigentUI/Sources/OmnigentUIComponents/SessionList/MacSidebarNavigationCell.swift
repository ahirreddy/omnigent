#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSidebarNavigationSource {
    let item: SidebarNavigationItem
    let label: SidebarNavigationItem.LabelInfo
    let selected: Bool
    var snapshotBadge: String?
    var liveBadge: (@MainActor () -> String?)?
    var toggle: (@MainActor () -> Void)?
    var deleteGrid: (@MainActor () -> Void)?
    var help: String?
    var hint: String?

    init?(
      _ item: SidebarNavigationItem, state: SidebarViewState, selection: SidebarDestination?,
      actions: SidebarActions
    ) {
      guard let label = item.labelInfo else { return nil }
      self.item = item
      self.label = label
      selected = item.isSelected(in: state, selection: selection)
      let live = actions.live
      switch item {
      case .grid(let grid): deleteGrid = grid.deleteAction(in: actions)
      case .inbox:
        snapshotBadge = state.counts.inboxBadge
        if let live { liveBadge = { live.inboxBadge() } }
      case .filter(let filter):
        guard let set = actions.setQuickFilter else { return nil }
        let active = selected
        func badgeText(_ count: Int?) -> String? {
          guard let count, count > 0 else { return nil }
          return String(count)
        }
        snapshotBadge = badgeText(state.list.filterCounts[filter])
        if let live { liveBadge = { badgeText(live.filterCount(filter)) } }
        toggle = { set(active ? nil : filter) }
        help = filter.sidebarHelp(active: active)
        hint = filter.sidebarHint(active: active)
      default: break
      }
    }
  }

  final class MacSidebarNavigationCell: NSTableCellView {
    struct Fonts: Equatable {
      var body = NSFont.preferredFont(forTextStyle: .body).pointSize
      var badge = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    }

    private let observation = MacSidebarCellObservation()
    let button = MacSidebarNavigationButton()
    private var source: MacSidebarNavigationSource?

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: MacSidebarNavigationSource, environment: EnvironmentValues, fonts: Fonts,
      select: @escaping @MainActor () -> Void
    ) {
      let reused = self.source?.item != source.item
      self.source = source
      button.show(source, environment: environment, fonts: fonts, press: source.toggle ?? select)
      if reused || source.liveBadge == nil { button.showBadge(source.snapshotBadge) }
      if let liveBadge = source.liveBadge {
        observation.observe(liveBadge) { [weak button] value in button?.showBadge(value) }
      } else {
        observation.cancel()
      }
    }

    override func viewWillDraw() {
      observation.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      source = nil
    }

    // Destination clicks belong to the table, including its first-responder and bulk selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard source?.toggle != nil else { return nil }
      return super.hitTest(point) == nil ? nil : button
    }
  }
#endif
