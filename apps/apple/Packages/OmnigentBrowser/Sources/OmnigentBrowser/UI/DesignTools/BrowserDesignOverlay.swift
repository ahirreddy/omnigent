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
    mode.bind { tools.tool } update: { [weak self] in self?.show($0) }
    notices.bind { tools.notice } update: { [weak self] in self?.showNotice($0) }
  }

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
      notice.place(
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
    hint.place(x: floor(rect.midX - size.width / 2), y: 12, width: size.width, height: size.height)
    guard let hit = tools.picked?.hit, isAttachedToWindow, !rect.isEmpty else { return }
    let anchor = hit.rect(in: rect.size)
    if request.isPresented {
      request.reposition(anchor)
    } else {
      let card = BrowserAnnotateRequestCard(tools: tools)
      request.present(
        card, from: self, anchor: anchor, size: CGSize(width: 320, height: 188),
        above: anchor.midY > rect.height * 0.6, focus: card.request.editor
      ) { [tools] in if !tools.isPreparing { tools.unpick() } }
    }
  }
}

final class BrowserAnnotateRequestCard: NativeLayoutView {
  private let element = NativeLabel.browser(secondary: true, style: .callout)
  let request = BrowserTextEditor("What should change?", identifier: "browser.design.request")
  private let send = NativeButton.bordered(
    "Send to Agent", role: .primary, id: "browser.design.send")
  private let stack = NativeStack(.vertical, spacing: 10, insets: ContentInsets(14))
  private let observation = NativeObservation()

  init(tools: BrowserDesignTools) {
    super.init(frame: .zero)
    #if os(iOS)
      backgroundColor = .systemBackground
    #endif
    let header = NativeStack(.horizontal, spacing: 6, alignment: .center)
    header.append(
      NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel),
      fixed: 18)
    header.append(element, share: 1)
    let cancel = NativeButton.bordered("Cancel", role: .cancel, pressed: tools.close)
    send.onPress = { Task { await tools.sendAnnotation() } }
    let footer = NativeStack(.horizontal, spacing: 8, alignment: .center)
    footer.appendSpace()
    footer.append(cancel)
    footer.append(send)
    stack.append(header)
    stack.append(request, share: 1)
    stack.append(footer)
    addSubview(stack)
    request.changed = { tools.request = $0 }
    observation.observe { [weak self] in
      guard let self else { return }
      element.value = tools.picked?.hit.element.shortName ?? ""
      if request.text != tools.request { request.text = tools.request }
      request.editor.isEditable = !tools.isPreparing
      send.setTitle(tools.isPreparing ? "Sending…" : "Send to Agent")
      send.isEnabled = tools.annotationBlocked == nil
      send.setHelp(tools.annotationBlocked ?? "Send this request to the session's agent")
      requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      stack.place(in: rect)
    #else
      stack.place(in: rect.inset(by: safeAreaInsets))
    #endif
  }
}

/// An outlined hit target with an accessible name. Input goes to the layer underneath.
final class BrowserDesignOutline: NativeLayoutView {
  private let marker = NativeView()
  private let badge = NativeView()
  private let title = NativeLabel.browser()
  private var hit: BrowserDesignHit?
  private var picked = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(id: "browser.design.outline", role: .staticText, isElement: true)
    addSubview(marker)
    addSubview(badge)
    badge.addSubview(title)
    title.textColor = .white
    title.font = .systemFont(ofSize: 12, weight: .medium)
    #if os(iOS)
      isUserInteractionEnabled = false
    #endif
  }

  func apply(hit: BrowserDesignHit?, picked: Bool) {
    self.hit = hit
    self.picked = picked
    isHidden = hit == nil
    guard let hit else { return }
    title.value = hit.element.shortName
    configureAccessibility(label: "\(picked ? "Picked" : "Pointing at") \(hit.element.shortName)")
    requestLayout()
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func arrange(in rect: CGRect) {
    guard let hit else { return }
    let target = hit.rect(in: rect.size)
    marker.setSurface(
      background: NativeColor.controlAccent.withAlphaComponent(picked ? 0.06 : 0.12),
      border: .controlAccent, borderWidth: 2, cornerRadius: 4)
    badge.setSurface(background: .controlAccent, cornerRadius: 4)
    marker.place(
      x: target.minX, y: target.minY, width: max(target.width, 2), height: max(target.height, 2))
    let width = min(rect.width, 260, ceil(title.intrinsicContentSize.width) + 12)
    badge.place(
      x: max(0, min(target.minX, rect.width - width)),
      y: target.minY >= 24 ? target.minY - 22 : target.minY + 4, width: width, height: 20)
    title.place(in: badge.bounds.insetBy(dx: 6, dy: 2))
  }
}

