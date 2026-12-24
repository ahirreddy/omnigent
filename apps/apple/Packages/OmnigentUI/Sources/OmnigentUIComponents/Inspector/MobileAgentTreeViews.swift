#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileAgentGraph: NativeControlConfiguration {
    let state: AgentTreeState
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobileAgentGraphView
    func makeControl(context: Context) -> MobileAgentGraphView { MobileAgentGraphView() }

    func refresh(_ view: MobileAgentGraphView, context: Context) {
      view.show(state, style: AgentGraphCardStyle(context.environment), open: open)
    }
  }

  final class MobileAgentGraphView: UIView, UIScrollViewDelegate {
    let scroll = UIScrollView()
    private let canvas = UIView()
    private let connectors = AgentGraphConnectors()
    private let zoomControls = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private var cards: [String: MobileGraphButton] = [:]
    private var visible: [String: MobileGraphFace] = [:]
    private var spare: [MobileGraphFace] = []
    private var geometry = AgentGraphGeometry([])
    private var state: AgentTreeState?
    private var style: AgentGraphCardStyle?
    private var open: (@MainActor (String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityLabel = "Agents graph"
      accessibilityContainerType = .semanticGroup
      scroll.delegate = self
      scroll.minimumZoomScale = AgentGraphGeometry.Zoom.minimum
      scroll.maximumZoomScale = AgentGraphGeometry.Zoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(canvas)
      addSubview(scroll)
      connectors.isUserInteractionEnabled = false
      connectors.isAccessibilityElement = false
      connectors.isOpaque = false
      canvas.addSubview(connectors)
      configureZoom()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureZoom() {
      let stack = UIStackView()
      stack.axis = .vertical
      stack.distribution = .fillEqually
      stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      zoomControls.contentView.addSubview(stack)
      zoomControls.layer.cornerRadius = Theme.Radius.small
      zoomControls.clipsToBounds = true
      addSubview(zoomControls)
      func add(_ title: String, _ symbol: String, change: @escaping (CGFloat) -> CGFloat) {
        let button = UIButton(
          type: .system,
          primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            scroll.setZoomScale(change(scroll.zoomScale), animated: false)
          })
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = .secondaryLabel
        button.accessibilityLabel = title
        stack.addArrangedSubview(button)
      }
      add("Zoom in", "plus.magnifyingglass", change: AgentGraphGeometry.Zoom.larger)
      add("Zoom out", "minus.magnifyingglass", change: AgentGraphGeometry.Zoom.smaller)
      add("Actual size", "1.magnifyingglass") { _ in 1 }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      scroll.frame = bounds
      let safe = bounds.inset(by: safeAreaInsets)
      let width: CGFloat = 44
      let inset = Theme.Spacing.small
      let left = effectiveUserInterfaceLayoutDirection == .rightToLeft
      zoomControls.frame = CGRect(
        x: left ? safe.minX + inset : safe.maxX - width - inset,
        y: safe.maxY - 3 * width - inset, width: width, height: 3 * width)
      updateVisible()
    }

    func show(
      _ state: AgentTreeState, style: AgentGraphCardStyle, open: (@MainActor (String) -> Void)?
    ) {
      let actionChanged = (self.open != nil) != (open != nil)
      self.open = open
      guard state != self.state || style != self.style || actionChanged else { return }
      let topologyChanged =
        self.state.map { !AgentGraphGeometry.sameTopology($0.nodes, state.nodes) } ?? true
      let edgesChanged =
        topologyChanged
        || self.state?.nodes.elementsEqual(state.nodes) {
          ($0.activity == .working) == ($1.activity == .working)
        } != true
      self.state = state
      self.style = style
      if topologyChanged { placeCards(state.nodes) }
      for node in state.nodes {
        cards[node.id]?.update(node, current: state.currentID == node.id, canOpen: open != nil)
      }
      connectors.nodes = state.nodes
      if edgesChanged { connectors.setNeedsDisplay() }
      updateVisible()
    }

    private func placeCards(_ nodes: [AgentTreeNode]) {
      geometry = AgentGraphGeometry(nodes)
      connectors.geometry = geometry
      for (id, card) in cards where geometry.frames[id] == nil {
        recycle(id)
        card.removeFromSuperview()
        cards.removeValue(forKey: id)
      }
      for node in nodes {
        guard let frame = geometry.frames[node.id] else { continue }
        let button = cards[node.id] ?? MobileGraphButton()
        if cards[node.id] == nil {
          button.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
          button.reveal = { [weak self, weak button] in
            guard let self, let button else { return }
            scroll.scrollRectToVisible(button.convert(button.bounds, to: scroll), animated: false)
          }
          cards[node.id] = button
          canvas.addSubview(button)
        }
        button.frame = frame
      }
      canvas.bounds.size = geometry.size
      let size = CGSize(
        width: geometry.size.width * scroll.zoomScale,
        height: geometry.size.height * scroll.zoomScale)
      canvas.center = CGPoint(x: size.width / 2, y: size.height / 2)
      scroll.contentSize = size
    }

    @objc private func activate(_ sender: MobileGraphButton) {
      if let id = sender.node?.id { open?(id) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { updateVisible() }

    private func updateVisible() {
      guard let style else { return }
      let viewport = scroll.convert(scroll.bounds, to: canvas).intersection(canvas.bounds)
      guard !viewport.isNull else { return }
      if connectors.frame != viewport {
        connectors.frame = viewport
        connectors.bounds = viewport
        connectors.setNeedsDisplay()
      }
      for id in visible.keys where cards[id]?.frame.intersects(viewport) != true { recycle(id) }
      for (id, button) in cards where button.frame.intersects(viewport) {
        guard let node = button.node else { continue }
        let face = visible[id] ?? spare.popLast() ?? MobileGraphFace()
        if visible[id] == nil {
          visible[id] = face
          face.frame = button.bounds
          button.addSubview(face)
        }
        face.show(node, current: button.isSelected, enabled: button.isEnabled, style: style)
      }
    }

    private func recycle(_ id: String) {
      guard let face = visible.removeValue(forKey: id) else { return }
      face.removeFromSuperview()
      face.stopActivity()
      spare.append(face)
    }
  }

  private final class AgentGraphConnectors: UIView {
    var geometry = AgentGraphGeometry([])
    var nodes: [AgentTreeNode] = []

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      geometry.drawEdges(
        in: context, dirtyRect: rect, nodes: nodes, color: UIColor.secondaryLabel.cgColor)
    }
  }

  final class MobileGraphButton: UIButton {
    private(set) var node: AgentTreeNode?
    var reveal: (() -> Void)?

    func update(_ node: AgentTreeNode, current: Bool, canOpen: Bool) {
      guard self.node != node || isSelected != current || isEnabled != canOpen else { return }
      self.node = node
      isSelected = current
      isEnabled = canOpen
      isAccessibilityElement = true
      accessibilityIdentifier = "agent-graph.\(node.id)"
      accessibilityLabel = node.accessibilityLabel
      accessibilityValue = node.rowAccessibilityValue
      accessibilityHint = node.statusHelp
    }

    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      reveal?()
    }
  }

  // MARK: - MobileGraphFace

  /// A visible graph card. Its button stays available to accessibility as this face is recycled.
  final class MobileGraphFace: UIView {
    private let identity = UIImageView()
    private let name = UILabel()
    private let cost = UILabel()
    private let marker = UIImageView()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let preview = UILabel()
    private let status = UILabel()
    private var node: AgentTreeNode?
    private var style: AgentGraphCardStyle?
    private var current = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityElementsHidden = true
      isUserInteractionEnabled = false
      backgroundColor = .systemBackground
      layer.cornerRadius = Theme.Radius.small
      layer.cornerCurve = .continuous
      for view in [identity, name, cost, marker, busy, preview, status] { addSubview(view) }
      for label in [name, cost, preview, status] {
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
      }
      name.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
        for: .systemFont(ofSize: 15, weight: .medium))
      for label in [preview, status] {
        label.font = .preferredFont(forTextStyle: .caption2)
        label.textColor = .secondaryLabel
      }
      cost.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
      cost.textColor = .secondaryLabel
      marker.contentMode = .center
      marker.layer.cornerRadius = 5
      identity.contentMode = .scaleAspectFit
      busy.hidesWhenStopped = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ node: AgentTreeNode, current: Bool, enabled: Bool, style: AgentGraphCardStyle) {
      alpha = enabled ? 1 : 0.5
      guard self.node != node || self.style != style || self.current != current else { return }
      self.node = node
      self.style = style
      self.current = current
      name.text = node.name
      preview.text = node.preview
      status.text = node.isSettled ? nil : node.statusLabel
      cost.text = node.costLabel
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.cell.scheme, scale: style.cell.scale
        ).image()
      } else {
        identity.image = UIImage(systemName: node.role.systemImage)
        identity.tintColor = .secondaryLabel
      }
      let tint = style.cell.tint(node.activity)
      marker.tintColor = tint
      marker.backgroundColor = tint.withAlphaComponent(0.15)
      let working = node.activity == .working || node.activity == .launching
      marker.image =
        working
        ? nil
        : UIImage(
          systemName: node.activity.tileSymbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
      if working { busy.startAnimating() } else { busy.stopAnimating() }
      layer.borderWidth = current ? 2 : 1
      layer.borderColor = style.outline(node.activity).resolvedColor(with: traitCollection).cgColor
      setNeedsLayout()
    }

    func stopActivity() {
      busy.stopAnimating()
      node = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let inset = Theme.Spacing.small
      let available = max(0, bounds.width - 2 * inset)
      let captionHeight = max(1, preview.font.lineHeight.rounded(.up))
      let titleHeight = max(18, name.font.lineHeight.rounded(.up))
      let lines = (preview.text == nil ? 0 : 1) + (status.text == nil ? 0 : 1)
      let top = max(0, (bounds.height - titleHeight - CGFloat(lines) * captionHeight) / 2)
      let header = CGRect(x: inset, y: top, width: available, height: titleHeight)
      identity.frame = directed(CGRect(x: header.minX, y: header.midY - 8, width: 16, height: 16))
      marker.frame = directed(
        CGRect(x: header.maxX - 18, y: header.midY - 9, width: 18, height: 18))
      busy.center = marker.center
      let start = header.minX + 16 + Theme.Spacing.extraSmall
      let end = header.maxX - 18 - Theme.Spacing.extraSmall
      let costWidth = max(0, min(end - start, cost.intrinsicContentSize.width))
      cost.frame = directed(
        CGRect(x: end - costWidth, y: top, width: costWidth, height: titleHeight))
      name.frame = directed(
        CGRect(
          x: start, y: top,
          width: max(0, end - start - costWidth - (costWidth > 0 ? Theme.Spacing.extraSmall : 0)),
          height: titleHeight))
      preview.frame = CGRect(x: inset, y: header.maxY, width: available, height: captionHeight)
      status.frame = preview.frame.offsetBy(dx: 0, dy: preview.text == nil ? 0 : captionHeight)
    }

    private func directed(_ rect: CGRect) -> CGRect {
      guard effectiveUserInterfaceLayoutDirection == .rightToLeft else { return rect }
      return CGRect(
        x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }
  }

  // MARK: - MobileAgentTreeCell

  final class MobileAgentTreeCell: UITableViewCell {
    private let fold = UIButton(type: .system)
    private let tile = UIView()
    private let status = UIImageView()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let rootBusy = UIActivityIndicatorView(style: .medium)
    private let identity = UIImageView()
    private let name = UILabel()
    private let preview = UILabel()
    private let model = UILabel()
    private let cost = UILabel()
    private let header = UIStackView()
    private let metadata = UIStackView()
    private var node: AgentTreeNode?
    private var current = false
    private var canOpen = false
    var open: ((String) -> Void)?
    var toggle: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      fold.addTarget(self, action: #selector(foldChildren), for: .touchUpInside)
      fold.tintColor = .secondaryLabel
      fold.setPreferredSymbolConfiguration(.init(textStyle: .caption2), forImageIn: .normal)
      tile.layer.cornerRadius = 6
      status.contentMode = .center
      identity.contentMode = .scaleAspectFit
      for view in [status, busy] {
        tile.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          view.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
          view.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
      }
      for label in [name, preview, model, cost] {
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
      }
      preview.font = .preferredFont(forTextStyle: .caption1)
      model.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 11, weight: .regular))
      cost.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
      for label in [preview, model, cost] { label.textColor = .secondaryLabel }
      assembleRow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func assembleRow() {
      let title = UIStackView(arrangedSubviews: [identity, name, rootBusy])
      title.spacing = 4
      title.alignment = .center
      metadata.addArrangedSubview(model)
      metadata.addArrangedSubview(cost)
      metadata.alignment = .center
      metadata.spacing = 6
      header.addArrangedSubview(title)
      header.addArrangedSubview(metadata)
      header.alignment = .center
      header.spacing = 6
      let text = UIStackView(arrangedSubviews: [header, preview])
      text.axis = .vertical
      text.spacing = 3
      let row = UIStackView(arrangedSubviews: [fold, tile, text])
      row.alignment = .center
      row.spacing = 6
      row.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(row)
      let margin = contentView.layoutMarginsGuide
      let widths = [
        fold.widthAnchor.constraint(equalToConstant: 44),
        tile.widthAnchor.constraint(equalToConstant: 22),
      ]
      for width in widths { width.priority = .defaultHigh }
      NSLayoutConstraint.activate(
        widths + [
          row.topAnchor.constraint(equalTo: margin.topAnchor),
          row.bottomAnchor.constraint(equalTo: margin.bottomAnchor),
          row.leadingAnchor.constraint(equalTo: margin.leadingAnchor),
          row.trailingAnchor.constraint(equalTo: margin.trailingAnchor),
          fold.heightAnchor.constraint(equalToConstant: 44),
          tile.heightAnchor.constraint(equalToConstant: 22),
          identity.widthAnchor.constraint(equalToConstant: 16),
          identity.heightAnchor.constraint(equalToConstant: 16),
          contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
      metadata.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      cost.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func show(
      _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
      style: AgentTreeCellStyle
    ) {
      self.node = node
      self.current = current
      self.canOpen = canOpen
      let root = node.depth == 0
      name.text = node.name
      name.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
        for: .systemFont(ofSize: 16, weight: root ? .semibold : .regular),
        compatibleWith: traitCollection)
      preview.text = node.preview
      preview.isHidden = node.preview == nil
      model.text = node.routedModel
      model.isHidden = node.routedModel == nil
      cost.text = node.costLabel
      cost.isHidden = node.costLabel == nil
      metadata.isHidden = model.isHidden && cost.isHidden
      tile.isHidden = root
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.scheme, scale: style.scale
        ).image()
      } else {
        identity.image = UIImage(systemName: node.role.systemImage)
        identity.tintColor = .secondaryLabel
      }
      let tint = style.tint(node.activity)
      tile.backgroundColor = tint.withAlphaComponent(0.15)
      status.tintColor = tint
      status.image = UIImage(
        systemName: node.activity.tileSymbol,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
      status.isHidden = node.showsActivitySpinner
      if node.showsActivitySpinner && !root { busy.startAnimating() } else { busy.stopAnimating() }
      if node.showsActivitySpinner && root {
        rootBusy.startAnimating()
      } else {
        rootBusy.stopAnimating()
      }
      fold.isHidden = root
      fold.isUserInteractionEnabled = node.canFold
      fold.setImage(
        node.canFold ? UIImage(systemName: collapsed ? "chevron.forward" : "chevron.down") : nil,
        for: .normal)
      fold.accessibilityIdentifier = "agents.fold-\(node.id)"
      contentView.alpha = node.isSettled && !current ? 0.6 : 1
      var background = UIBackgroundConfiguration.clear()
      background.backgroundColor = current ? .secondarySystemFill : .clear
      background.cornerRadius = 6
      backgroundConfiguration = background
      configureAccessibility(node, collapsed: collapsed)
      setNeedsLayout()
    }

    private func configureAccessibility(_ node: AgentTreeNode, collapsed: Bool) {
      accessibilityIdentifier = node.rowIdentifier
      accessibilityLabel = node.accessibilityLabel
      accessibilityValue = node.rowAccessibilityValue
      accessibilityTraits = [.button]
      if current { accessibilityTraits.insert(.selected) }
      if !canOpen && !node.canFold { accessibilityTraits.insert(.notEnabled) }
      let label = node.foldLabel(collapsed: collapsed)
      fold.accessibilityLabel = label
      accessibilityCustomActions =
        node.canFold
        ? [
          UIAccessibilityCustomAction(name: label) { [weak self] _ in
            guard let self else { return false }
            foldChildren()
            return true
          }
        ] : nil
    }

    override func layoutSubviews() {
      adapt(to: bounds.width)
      super.layoutSubviews()
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      if horizontal == .required { adapt(to: targetSize.width) }
      return super.systemLayoutSizeFitting(
        targetSize, withHorizontalFittingPriority: horizontal,
        verticalFittingPriority: vertical)
    }

    private func adapt(to width: CGFloat) {
      let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let narrow = width < 470 || large
      let headingAxis: NSLayoutConstraint.Axis = narrow ? .vertical : .horizontal
      let detailAxis: NSLayoutConstraint.Axis = large ? .vertical : .horizontal
      if header.axis != headingAxis {
        header.axis = headingAxis
        header.alignment = narrow ? .leading : .center
      }
      if metadata.axis != detailAxis {
        metadata.axis = detailAxis
        metadata.alignment = large ? .leading : .center
      }
      let lines = large ? 0 : 2
      if preview.numberOfLines != lines { preview.numberOfLines = lines }
      let depth = CGFloat(max(0, (node?.depth ?? 0) - 1))
      let indent = min(depth * Theme.Spacing.large, max(0, width * 0.2))
      let margins = NSDirectionalEdgeInsets(top: 5, leading: 8 + indent, bottom: 5, trailing: 10)
      if contentView.directionalLayoutMargins != margins {
        contentView.directionalLayoutMargins = margins
      }
    }

    override func accessibilityActivate() -> Bool {
      guard let node else { return false }
      if canOpen {
        if !current { open?(node.id) }
        return true
      }
      if node.canFold {
        foldChildren()
        return true
      }
      return false
    }

    @objc private func foldChildren() {
      if let node, node.canFold { toggle?(node.id) }
    }
  }
#endif
