#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI

  struct MacSidebarNavigationSource {
    let item: SidebarNavigationItem
    let label: SidebarNavigationItem.LabelInfo
    let selected: Bool
    var badge: (@MainActor () -> String?)?
    var toggle: (@MainActor () -> Void)?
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
      case .inbox:
        let fallback = state.counts.inboxBadge
        badge = { if let live { live.inboxBadge() } else { fallback } }
      case .filter(let filter):
        guard let set = actions.setQuickFilter else { return nil }
        let active = selected
        let fallback = state.list.filterCounts[filter]
        badge = {
          let count = if let live { live.filterCount(filter) } else { fallback }
          guard let count, count > 0 else { return nil }
          return "\(count)"
        }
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

    @Observable fileprivate final class Watch { var generation = 0 }
    private let watch = Watch()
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
      watch.generation += 1
      self.source = source
      button.show(source, environment: environment, fonts: fonts, press: source.toggle ?? select)
      observeBadge()
    }

    private func observeBadge() {
      guard let read = source?.badge else {
        button.showBadge(nil)
        return
      }
      let generation = watch.generation
      let badge = withObservationTracking {
        _ = watch.generation
        return read()
      } onChange: { [weak self] in
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.watch.generation == generation else { return }
            self.observeBadge()
          }
        }
      }
      button.showBadge(badge)
    }

    // Destination clicks belong to the table, including its first-responder and bulk selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard source?.toggle != nil else { return nil }
      return super.hitTest(point) == nil ? nil : button
    }
  }
#endif
