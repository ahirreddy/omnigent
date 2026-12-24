public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Only an open tool intercepts page input. A status notice alone always lets clicks through.
public final class BrowserDesignOverlay: NativeLayoutView {
  private let model: BrowserTabModel
  private let navigation = NativeObservation()
  private let mode = NativeObservation()
  private let notices = NativeObservation()
  private var active: BrowserToolLayer?
  private var notice: BrowserDesignNoticeView?
  private var expiration: Task<Void, Never>?

  /// Follows the tab's active page and design tools.
  public init(model: BrowserTabModel) {
    self.model = model
    super.init(frame: .zero)
    let tools = model.designTools
    var url = model.url
    var loading = model.isLoading
    var zoom = model.zoomFactor
    navigation.observe {
      if url != model.url {
        url = model.url
        tools.pageMayHaveChanged()
      }
      if loading != model.isLoading {
        loading = model.isLoading
        if loading { tools.pageStartedLoading() }
      }
      if zoom != model.zoomFactor {
        zoom = model.zoomFactor
        Task { await tools.refreshViewport() }
      }
    }
    mode.bind {
      tools.tool
    } update: { [weak self] in
      self?.show($0)
    }
    notices.bind {
      tools.notice
    } update: { [weak self] in
      self?.showNotice($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func show(_ tool: BrowserDesignTool?) {
    active?.input.releaseFocus()
    active?.removeFromSuperview()
    switch tool {
    case .annotate: active = BrowserAnnotateLayer(model: model)
    case .draw: active = BrowserDrawLayer(model: model)
    case nil: active = nil
    }
    if let active, let tool {
      active.identify("browser.design.\(tool.rawValue)Layer")
      addSubview(active)
    }
    requestLayout()
  }

  private func showNotice(_ value: BrowserDesignNotice?) {
    expiration?.cancel()
    notice?.removeFromSuperview()
    notice = value.map(BrowserDesignNoticeView.init)
    guard let notice, let value else { return }
    addSubview(notice)
    requestLayout()
    expiration = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(value.isError ? 8 : 5)) } catch { return }
      self?.model.designTools.dismiss(value)
    }
  }

  /// Keeps the tool's coordinate system aligned with the engine.
  public override func arrange(in rect: CGRect) {
    active?.place(in: rect)
    if let notice {
      let size = notice.contentSizeThatFits(width: max(1, rect.width - 24))
      notice.frame = CGRect(
        x: floor(rect.midX - size.width / 2), y: max(0, rect.maxY - size.height - 12),
        width: size.width, height: size.height)
    }
  }

  #if os(macOS)
    /// An idle overlay has no hit target.
    public override func hitTest(_ point: NSPoint) -> NSView? {
      active == nil ? nil : super.hitTest(point)
    }
  #else
    /// An idle overlay has no hit target.
    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      active != nil && super.point(inside: point, with: event)
    }
  #endif
}

class BrowserToolLayer: NativeLayoutView {
  let input = BrowserDesignInputLayer(frame: .zero)
  let tools: BrowserDesignTools
  let state = NativeObservation()

