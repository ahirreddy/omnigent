#if os(macOS)
  import AppKit
  import SwiftUI

  /// Native controls for the trailing edge of the workspace tab strip.
  struct MacTabStripControls: NSViewRepresentable {
    let overview: MacTabOverviewMenu
    let entries: (() -> [TabMenuEntry])?
    let arrange: (() -> Void)?

    func makeNSView(context: Context) -> Controls { Controls() }

    func updateNSView(_ view: Controls, context: Context) {
      view.show(self, in: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Controls, context: Context) -> CGSize? {
      nsView.intrinsicContentSize
    }

    private struct Item: Equatable {
      let view: NSView
      let width: CGFloat
      var height: CGFloat = 26
    }

    final class Controls: NSView {
      private let overview = MacTabOverviewMenu.Button(frame: .zero, pullsDown: true)
      private lazy var newTab = Button()
      private lazy var launchers = MacNewTabMenu.makeButton()
      private lazy var pane = Button()
      private lazy var warning: NSImageView = {
        let view = NSImageView()
        view.image = NSImage(
          systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityIdentifier("tab-issue")
        return view
      }()
      private var items: [Item] = []
      private var width: CGFloat = 0
      private var rightToLeft = false
      private var hoverColor = NSColor.clear
      private var hoverFrame = CGRect.zero

      override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        addTrackingArea(
          NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self))
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      override var intrinsicContentSize: NSSize { CGSize(width: width, height: 26) }

      func show(_ controls: MacTabStripControls, in environment: EnvironmentValues) {
        let model = controls.overview
        let locale = environment.locale
        overview.configure(model, locale: locale)
        var next: [Item] = []
        if let entries = controls.entries {
          MacNewTabMenu.update(launchers, entries: entries, locale: locale)
          next.append(Item(view: launchers, width: 26))
        } else {
          newTab.show(
            symbol: "plus", label: String(localized: "New tab", locale: locale),
            help: String(localized: "New tab (Command-T)", locale: locale),
            id: "tab-new", run: model.actions.newTab)
          next.append(Item(view: newTab, width: 26))
        }
        if let arrange = controls.arrange {
          pane.show(
            symbol: "rectangle.3.group", label: String(localized: "Layout", locale: locale),
            help: String(localized: "Arrange Panes", locale: locale), id: "arrange-panes",
            run: arrange)
          next.append(Item(view: pane, width: 22, height: 14))
        } else if let toggle = model.actions.toggleSplit {
          let label =
            model.state.split == nil
            ? String(localized: "Show Split View", locale: locale)
            : String(localized: "Hide Split View", locale: locale)
          pane.show(
            symbol: "rectangle.split.2x1", label: label, help: label, id: "tab-toggle-split",
            run: toggle)
          next.append(Item(view: pane, width: 26))
        }
        next.append(Item(view: overview, width: 22))
        if let issue = model.state.issue {
          warning.toolTip = issue
          warning.setAccessibilityLabel(issue)
          warning.contentTintColor = NSColor(Theme.warning.resolve(in: environment))
          next.append(Item(view: warning, width: 16))
        }
        let rtl = environment.layoutDirection == .rightToLeft
        if rtl != rightToLeft {
          rightToLeft = rtl
          needsLayout = true
        }
        hoverColor = NSColor(ThemeColor.hover.resolve(in: environment))
        install(next)
      }

      private func install(_ next: [Item]) {
        let views = next.map(\.view)
        guard items != next else { return }
        for item in items where !views.contains(item.view) { item.view.removeFromSuperview() }
        for view in views where unsafe view.superview !== self { addSubview(view) }
        items = next
        setAccessibilityChildren(views)
        width =
          next.reduce(0) { $0 + $1.width } + CGFloat(next.count - 1) * Theme.Spacing.extraSmall
        invalidateIntrinsicContentSize()
        needsLayout = true
        updateHover(.zero)
      }

      override func layout() {
        super.layout()
        var leading: CGFloat = 0
        for item in items {
          let width = item.width
          let height = item.height
          let rect = NSRect(
            x: rightToLeft ? bounds.width - leading - width : leading,
            y: (bounds.height - height) / 2,
            width: width, height: height)
          item.view.frame = item.view.frame(forAlignmentRect: rect)
          leading += width + Theme.Spacing.extraSmall
        }
      }

      override func mouseMoved(with event: NSEvent) { hover(at: event) }
      override func mouseEntered(with event: NSEvent) { hover(at: event) }
      override func mouseExited(with event: NSEvent) { updateHover(.zero) }

      private func hover(at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let active = items.first { item in
          let view = item.view
          return
            view !== overview && view is NSButton
            && view.alignmentRect(forFrame: view.frame).contains(point)
        }
        updateHover(active.map { $0.view.alignmentRect(forFrame: $0.view.frame) } ?? .zero)
      }

      private func updateHover(_ rect: CGRect) {
        if rect != hoverFrame {
          hoverFrame = rect
          needsDisplay = true
        }
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hoverFrame.isEmpty else { return }
        hoverColor.setFill()
        NSBezierPath(
          roundedRect: hoverFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
        ).fill()
      }
    }

    private final class Button: MacPressButton {
      private var run: (() -> Void)?
      private var symbol: String?

      override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

      override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AccessibleCell(textCell: "")
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        target = self
        action = #selector(activate)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(symbol: String, label: String, help: String, id: String, run: @escaping () -> Void)
      {
        self.run = run
        if self.symbol != symbol {
          self.symbol = symbol
          image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
          symbolConfiguration = .init(pointSize: 13, weight: symbol == "plus" ? .medium : .regular)
        }
        toolTip = help
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        setAccessibilityIdentifier(id)
        cell?.setAccessibilityIdentifier(id)
      }

      @objc private func activate() { run?() }
    }
  }
#endif
