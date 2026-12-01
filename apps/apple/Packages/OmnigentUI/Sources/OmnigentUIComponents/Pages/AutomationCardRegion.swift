#if os(macOS)
  import SwiftUI

  /// The controls and both lines of text determine the card height at the current font size.
  struct AutomationCardLayout: Layout {
    let count: Int
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
      let card = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
      return CGSize(
        width: proposal.width ?? card.width,
        height: card.height * CGFloat(count) + spacing * CGFloat(count - 1))
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void
    ) {
      let origin = CGPoint(x: bounds.minX, y: bounds.minY)
      let cardHeight = (bounds.height + spacing) / CGFloat(count) - spacing
      subviews[0].place(at: origin, proposal: .init(width: bounds.width, height: cardHeight))
      subviews[1].place(at: origin, proposal: .init(bounds.size))
    }
  }

  struct AutomationCardRegion {
    let rows: [AutomationRow]
    let actions: (AutomationRow) -> AutomationRowView.Actions
  }

  import AppKit

  extension AutomationCardRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }

    func updateNSView(_ view: AutomationCards, context: Context) {
      view.show(self, environment: context.environment)
    }
  }

  /// Reuses card hosts at fixed document positions within the page's single scroll view.
  final class AutomationCards: NSView {
    private var region: AutomationCardRegion?
    private var environment = EnvironmentValues()
    private var hosts: [String: AutomationCardHost] = [:]
    private var drawnRange: Range<Int>?
    private var drawnSize: CGSize = .zero

    func show(_ next: AutomationCardRegion, environment: EnvironmentValues) {
      region = next
      self.environment = environment
      arrange(refresh: true)
    }

    private weak var clip: NSClipView?
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeViewport()
    }

    override func layout() {
      super.layout()
      observeViewport()
      arrange()
    }

    private func observeViewport() {
      let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
      guard next !== clip else { return }
      let center = NotificationCenter.default
      if let clip {
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
      }
      clip = next
      if let next {
        next.postsBoundsChangedNotifications = true
        center.addObserver(
          self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
          object: next)
      }
    }

    @objc private func scrolled() { arrange() }

    private var viewport: CGRect? { clip.map { convert($0.bounds, from: $0) } }

    private func arrange(refresh: Bool = false) {
      guard let region, !region.rows.isEmpty, let viewport,
        bounds.width > 0, bounds.height > 0
      else { return }
      let gap = Theme.Spacing.small
      let pitch = (bounds.height + gap) / CGFloat(region.rows.count)
      let visible = viewport.intersection(bounds)
      let range: Range<Int>
      if visible.isEmpty {
        range = 0..<0
      } else {
        let start = max(0, Int((visible.minY / pitch).rounded(.down)) - 1)
        let end = min(region.rows.count, Int((visible.maxY / pitch).rounded(.up)) + 1)
        range = start..<end
      }
      guard refresh || range != drawnRange || drawnSize != bounds.size else { return }
      drawnSize = bounds.size
      drawnRange = range
      let wanted = Set(region.rows[range].map(\.id))
      var spare: [AutomationCardHost] = []
      var indices = Array(range)
      for (id, host) in hosts where !wanted.contains(id) {
        if host.hasFocus, let index = region.rows.firstIndex(where: { $0.id == id }) {
          indices.append(index)
        } else {
          hosts[id] = nil
          spare.append(host)
        }
      }
      for index in indices {
        let row = region.rows[index]
        let existing = hosts[row.id]
        let host = existing ?? spare.popLast() ?? makeHost()
        if existing == nil || refresh {
          // The host keeps its content identity so navigation updates the existing controls.
          host.show(
            AnyView(
              AutomationRowView(row: row, actions: region.actions(row))
                .environment(\.self, environment)))
        }
        let frame = CGRect(
          x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
        if host.view.frame != frame { host.view.frame = frame }
        hosts[row.id] = host
      }
      for host in spare { host.view.removeFromSuperview() }
    }

    private func makeHost() -> AutomationCardHost {
      let host = AutomationCardHost()
      addSubview(host.view)
      return host
    }
  }

  @MainActor
  private final class AutomationCardHost {
    let view = NSHostingView(rootView: AnyView(EmptyView()))
    init() { view.sizingOptions = [] }

    var hasFocus: Bool {
      guard let responder = unsafe view.window?.firstResponder as? NSView else { return false }
      return responder === view || responder.isDescendant(of: view)
    }

    func show(_ card: AnyView) { view.rootView = card }
  }

#endif
