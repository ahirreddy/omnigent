#if os(iOS)
  import SwiftUI
  import UIKit

  /// The drawn table's toolbar. Its expanded grid is created when the reader opens it.
  final class MessageTextTableControls: UIView {
    var table: MarkdownTable
    var onExpand: (() -> Void)?
    private var symbolSize: CGFloat?
    private var symbolColor: UIColor?
    var showsExpand = true {
      didSet {
        guard oldValue != showsExpand else { return }
        buttons[.expand]?.isHidden = !showsExpand
        setReadingOrder()
        setNeedsLayout()
      }
    }
    private let environment: TranscriptTableEnvironment?
    var direction: LayoutDirection? { didSet { if oldValue != direction { setNeedsLayout() } } }
    private var overflow: UIScrollView?
    private(set) var buttons: [MarkdownTableControl: UIButton] = [:]

    init(
      table: MarkdownTable, environment: TranscriptTableEnvironment?, size: CGFloat, tint: UIColor
    ) {
      self.table = table
      self.environment = environment
      super.init(frame: .zero)
      for control in MarkdownTableControl.allCases {
        let button = UIButton(type: .system)
        button.accessibilityLabel = control.label
        button.accessibilityIdentifier = control.identifier
        button.addInteraction(UIToolTipInteraction(defaultToolTip: control.label))
        if control == .expand {
          button.addAction(
            UIAction { [weak self] _ in self?.expand() }, for: .primaryActionTriggered)
        } else {
          button.menu = UIMenu(
            children: control.actions.map { action in
              UIAction(title: action.rawValue) { [weak self] _ in
                guard let self else { return }
                action.run(on: self.table) { self.presentTextExport($0) }
              }
            })
          button.showsMenuAsPrimaryAction = true
        }
        buttons[control] = button
        addSubview(button)
      }
      setReadingOrder()
      updateSymbols(size: size, tint: tint)
    }

    convenience init(
      table: MarkdownTable, environment: TranscriptTableEnvironment, palette: MessageTextPalette
    ) {
      self.init(
        table: table, environment: environment, size: palette.style.ramp.body,
        tint: palette.secondary)
    }

    func updateSymbols(size: CGFloat, tint: UIColor) {
      guard size != symbolSize || symbolColor != tint else { return }
      symbolSize = size
      symbolColor = tint
      let symbol = UIImage.SymbolConfiguration(pointSize: size)
      for (control, button) in buttons {
        button.setImage(
          UIImage(systemName: control.systemImage, withConfiguration: symbol), for: .normal)
        button.tintColor = tint
      }
    }

    private func setReadingOrder() {
      accessibilityElements =
        MarkdownTableControl.allCases.compactMap { control in
          guard let button = buttons[control], !button.isHidden else { return nil }
          return button
        } as [UIButton]
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl =
        (direction ?? environment?.values?.layoutDirection).map { $0 == .rightToLeft }
        ?? (effectiveUserInterfaceLayoutDirection == .rightToLeft)
      guard bounds.width > 0 else { return }
      let canvas = CGRect(
        x: 0, y: 0,
        width: max(
          bounds.width,
          (showsExpand ? MarkdownTableControl.expand : .download).frame(
            in: .zero, rightToLeft: false
          ).maxX),
        height: bounds.height)
      if canvas.width > bounds.width {
        let scroll = overflow ?? makeScroll()
        let pinned =
          rtl && scroll.contentOffset.x >= scroll.contentSize.width - scroll.bounds.width - 0.5
        scroll.frame = bounds
        scroll.contentSize = canvas.size
        if pinned { scroll.contentOffset.x = canvas.width - bounds.width }
      } else if let overflow {
        for button in buttons.values { addSubview(button) }
        overflow.removeFromSuperview()
        self.overflow = nil
      }
      for (control, button) in buttons {
        button.frame = control.frame(in: canvas, rightToLeft: rtl)
      }
    }

    /// A very narrow pane can still reach all three full-sized controls.
    private func makeScroll() -> UIScrollView {
      let scroll = UIScrollView()
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.showsHorizontalScrollIndicator = false
      scroll.showsVerticalScrollIndicator = false
      scroll.delaysContentTouches = false
      addSubview(scroll)
      for button in buttons.values { scroll.addSubview(button) }
      overflow = scroll
      return scroll
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func expand() {
      if let onExpand {
        onExpand()
        return
      }
      weak var presented: UIViewController?
      let content = ExpandedTable(table: table) { presented?.dismiss(animated: true) }
        .transformEnvironment(\.self) { [values = environment?.values] own in
          if let values { own = values }
        }
      let host = UIHostingController(rootView: content)
      host.modalPresentationStyle = .fullScreen
      presented = host
      presentFromFront(host)
    }
  }
#endif