  init(model: BrowserTabModel) {
    tools = model.designTools
    super.init(frame: .zero)
    addSubview(input)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

/// Element coordinates are viewport fractions, independent of zoom or backing scale.
final class BrowserAnnotateLayer: BrowserToolLayer {
  private let hint: BrowserDesignPickHint
  private let outline = BrowserDesignOutline(frame: .zero)
  private let request = BrowserDesignPopover()

  override init(model: BrowserTabModel) {
    hint = BrowserDesignPickHint(close: model.designTools.close)
    super.init(model: model)
    addSubview(outline)
    addSubview(hint)
    input.handlers = BrowserDesignInputHandlers(
      move: { [weak self] point in
        guard let self, let fraction = fraction(point) else { return }
        Task { [tools] in await tools.hover(at: fraction) }
      },
      press: { [weak self] point in self?.press(point) },
      escape: tools.close)
    state.observe { [weak self] in
      guard let self else { return }
      let picked = tools.picked
      input.configure(model: model, aims: picked == nil, scrolls: picked == nil)
      hint.isHidden = picked != nil
      outline.apply(hit: picked?.hit ?? tools.hover, picked: picked != nil)
      if picked == nil { request.close() }
      requestLayout()
    }
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.requestLayout() } else { self?.request.close() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func fraction(_ point: CGPoint) -> CGPoint? {
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    return CGPoint(x: point.x / bounds.width, y: point.y / bounds.height)
  }

  private func press(_ point: CGPoint) {
    if tools.picked != nil {
      tools.unpick()
      return
    }
    guard let fraction = fraction(point) else { return }
    Task { [tools] in await tools.pick(at: fraction) }
  }

  override func arrange(in rect: CGRect) {
    input.place(in: rect)
    outline.place(in: rect)
    let size = hint.contentSizeThatFits(width: max(1, rect.width - 24))
    hint.frame = CGRect(
      x: floor(rect.midX - size.width / 2), y: 12, width: size.width, height: size.height)
    guard let hit = tools.picked?.hit, window != nil, !rect.isEmpty else { return }
    let anchor = hit.rect(in: rect.size)
    if request.isPresented {
      request.reposition(anchor)
    } else {
      let card = BrowserAnnotateRequestCard(tools: tools)
      request.present(
        card, from: self, anchor: anchor, size: CGSize(width: 320, height: 188),
        above: anchor.midY > rect.height * 0.6, focus: card.request.editor
      ) { [tools] in
        if !tools.isPreparing { tools.unpick() }
      }
    }
  }
}

final class BrowserAnnotateRequestCard: NativeLayoutView {
  private let element = BrowserLabel.browserLabel("", secondary: true)
  private let icon = BrowserImageView()
  let request = BrowserTextEditor("What should change?", identifier: "browser.design.request")
  private let cancel = BrowserButton("Cancel")
  private let send = BrowserButton(
    "Send to Agent", identifier: "browser.design.send", style: .primary)
  private let observation = NativeObservation()

  init(tools: BrowserDesignTools) {
    super.init(frame: .zero)
    for child in [icon, element, request, cancel, send] as [BrowserPlatformView] {
      addSubview(child)
    }
    let symbol = BrowserDesignTool.annotate.systemImage
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      cancel.keyEquivalent = "\u{1b}"
      send.keyEquivalent = "\r"
    #else
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
      backgroundColor = .systemBackground
    #endif
    element.font = .preferredFont(forTextStyle: .callout)
    cancel.pressed = tools.close
    send.pressed = { Task { await tools.sendAnnotation() } }
    request.changed = { tools.request = $0 }
    observation.observe { [weak self] in
      guard let self else { return }
      element.browserText = tools.picked?.hit.element.shortName ?? ""
      if request.text != tools.request { request.text = tools.request }
      request.editor.isEditable = !tools.isPreparing
      send.setLabel(tools.isPreparing ? "Sending…" : "Send to Agent")
      send.isEnabled = tools.annotationBlocked == nil
      send.browserHelp(tools.annotationBlocked ?? "Send this request to the session's agent")
      requestLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect.insetBy(dx: 14, dy: 14)
      let height: CGFloat = 28
    #else
      let body = rect.inset(by: safeAreaInsets).insetBy(dx: 14, dy: 14)
      let height: CGFloat = 44
    #endif
    let rtl = isLayoutRightToLeft
    icon.frame = CGRect(x: rtl ? body.maxX - 18 : body.minX, y: body.minY, width: 18, height: 18)
    element.frame = CGRect(
      x: rtl ? body.minX : body.minX + 24, y: body.minY,
      width: max(0, body.width - 24), height: element.intrinsicContentSize.height)
    let width = min(body.width * 0.6, max(100, ceil(send.intrinsicContentSize.width) + 4))
    let top = max(icon.frame.maxY, element.frame.maxY) + 10
    let bottom = min(body.maxY - height, top + 130)
    request.frame = CGRect(
      x: body.minX, y: top, width: body.width, height: max(0, bottom - top - 10))
    send.frame = CGRect(
      x: rtl ? body.minX : body.maxX - width, y: bottom, width: width, height: height)
    cancel.frame = CGRect(
      x: rtl ? send.frame.maxX + 8 : send.frame.minX - 88, y: bottom, width: 80, height: height)
  }
}

/// An outlined hit target with an accessible name. Input goes to the layer underneath.
final class BrowserDesignOutline: NativeLayoutView {
  private let marker = BrowserPlatformView()
  private let badge = BrowserPlatformView()
  private let title = BrowserLabel.browserLabel("")
  private var hit: BrowserDesignHit?
  private var picked = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("browser.design.outline")
    addSubview(marker)
    addSubview(badge)
    badge.addSubview(title)
    title.textColor = .white
    title.font = .systemFont(ofSize: 12, weight: .medium)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      marker.wantsLayer = true
      badge.wantsLayer = true
    #else
      isAccessibilityElement = true
      isUserInteractionEnabled = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(hit: BrowserDesignHit?, picked: Bool) {
    self.hit = hit
    self.picked = picked
    isHidden = hit == nil
    guard let hit else { return }
    title.browserText = hit.element.shortName
    let label = "\(picked ? "Picked" : "Pointing at") \(hit.element.shortName)"
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
    requestLayout()
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func arrange(in rect: CGRect) {
    guard let hit else { return }
    let target = hit.rect(in: rect.size)
    #if os(macOS)
      guard let border = marker.layer, let fill = badge.layer else { return }
      let accent = NSColor.controlAccentColor
    #else
      let border = marker.layer
      let fill = badge.layer
      let accent = tintColor ?? UIColor.tintColor
    #endif
    border.backgroundColor = accent.withAlphaComponent(picked ? 0.06 : 0.12).cgColor
    border.borderColor = accent.cgColor
    border.borderWidth = 2
    border.cornerRadius = 4
    fill.backgroundColor = accent.cgColor
    fill.cornerRadius = 4
    marker.frame = CGRect(
      x: target.minX, y: target.minY, width: max(target.width, 2), height: max(target.height, 2))
    let width = min(rect.width, 260, ceil(title.intrinsicContentSize.width) + 12)
    badge.frame = CGRect(
      x: max(0, min(target.minX, rect.width - width)),
      y: target.minY >= 24 ? target.minY - 22 : target.minY + 4, width: width, height: 20)
    title.frame = badge.bounds.insetBy(dx: 6, dy: 2)
  }
}

class BrowserDesignBar: NativeLayoutView {
  #if os(macOS)
    private let material = NSVisualEffectView()
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.masksToBounds = true
      material.layer?.borderWidth = 1
    #else
      material.clipsToBounds = true
      material.layer.borderWidth = 1
    #endif
    addSubview(material)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  static func closeButton(_ tool: BrowserDesignTool, close: @escaping () -> Void) -> BrowserButton {
    let title = "Close \(tool.title)"
    #if os(macOS)
      return BrowserButton(
        title, icon: "xmark.circle.fill", identifier: "browser.design.close", style: .plain,
        action: close)
    #else
      let button = BrowserButton(
        "Done", identifier: "browser.design.close", style: .plain, action: close)
      button.accessibilityLabel = title
      button.configuration?.contentInsets = .zero
      return button
    #endif
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    let radius = rect.height > 64 ? 20 : rect.height / 2
    #if os(macOS)
      material.layer?.cornerRadius = radius
      material.layer?.borderColor = NSColor.separatorColor.cgColor
    #else
      material.layer.cornerRadius = radius
      material.layer.borderColor = UIColor.separator.cgColor
    #endif
  }
}

final class BrowserDesignPickHint: BrowserDesignBar {
  private let row = NativeStack(
    .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 6))

  init(close: @escaping () -> Void) {
    super.init(frame: .zero)
    let icon = BrowserImageView()
    let symbol = BrowserDesignTool.annotate.systemImage
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      let label = BrowserLabel.browserLabel("Pick an element to change")
    #else
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
      let label = BrowserLabel.browserLabel("Tap an element to change")
    #endif
    label.font = .preferredFont(forTextStyle: .callout)
    row.append(icon, fixed: 18)
    row.append(label)
    #if os(macOS)
      let escape = BrowserLabel.browserLabel("esc", secondary: true)
      escape.setAccessibilityElement(false)
      escape.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      row.append(escape)
    #endif
    row.append(Self.closeButton(.annotate, close: close))
    addSubview(row)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = row.intrinsicContentSize
    #if os(macOS)
      let height: CGFloat = 34
    #else
      let height: CGFloat = 52
    #endif
    return CGSize(
      width: min(limit.width ?? size.width, size.width), height: max(size.height, height))
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    row.place(in: rect)
  }
}

final class BrowserDesignNoticeView: BrowserDesignBar {
  private let icon = BrowserImageView()
  private let label: BrowserLabel

  init(notice: BrowserDesignNotice) {
    label = BrowserLabel.browserLabel(notice.message, lines: 3)
    super.init(frame: .zero)
    identify("browser.design.notice")
    let symbol = notice.isError ? "exclamationmark.triangle.fill" : "paperplane.fill"
    label.font = .preferredFont(forTextStyle: .callout)
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = notice.isError ? .systemOrange : .controlAccentColor
    #else
      isUserInteractionEnabled = false
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
      icon.tintColor = notice.isError ? .systemOrange : .tintColor
    #endif
    addSubview(icon)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 600, ceil(label.intrinsicContentSize.width) + 50)
    let size = label.contentSizeThatFits(width: max(1, width - 50))
    return CGSize(width: width, height: max(34, size.height + 16))
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    icon.frame = CGRect(
      x: isLayoutRightToLeft ? rect.width - 30 : 12, y: rect.midY - 9, width: 18, height: 18)
    label.frame = CGRect(
      x: isLayoutRightToLeft ? 12 : 38, y: 8, width: max(1, rect.width - 50),
      height: rect.height - 16)
  }
}

/// Popovers for the color palette and annotation editor. Only the latter adapts to a phone sheet.
final class BrowserDesignPopover: NSObject {
  #if os(macOS)
    private var popover: NSPopover?
    var isPresented: Bool { popover != nil }
  #else
    private var controller: UIViewController?
    var isPresented: Bool { controller != nil }
  #endif
  private var dismissed: (() -> Void)?

  func present(
    _ content: BrowserPlatformView, from source: BrowserPlatformView, anchor: CGRect, size: CGSize,
    above: Bool, focus: BrowserPlatformView? = nil, dismissed: (() -> Void)? = nil
  ) {
    guard !isPresented, source.window != nil else { return }
    self.dismissed = dismissed
    let controller = NativeViewController()
    content.frame = CGRect(origin: .zero, size: size)
    controller.view = content
    controller.preferredContentSize = size
    #if os(macOS)
      let popover = NSPopover()
      self.popover = popover
      popover.behavior = .transient
      popover.contentViewController = controller
      popover.delegate = self
      popover.show(relativeTo: anchor, of: source, preferredEdge: above ? .minY : .maxY)
      if let focus { content.window?.makeFirstResponder(focus) }
    #else
      guard let presenter = BrowserSheets.presenter(of: source) else { return }
      self.controller = controller
      if focus != nil && source.traitCollection.horizontalSizeClass == .compact {
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = [.medium()]
        controller.sheetPresentationController?.delegate = self
      } else {
        controller.modalPresentationStyle = .popover
        let popover = controller.popoverPresentationController
        popover?.sourceView = source
        popover?.sourceRect = anchor
        popover?.permittedArrowDirections = above ? .down : .up
        popover?.delegate = self
      }
      presenter.present(controller, animated: true) { focus?.becomeFirstResponder() }
    #endif
  }

  func reposition(_ anchor: CGRect) {
    #if os(macOS)
      if popover?.positioningRect != anchor { popover?.positioningRect = anchor }
    #else
      let popover = controller?.popoverPresentationController
      if popover?.sourceRect != anchor { popover?.sourceRect = anchor }
    #endif
  }

  func close() {
    dismissed = nil
    #if os(macOS)
      popover?.delegate = nil
      popover?.close()
      popover = nil
    #else
      controller?.dismiss(animated: true)
      controller = nil
    #endif
  }

  private func completed() {
    let action = dismissed
    dismissed = nil
    action?()
  }
}

#if os(macOS)
  extension BrowserDesignPopover: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
      popover = nil
      completed()
    }
  }
#else
  extension BrowserDesignPopover: UIPopoverPresentationControllerDelegate,
    UISheetPresentationControllerDelegate
  {
    func adaptivePresentationStyle(for controller: UIPresentationController)
      -> UIModalPresentationStyle
    { .none }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      guard presentationController.presentedViewController === controller else { return }
      controller = nil
      completed()
    }
  }
