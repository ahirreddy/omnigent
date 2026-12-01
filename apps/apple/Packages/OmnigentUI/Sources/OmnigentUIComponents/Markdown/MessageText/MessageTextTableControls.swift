#if os(iOS)
  import SwiftUI
  import UIKit

  /// The drawn table's toolbar. Its expanded grid is created when the reader opens it.
  final class MessageTextTableControls: UIView {
    private let table: MarkdownTable
    private let environment: TranscriptTableEnvironment
    private var overflow: UIScrollView?
    private(set) var buttons: [MarkdownTableControl: UIButton] = [:]

    init(table: MarkdownTable, environment: TranscriptTableEnvironment, palette: MessageTextPalette)
    {
      self.table = table
      self.environment = environment
      super.init(frame: .zero)
      let symbol = UIImage.SymbolConfiguration(pointSize: palette.style.ramp.body)
      for control in MarkdownTableControl.allCases {
        let button = UIButton(type: .system)
        button.setImage(
          UIImage(systemName: control.systemImage, withConfiguration: symbol), for: .normal)
        button.tintColor = palette.secondary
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
      accessibilityElements = MarkdownTableControl.allCases.compactMap { buttons[$0] }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl =
        environment.values.map { $0.layoutDirection == .rightToLeft }
        ?? (effectiveUserInterfaceLayoutDirection == .rightToLeft)
      guard bounds.width > 0 else { return }
      let canvas = CGRect(
        x: 0, y: 0, width: max(bounds.width, MessageTextMetrics.tableControlsWidth),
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
      weak var presented: UIViewController?
      let content = ExpandedTable(table: table) { presented?.dismiss(animated: true) }
        .transformEnvironment(\.self) { [values = environment.values] own in
          if let values { own = values }
        }
      let host = UIHostingController(rootView: content)
      host.modalPresentationStyle = .fullScreen
      presented = host
      presentFromFront(host)
    }
  }
#endif