class BrowserDesignBar: NativeBlurSurface {
  init(content: NativeView? = nil) {
    super.init(style: .popover, cornerRadius: 0, content: content)
  }

  static func closeButton(_ tool: BrowserDesignTool, close: @escaping @MainActor () -> Void)
    -> NativeButton
  {
    let title = "Close \(tool.title)"
    #if os(macOS)
      return .plain(
        title, symbol: "xmark.circle.fill", id: "browser.design.close", pressed: close)
    #else
      let button = NativeButton.plain("Done", id: "browser.design.close", pressed: close)
      button.configureAccessibility(label: title)
      button.configuration?.contentInsets = .zero
      return button
    #endif
  }

  override func arrange(in rect: CGRect) {
    let radius = rect.height > 64 ? 20 : rect.height / 2
    cornerRadius = radius
    super.arrange(in: rect)
    effectView.setSurface(border: .separator, borderWidth: 1, cornerRadius: radius)
  }
}

final class BrowserDesignPickHint: BrowserDesignBar {
  init(close: @escaping @MainActor () -> Void) {
    let row = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 6),
      alignment: .center)
    row.append(
      NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel),
      fixed: 18)
    #if os(macOS)
      row.append(NativeLabel.browser("Pick an element to change", style: .callout))
      let escape = NativeLabel("esc", font: .monospaced(size: 12), secondary: true, lines: 1)
      escape.configureAccessibility(isElement: false)
      row.append(escape)
    #else
      row.append(NativeLabel.browser("Tap an element to change", style: .callout))
    #endif
    row.append(Self.closeButton(.annotate, close: close))
    super.init(content: row)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    #if os(macOS)
      let height: CGFloat = 34
    #else
      let height: CGFloat = 52
    #endif
    return CGSize(width: min(limit.width ?? size.width, size.width), height: max(size.height, height))
  }
}

final class BrowserDesignNoticeView: BrowserDesignBar {
  init(notice: BrowserDesignNotice) {
    let row = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 8),
      alignment: .center)
    row.append(
      NativeIcon(
        symbol: notice.isError ? "exclamationmark.triangle.fill" : "paperplane.fill",
        tintColor: notice.isError ? .systemOrange : .controlAccent),
      fixed: 18)
    row.append(NativeLabel.browser(notice.message, lines: 3, style: .callout), share: 1)
    super.init(content: row)
    identify("browser.design.notice")
    #if os(iOS)
      isUserInteractionEnabled = false
    #endif
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 600, 600)
    let size = super.preferredSize(in: .init(width: width))
    return CGSize(width: min(width, size.width), height: max(34, size.height))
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
    _ content: NativeView, from source: NativeView, anchor: CGRect, size: CGSize,
    above: Bool, focus: NativeView? = nil, dismissed: (() -> Void)? = nil
  ) {
    guard !isPresented, source.isAttachedToWindow else { return }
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
      guard let presenter = source.containingController ?? source.window?.rootViewController else {
        return
      }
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
  private let row = NativeStack(.horizontal, alignment: .fill)
  private let buttons: [NativeButton]

  init(tools: BrowserDesignTools) {
    buttons = BrowserDesignTool.allCases.map { tool in
      let button = NativeButton.plain(
        tool.title, symbol: tool.systemImage, id: "browser.design.\(tool.rawValue)"
      ) { tools.toggle(tool) }
      button.setHelp(tool.help)
      #if os(macOS)
        button.setButtonType(.pushOnPushOff)
      #endif
      return button
    }
    super.init(frame: .zero)
    for button in buttons { row.append(button, share: 1) }
    addSubview(row)
    observation.bind {
      tools.tool
    } update: { [weak self] selected in
      guard let self else { return }
      for (button, tool) in zip(buttons, BrowserDesignTool.allCases) {
        let active = selected == tool
        button.setSelected(active)
        button.setTint(active ? .controlAccent : .primaryLabel)
      }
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