#endif

final class BrowserDesignToolButtons: NativeLayoutView {
  private let observation = NativeObservation()
  private let buttons: [BrowserButton]

  init(tools: BrowserDesignTools) {
    buttons = BrowserDesignTool.allCases.map { tool in
      let button = BrowserButton(
        tool.title, icon: tool.systemImage,
        identifier: "browser.design.\(tool.rawValue)", style: .plain
      ) { tools.toggle(tool) }
      #if os(macOS)
        button.toolTip = tool.help
        button.setButtonType(.pushOnPushOff)
      #else
        button.accessibilityHint = tool.help
      #endif
      return button
    }
    super.init(frame: .zero)
    for button in buttons { addSubview(button) }
    observation.bind {
      tools.tool
    } update: { [weak self] selected in
      guard let self else { return }
      for (button, tool) in zip(buttons, BrowserDesignTool.allCases) {
        #if os(macOS)
          button.state = selected == tool ? .on : .off
          button.contentTintColor = selected == tool ? .controlAccentColor : .labelColor
        #else
          button.isSelected = selected == tool
          button.configuration?.baseForegroundColor = selected == tool ? .tintColor : .label
        #endif
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    let width = rect.width / CGFloat(max(1, buttons.count))
    for (index, button) in buttons.enumerated() {
      let slot = isLayoutRightToLeft ? buttons.count - index - 1 : index
      button.frame = CGRect(x: CGFloat(slot) * width, y: 0, width: width, height: rect.height)
    }
  }
}

extension BrowserDesignTool {
  /// The toolbar button's tooltip.
  var help: String {
    switch self {
    case .annotate: "Annotate: pick an element on the page and say what should change"
    case .draw: "Draw: mark up the page and send a screenshot to the agent"
    }
  }
}
