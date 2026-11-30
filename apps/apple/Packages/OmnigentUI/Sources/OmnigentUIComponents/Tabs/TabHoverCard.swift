import SwiftUI

extension TabItemView {
  /// The selected tab includes the live session status in its tooltip.
  static func help(_ tab: TabItemState, liveStatus: String?) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.append("Pane \(number)") }
    if let subtitle = tab.subtitle { parts.append(subtitle) }
    if let status = tab.statusDetail ?? liveStatus ?? tab.status.label { parts.append(status) }
    return parts.joined(separator: " \u{00B7} ")
  }
}

extension View {
  @ViewBuilder
  func tabHoverDetails(_ tab: TabItemState, isHovered: Bool, hasSplit: Bool, liveStatus: String?)
    -> some View
  {
    #if os(macOS)
      self
        .accessibilityHint(TabItemView.help(tab, liveStatus: liveStatus))
        .background {
          if isHovered {
            TabHoverCard(details: TabHoverDetails(tab, liveStatus: liveStatus, hasSplit: hasSplit))
              .allowsHitTesting(false)
          }
        }
    #else
      self.help(TabItemView.help(tab, liveStatus: liveStatus))
    #endif
  }
}

#if os(macOS)
  import AppKit

  /// The strip's pointer preview. Only metadata already available to the tab is displayed.
  struct TabHoverDetails: Equatable {
    let title: String
    let symbol: String
    let context: String
    let details: [String]

    init(_ tab: TabItemState, liveStatus: String?, hasSplit: Bool) {
      title = tab.displayTitle
      symbol = tab.kind.systemImage
      var context = [tab.kind.label]
      if let number = tab.paneNumber {
        context.append("Pane \(number)")
      } else if hasSplit {
        context.append("Outside the split")
      }
      if tab.isPinned { context.append("Pinned") }
      self.context = context.joined(separator: " · ")
      var lines: [String] = []
      var site: String?
      if [.browser, .agentBrowser, .remoteBrowser].contains(tab.kind) {
        site = tab.link?.host(percentEncoded: false)
      }
      for case let line? in [
        tab.subtitle, site, tab.statusDetail ?? liveStatus ?? tab.status.label,
        tab.agentControl?.label,
      ] where !line.isEmpty && line != title && !lines.contains(line) {
        lines.append(line)
      }
      details = lines
    }
  }

  /// An anchored preview in the content of the tab's existing window, outside the toolbar.
  struct TabHoverCard: NSViewRepresentable {
    let details: TabHoverDetails

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ anchor: Anchor, context: Context) {
      if anchor.details != details {
        anchor.details = details
        anchor.updateCard()
      }
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.dismiss() }

    final class Anchor: NSView {
      var details: TabHoverDetails?
      private var pending: Task<Void, Never>?
      private var card: Card?
      private var monitor: Any?
      private var observations: [any NSObjectProtocol] = []

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dismiss()
        guard let ownerWindow = unsafe window else { return }
        let dismissForNotification: @Sendable (Notification) -> Void = { [weak self] _ in
          MainActor.assumeIsolated { self?.dismiss() }
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification] {
          observations.append(
            NotificationCenter.default.addObserver(
              forName: name, object: ownerWindow, queue: .main, using: dismissForNotification))
        }
        pending = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
          self?.show()
        }
        monitor = NSEvent.addLocalMonitorForEvents(
          matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel,
            .keyDown,
          ]
        ) { [weak self] event in
          if let self, let owner = unsafe self.window, event.window === owner { dismiss() }
          return event
        }
      }

      private func show() {
        guard let owner = unsafe window?.contentView, let details, !visibleRect.isEmpty else {
          return
        }
        let card = Card(rootView: Content(details: details))
        card.setAccessibilityElement(false)
        owner.addSubview(card, positioned: .above, relativeTo: nil)
        self.card = card
        position(card, in: owner)
      }

      func updateCard() {
        guard let card, let details, let owner = unsafe card.superview else { return }
        card.rootView = Content(details: details)
        position(card, in: owner)
      }

      private func position(_ card: Card, in owner: NSView) {
        let size = card.fittingSize
        let anchor = convert(bounds, to: owner)
        let bounds = owner.bounds
        let originX = min(anchor.minX, bounds.maxX - size.width)
        let originY = owner.isFlipped ? anchor.maxY : anchor.minY - size.height
        card.frame = CGRect(
          x: max(bounds.minX, originX),
          y: min(max(originY, bounds.minY), bounds.maxY - size.height),
          width: size.width, height: size.height)
      }

      func dismiss() {
        for observation in observations { NotificationCenter.default.removeObserver(observation) }
        observations.removeAll()
        pending?.cancel()
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        card?.removeFromSuperview()
        card = nil
      }
    }

    /// The preview is drawn above the content but clicks always reach the underlying view.
    final class Card: NSHostingView<Content> {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override var acceptsFirstResponder: Bool { false }
    }

    struct Content: View {
      var details: TabHoverDetails

      var body: some View {
        VStack(alignment: .leading, spacing: 4) {
          Label(details.title, systemImage: details.symbol).font(.headline)
          Text(details.context).font(.subheadline)
          ForEach(details.details, id: \.self) {
            Text($0).font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(width: 256, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
        .padding(4)
        .accessibilityHidden(true)
      }
    }
  }
#endif
