#if os(iOS)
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
#endif
