#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  final class MobileWorkspaceInspectorHeader: NativeLayoutView {
    private let tabs = UISegmentedControl()
    private let commands = NativeStack(.horizontal, spacing: Theme.Spacing.tiny)
    private let documents = MobileInspectorDocumentStrip(frame: .zero)
    private let title = contentLabel("", font: Theme.Typography.label, lines: 1)
    private let divider = contentDivider()
    private var model: InspectorHeader?
    private var rtl = false
    private var showsTitles = false
    private var titleWidth: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      identify("inspector-tabs")
      title.accessibilityTraits.insert(.header)
      tabs.accessibilityLabel = "Right panel tab"
      tabs.accessibilityHint = "Switches the right panel"
      tabs.addTarget(self, action: #selector(pick), for: .valueChanged)
      for child in [tabs, commands, documents, title, divider] { addSubview(child) }
    }

    func show(_ next: InspectorHeader, environment: NativeViewContext) {
      let previous = model
      model = next
      rtl = environment.isRightToLeft
      tabs.isEnabled = environment.isEnabled
      tabs.tintColor = Theme.secondary.resolve(in: environment)
      if previous?.commands.panels != next.commands.panels || previous?.heading != next.heading {
        showsTitles = false
        updateSegments(titles: true)
        titleWidth =
          tabs.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44)).width
      }
      tabs.selectedSegmentIndex =
        next.selection.flatMap { next.commands.panels.firstIndex(of: $0) } ?? -1
      commands.reset()
      if !next.sections.isEmpty {
        let open = menu("Open new", "plus", in: environment) { [weak self] in
          self?.newSections() ?? []
        }
        commands.append(open.named("inspector-open-new"))
      }
      if let docs = next.commands.documents, !docs.tabs.isEmpty {
        let picker = menu("Select panel", "chevron.down", in: environment) { [weak self] in
          self?.destinations() ?? []
        }
        commands.append(picker.named("inspector-select-panel"))
        documents.show(docs, in: environment)
        documents.isHidden = false
      } else {
        documents.isHidden = true
        documents.clear()
      }
      appendControls(next, in: environment)
      title.text = next.heading
      title.isHidden = next.heading == nil
      invalidateMeasurement()
    }

    private func appendControls(_ next: InspectorHeader, in context: NativeViewContext) {
      if let toggle = next.commands.maximized {
        let zoom = ContentAction(
          next.isMaximized ? "Exit full screen" : "Full screen",
          symbol: next.isMaximized
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          iconOnly: true, in: context
        ) { toggle.value.toggle() }
        commands.append(zoom.named("inspector-full-screen"))
      }
      if context.showsInspectorSheetClose {
        let close = ContentAction(
          "Close right sidebar", symbol: "xmark", iconOnly: true,
          in: context, action: context.dismiss)
        commands.append(close.named("close-inspector-sheet"))
      }
    }

    private func menu(
      _ title: String, _ symbol: String, in context: NativeViewContext,
      items: @escaping @MainActor () -> [UIMenuElement]
    ) -> ContentAction {
      let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context) {}
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { complete in
          MainActor.assumeIsolated { complete(items()) }
        }
      ])
      return button
    }

    private func newSections() -> [UIMenuElement] {
      (model?.commands.openNewSections?() ?? []).map { section in
        UIMenu(
          title: section.title ?? "", options: .displayInline,
          children: section.items.map { item in
            UIAction(
              title: item.title, image: UIImage(systemName: item.systemImage),
              attributes: item.isEnabled ? [] : .disabled
            ) { _ in item.action() }
          })
      }
    }

    private func destinations() -> [UIMenuElement] {
      guard let model, let documents = model.commands.documents else { return [] }
      let commands = model.commands
      return [
        UIMenu(
          title: "Panels", options: .displayInline,
          children: commands.panels.map { panel in
            UIAction(
              title: commands.label(panel), image: UIImage(systemName: panel.systemImage)
            ) { _ in
              commands.select(panel)
            }
          }),
        UIMenu(
          title: "Open Files", options: .displayInline,
          children: documents.tabs.map { tab in
            UIAction(title: tab.detail, state: documents.selected == tab.id ? .on : .off) { _ in
              documents.select(tab.id)
            }
          }),
      ]
    }

    @objc private func pick() {
      let index = tabs.selectedSegmentIndex
      guard let model, model.commands.panels.indices.contains(index) else { return }
      model.commands.select(model.commands.panels[index])
    }

    private func updateSegments(titles: Bool) {
      guard let model, showsTitles != titles else { return }
      showsTitles = titles
      tabs.removeAllSegments()
      for (index, item) in model.commands.panels.enumerated() {
        if titles {
          tabs.insertSegment(withTitle: item.shortTitle, at: index, animated: false)
        } else {
          let image = UIImage(systemName: item.systemImage)
          image?.accessibilityLabel = model.commands.label(item)
          tabs.insertSegment(with: image, at: index, animated: false)
        }
      }
      tabs.selectedSegmentIndex =
        model.selection.flatMap { model.commands.panels.firstIndex(of: $0) } ?? -1
    }

    private var rowHeight: CGFloat {
      max(40, tabs.intrinsicContentSize.height) + 2 * Theme.Spacing.small
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let heading = title.isHidden ? 0 : title.intrinsicContentSize.height + Theme.Spacing.small
      return CGSize(
        width: limit.width ?? 0, height: rowHeight + (documents.isHidden ? 0 : 48) + heading + 1)
    }

    override func arrange(in rect: CGRect) {
      let pad = Theme.Spacing.small
      let width = max(0, rect.width - 2 * pad)
      let actions = min(width, commands.preferredSize(in: .init()).width)
      let available = max(0, width - actions - Theme.Spacing.extraSmall)
      updateSegments(titles: titleWidth <= available)
      let segments = min(available, tabs.intrinsicContentSize.width)
      tabs.place(
        in: CGRect(
          x: rtl ? rect.width - pad - segments : pad,
          y: (rowHeight - tabs.intrinsicContentSize.height) / 2, width: segments,
          height: tabs.intrinsicContentSize.height))
      commands.place(
        in: CGRect(
          x: rtl ? pad : rect.width - pad - actions, y: pad, width: actions,
          height: rowHeight - 2 * pad))
      var top = rowHeight
      if !documents.isHidden {
        documents.place(in: CGRect(x: 0, y: top, width: rect.width, height: 40))
        top += 48
      }
      let margin = Theme.Spacing.large
      title.place(
        in: CGRect(
          x: margin, y: top, width: max(0, rect.width - 2 * margin),
          height: title.intrinsicContentSize.height))
      divider.place(in: CGRect(x: 0, y: rect.maxY - 1, width: rect.width, height: 1))
    }
  }

  // MARK: - MobileInspectorDocumentStrip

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

  // MARK: - MobileInspectorSheet

  extension InspectorChrome {
    /// Reparent the panel only. The conversation, editor and transcript stay in the same viewport.
    func updatePresentation(presented: Bool, compact: Bool) {
      guard presented, window != nil else {
        closeSheet()
        return
      }
      guard compact else {
        closeSheet()
        let view = updatePanel(in: context)
        if view.superview !== self { addSubview(view) }
        return
      }
      var environment = context
      environment.showsInspectorSheetClose = context.hasDeviceHinge
      environment.dismiss = { [weak self] in self?.model.isPresented.value = false }
      let view = updatePanel(in: environment)
      if let sheet {
        sheet.panel.content = view
        return
      }
      guard let presenter = containingController ?? window?.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return }
      let sheet = InspectorSheet()
      self.sheet = sheet
      sheet.modalPresentationStyle = .pageSheet
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      sheet.sheetPresentationController?.prefersGrabberVisible = true
      sheet.presentationController?.delegate = sheet
      sheet.panel.content = view
      sheet.didDismiss = { [weak self, weak sheet] in
        guard let self, self.sheet === sheet else { return }
        self.sheet = nil
        self.model.isPresented.value = false
      }
      presenter.present(sheet, animated: !context.accessibilityReduceMotion)
    }

    private func closeSheet() {
      guard let sheet else { return }
      self.sheet = nil
      sheet.didDismiss = nil
      sheet.panel.content = nil
      sheet.dismiss(animated: false)
    }
  }

  final class InspectorSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
    let panel = NativeSlot(frame: .zero)
    var didDismiss: (() -> Void)?

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.addSubview(panel)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      panel.place(in: view.safeAreaLayoutGuide.layoutFrame)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      didDismiss?()
    }
  }

  // MARK: - MobileInspectorContentCell

  final class MobileInspectorContentCell: UITableViewCell {
    private let slot = NativeSlot(frame: .zero)
    var content: NativeView? { slot.content }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      contentView.addSubview(slot)
      slot.sizeDidChange = { [weak self] in self?.contentView.invalidateIntrinsicContentSize() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ view: NativeView?) { slot.content = view }

    override func layoutSubviews() {
      super.layoutSubviews()
      slot.place(in: contentView.bounds)
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      let height = slot.preferredSize(in: .init(width: targetSize.width)).height
      return CGSize(width: targetSize.width, height: ceil(height))
    }
  }
#endif
