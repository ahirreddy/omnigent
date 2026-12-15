#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileInspectorDocumentStrip: NativeLayoutView {
    private let scroll = UIScrollView()
    private let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.small, vertical: 0))
    private var chips: [String: MobileDocumentChip] = [:]
    private var ids: [String] = []
    private var selected: String?
    private var reveal = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      identify("inspector-open-files")
      accessibilityLabel = "Open files"
      scroll.showsHorizontalScrollIndicator = false
      scroll.contentInsetAdjustmentBehavior = .never
      addSubview(scroll)
      scroll.addSubview(row)
    }

    func clear() {
      guard !ids.isEmpty else { return }
      row.reset()
      ids = []
      selected = nil
      chips = [:]
    }

    func show(_ documents: InspectorDocuments, in context: NativeViewContext) {
      let next = documents.tabs.map(\.id)
      reveal = reveal || selected != documents.selected || ids != next
      selected = documents.selected
      if next != ids {
        row.reset()
        let retained = Set(next)
        chips = chips.filter { retained.contains($0.key) }
        for id in next {
          let chip = chips[id] ?? MobileDocumentChip(frame: .zero)
          chips[id] = chip
          row.append(chip)
        }
        ids = next
      }
      for tab in documents.tabs {
        chips[tab.id]?.show(tab, in: documents, context: context)
      }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      scroll.place(in: rect)
      let width = max(rect.width, row.preferredSize(in: .init()).width)
      scroll.contentSize = CGSize(width: width, height: rect.height)
      row.place(in: CGRect(origin: .zero, size: scroll.contentSize))
      row.layoutIfNeeded()
      if reveal, let selected, let chip = chips[selected] {
        scroll.scrollRectToVisible(chip.frame.insetBy(dx: -8, dy: 0), animated: false)
      }
      reveal = false
    }
  }

  private final class MobileDocumentChip: NativeSlot {
    private let select = ContentAction("", in: .init()) {}
    private let close = ContentAction("Close", symbol: "xmark", iconOnly: true, in: .init()) {}
    private let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    private var menu: [TabMenuEntry] = []
    private var selected = false
    private var hover = false
    private var tint = UIColor.clear

    override init(frame: CGRect) {
      super.init(frame: frame)
      row.append(select, share: 1)
      row.append(close)
      row.layer.cornerRadius = Theme.Radius.small
      content = ContentMenuHost(row) { [weak self] _ in self?.menu ?? [] }
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
    }

    func show(
      _ tab: InspectorDocumentTab, in documents: InspectorDocuments, context: NativeViewContext
    ) {
      selected = documents.selected == tab.id
      tint = ThemeColor.hover.resolve(in: context)
      row.backgroundColor = selected || hover ? tint : .clear
      let color = (selected ? ThemeColor.primary : ThemeColor.mutedText).resolve(in: context)
      select.tintColor = color
      close.tintColor = color
      select.configuration?.title = tab.title
      select.configuration?.image = UIImage(systemName: tab.systemImage)
      select.configuration?.titleLineBreakMode = .byTruncatingMiddle
      select.accessibilityLabel = tab.title
      select.accessibilityHint = tab.detail
      select.isSelected = selected
      select.isEnabled = context.isEnabled
      close.isEnabled = context.isEnabled
      select.identify("inspector-document-\(tab.id)")
      close.identify("inspector-close-document-\(tab.id)")
      close.accessibilityLabel = "Close \(tab.title)"
      select.invoke = { documents.select(tab.id) }
      close.invoke = { documents.close(tab.id) }
      menu = [.action(.init(title: "Close Tab", run: close.invoke))]
      if let closeGroup = documents.closeGroup {
        menu.append(
          .action(
            .init(title: "Close Other Tabs", enabled: documents.tabs.count > 1) {
              closeGroup(tab.id)
            }))
        menu.append(.action(.init(title: "Close All Tabs") { closeGroup(nil) }))
      }
      invalidateMeasurement()
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
      hover = gesture.state == .began || gesture.state == .changed
      row.backgroundColor = selected || hover ? tint : .clear
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(
        width: min(160, select.intrinsicContentSize.width) + Theme.Spacing.extraSmall
          + close.intrinsicContentSize.width, height: 40)
    }
  }
#endif
