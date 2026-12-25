public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Only an open tool intercepts page input; a status notice alone lets clicks pass through.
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
    hitTestBehavior = .ignoreAll
    let tools = model.designTools
    var (url, loading, zoom) = (model.url, model.isLoading, model.zoomFactor)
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
  private func show(_ tool: BrowserDesignTool?) {
    active?.input.releaseFocus()
    active?.removeFromSuperview()
    active =
      switch tool {
      case .annotate: BrowserAnnotateLayer(model: model)
      case .draw: BrowserDrawLayer(model: model)
      case nil: nil
      }
    if let active, let tool {
      active.identify("browser.design.\(tool.rawValue)Layer")
      addSubview(active)
    }
    hitTestBehavior = active == nil ? .ignoreAll : .normal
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
  public override func arrange(in rect: CGRect) {
    active?.place(in: rect)
    if let notice {
      let size = notice.contentSizeThatFits(width: max(1, rect.width - 24))
      notice.place(
        x: floor(rect.midX - size.width / 2), y: max(0, rect.maxY - size.height - 12),
        width: size.width, height: size.height)
    }
  }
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

final class BrowserAnnotateLayer: BrowserToolLayer {
  private let hint: BrowserDesignPickHint
  private let outline = BrowserDesignOutline(frame: .zero)
  private let anchorView = NativeView()
  private let request = NativePopover()
  override init(model: BrowserTabModel) {
    hint = BrowserDesignPickHint(close: model.designTools.close)
    super.init(model: model)
    anchorView.setInteractionEnabled(false)
    anchorView.configureAccessibility(isElement: false)
    addSubviews([anchorView, outline, hint])
    input.handlers = BrowserDesignInputHandlers(
      move: { [weak self] point in
        guard let self, let fraction = fraction(point) else { return }
        Task { [tools] in await tools.hover(at: fraction) }
      },
      press: { [weak self] in self?.press($0) }, escape: tools.close)
    state.observe { [weak self] in
      guard let self else { return }
      let picked = tools.picked
      input.configure(model: model, aims: picked == nil, scrolls: picked == nil)
      hint.isHidden = picked != nil
      outline.apply(hit: picked?.hit ?? tools.hover, picked: picked != nil)
      if picked == nil { request.close(animated: false) }
      requestLayout()
    }
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.requestLayout() } else { self?.request.close(animated: false) }
    }
  }
  private func fraction(_ point: CGPoint) -> CGPoint? {
    bounds.width > 0 && bounds.height > 0
      ? CGPoint(x: point.x / bounds.width, y: point.y / bounds.height) : nil
  }
  private func press(_ point: CGPoint) {
    if tools.picked != nil {
      tools.unpick()
      return
    }
    if let fraction = fraction(point) { Task { [tools] in await tools.pick(at: fraction) } }
  }
  override func arrange(in rect: CGRect) {
    input.place(in: rect)
    outline.place(in: rect)
    let size = hint.contentSizeThatFits(width: max(1, rect.width - 24))
    hint.place(x: floor(rect.midX - size.width / 2), y: 12, width: size.width, height: size.height)
    guard let hit = tools.picked?.hit, isAttachedToWindow, !rect.isEmpty else { return }
    anchorView.place(in: hit.rect(in: rect.size))
    guard !request.isPresented else { return }
    let card = BrowserAnnotateRequestCard(tools: tools)
    request.present(card, size: CGSize(width: 320, height: 188), from: anchorView) {
      [weak self, tools] in
      if self?.isAttachedToWindow == true && !tools.isPreparing { tools.unpick() }
    }
    Task { @MainActor in card.request.editor.focusKeyboard() }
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
    applyTouchBackground(.system)
    let header = NativeStack(.horizontal, spacing: 6)
    header.append(
      NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel),
      fixed: 18)
    header.append(element, share: 1)
    send.onPress = { Task { await tools.sendAnnotation() } }
    let footer = NativeStack(.horizontal, spacing: 8)
    footer.appendSpace()
    footer.append(NativeButton.bordered("Cancel", role: .cancel, pressed: tools.close))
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
  override func arrange(in rect: CGRect) { stack.place(in: safeContentRect(in: rect)) }
}

final class BrowserDesignOutline: NativeLayoutView {
  private let marker = NativeView()
  private let badge = NativeView()
  private let title = NativeLabel.browser()
  private var hit: BrowserDesignHit?
  private var picked = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    configureAccessibility(id: "browser.design.outline", role: .staticText, isElement: true)
    addSubviews([marker, badge])
    badge.addSubview(title)
    title.textColor = .white
    title.font = .systemFont(ofSize: 12, weight: .medium)
  }
  func apply(hit: BrowserDesignHit?, picked: Bool) {
    (self.hit, self.picked, isHidden) = (hit, picked, hit == nil)
    guard let hit else { return }
    title.value = hit.element.shortName
    configureAccessibility(label: "\(picked ? "Picked" : "Pointing at") \(hit.element.shortName)")
    requestLayout()
  }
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
    let button = NativeButton.plain(
      browserValue(mac: title, touch: "Done"),
      symbol: browserValue(mac: "xmark.circle.fill", touch: nil), id: "browser.design.close",
      pressed: close)
    button.configureAccessibility(label: title)
    button.clearTouchInsets()
    return button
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
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 6))
    row.append(
      NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel),
      fixed: 18)
    row.append(
      NativeLabel.browser(
        browserValue(mac: "Pick an element to change", touch: "Tap an element to change"),
        style: .callout))
    if browserValue(mac: true, touch: false) {
      let escape = NativeLabel("esc", font: .monospaced(size: 12), secondary: true, lines: 1)
      escape.configureAccessibility(isElement: false)
      row.append(escape)
    }
    row.append(Self.closeButton(.annotate, close: close))
    super.init(content: row)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    return CGSize(
      width: min(limit.width ?? size.width, size.width),
      height: max(size.height, browserValue(mac: 34, touch: 52)))
  }
}

final class BrowserDesignNoticeView: BrowserDesignBar {
  init(notice: BrowserDesignNotice) {
    let row = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 8))
    row.append(
      NativeIcon(
        symbol: notice.isError ? "exclamationmark.triangle.fill" : "paperplane.fill",
        tintColor: notice.isError ? .systemOrange : .controlAccent), fixed: 18)
    row.append(NativeLabel.browser(notice.message, lines: 3, style: .callout), share: 1)
    super.init(content: row)
    identify("browser.design.notice")
    hitTestBehavior = .ignoreAll
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 600, 600)
    let size = super.preferredSize(in: .init(width: width))
    return CGSize(width: min(width, size.width), height: max(34, size.height))
  }
}

final class BrowserDesignToolButtons: NativeLayoutView {
  private let observation = NativeObservation()
  private let row = NativeStack(.horizontal, alignment: .fill)
  private let buttons: [NativeButton]
  init(tools: BrowserDesignTools) {
    buttons = BrowserDesignTool.allCases.map { tool in
      let button = NativeButton.plain(
        tool.title, symbol: tool.systemImage, id: "browser.design.\(tool.rawValue)"
      ) { tools.toggle(tool) }
      button.setHelp(
        tool == .annotate
          ? "Annotate: pick an element on the page and say what should change"
          : "Draw: mark up the page and send a screenshot to the agent")
      button.setToggleStyle()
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
