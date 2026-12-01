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

#if os(macOS)
  import AppKit

  typealias AutomationPlatformView = NSView

  extension AutomationCardRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }

    func updateNSView(_ view: AutomationCards, context: Context) {
      view.show(self, environment: context.environment)
    }
  }
#else
  import UIKit

  typealias AutomationPlatformView = UIView

  extension AutomationCardRegion: UIViewRepresentable {
    func makeUIView(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: AutomationCards, context: Context
    ) -> CGSize? {
      guard let width = proposal.width else { return nil }
      let height = AutomationTouchCard.height(for: uiView.traitCollection)
      return CGSize(
        width: width,
        height: CGFloat(rows.count) * height
          + CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small)
    }

    func updateUIView(_ view: AutomationCards, context: Context) {
      view.show(self, environment: context.environment)
    }
  }
#endif

/// Reuses card hosts at fixed document positions within the page's single scroll view.
final class AutomationCards: AutomationPlatformView {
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

  #if os(macOS)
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
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let contours = CAShapeLayer()
    private weak var scroll: UIScrollView?
    private var position: NSKeyValueObservation?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      observeViewport()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      observeViewport()
      arrange()
    }

    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = window == nil ? nil : ancestor as? UIScrollView
      guard next !== scroll else { return }
      scroll = next
      position = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.arrange() }
      }
    }

    private func drawMaterial(for range: Range<Int>, pitch: CGFloat, gap: CGFloat) {
      if material.superview == nil {
        material.isUserInteractionEnabled = false
        material.accessibilityElementsHidden = true
        material.layer.mask = contours
        insertSubview(material, at: 0)
      }
      let height = max(0, CGFloat(range.count) * pitch - gap)
      material.frame = CGRect(
        x: 0, y: CGFloat(range.lowerBound) * pitch, width: bounds.width, height: height)
      let path = UIBezierPath()
      for index in 0..<range.count {
        let rect = CGRect(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
        path.append(UIBezierPath(roundedRect: rect, cornerRadius: AutomationStyle.cardRadius))
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      contours.frame = material.bounds
      contours.path = path.cgPath
      CATransaction.commit()
    }

    private var viewport: CGRect? { scroll.map { convert($0.bounds, from: $0) } }
  #endif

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
    #if os(iOS)
      drawMaterial(for: range, pitch: pitch, gap: gap)
    #endif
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
        host.show(row: row, actions: region.actions(row), environment: environment)
      }
      let frame = CGRect(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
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
  #if os(macOS)
    let view = NSHostingView(rootView: AnyView(EmptyView()))
    init() { view.sizingOptions = [] }

    var hasFocus: Bool {
      guard let responder = unsafe view.window?.firstResponder as? NSView else { return false }
      return responder === view || responder.isDescendant(of: view)
    }

    func show(
      row: AutomationRow, actions: AutomationRowView.Actions, environment: EnvironmentValues
    ) {
      view.rootView = AnyView(
        AutomationRowView(row: row, actions: actions).environment(\.self, environment))
    }
  #else
    let view = AutomationTouchCard(frame: .zero)

    var hasFocus: Bool { view.containsResponder }

    func show(
      row: AutomationRow, actions: AutomationRowView.Actions, environment: EnvironmentValues
    ) {
      view.show(row: row, actions: actions, layoutDirection: environment.layoutDirection)
    }
  #endif
}

#if os(iOS)
  extension UIView {
    fileprivate var containsResponder: Bool {
      isFocused || isFirstResponder || subviews.contains { $0.containsResponder }
    }
  }
#endif
