public import OmnigentPlatform
#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Only an open tool intercepts page input; a status notice alone lets clicks pass through.
public final class BrowserDesignOverlay: NativeLayoutView {
  private let model: BrowserTabModel, navigation = NativeObservation(), mode = NativeObservation(), notices = NativeObservation()
  private var active: BrowserToolLayer?, notice: BrowserDesignNoticeView?, expiration: Task<Void, Never>?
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
    mode.bind { tools.tool } update: { [weak self] in self?.show($0) }
    notices.bind { tools.notice } update: { [weak self] in self?.showNotice($0) }
  }
  private func show(_ tool: BrowserDesignTool?) {
    active?.input.releaseFocus()
    active?.removeFromSuperview()
    active = tool.map { $0 == .annotate ? BrowserAnnotateLayer(model: model) as BrowserToolLayer : BrowserDrawLayer(model: model) }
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
    if let notice { placeCentered(notice, in: rect, inset: 24) { max(0, rect.maxY - $0.height - 12) } }
  }
}
class BrowserToolLayer: NativeLayoutView {
  let input = BrowserDesignInputLayer(frame: .zero), tools: BrowserDesignTools, state = NativeObservation()
  init(model: BrowserTabModel) {
    tools = model.designTools
    super.init(frame: .zero)
    addSubview(input)
  }
}
final class BrowserAnnotateLayer: BrowserToolLayer {
  private let hint: BrowserDesignPickHint, outline = BrowserDesignOutline(frame: .zero), anchorView = NativeView(), request = NativePopover()
  private var presentedPick: BrowserDesignPick?, presentTask: Task<Void, Never>?
  override init(model: BrowserTabModel) {
    hint = BrowserDesignPickHint(close: model.designTools.close)
    super.init(model: model)
    anchorView.setInteractionEnabled(false)
    anchorView.configureAccessibility(isElement: false)
    addSubviews([anchorView, outline, hint])
    input.handlers = BrowserDesignInputHandlers(move: { [weak self] point in if let self, let fraction = fraction(point) { Task { [tools] in await tools.hover(at: fraction) } } }, press: { [weak self] in self?.press($0) }, escape: tools.close)
    state.observe { [weak self] in
      guard let self else { return }
      let picked = tools.picked
      input.configure(model: model, aims: picked == nil, scrolls: picked == nil)
      hint.isHidden = picked != nil
      outline.apply(hit: picked?.hit ?? tools.hover, picked: picked != nil)
      if let picked {
        if picked != presentedPick { scheduleRequestPresentation(for: picked) }
      } else {
        cancelRequestPresentation()
      }
      requestLayout()
    }
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        requestLayout()
        if let picked = tools.picked, picked != presentedPick { scheduleRequestPresentation(for: picked) }
      } else {
        cancelRequestPresentation()
      }
    }
  }
  isolated deinit { presentTask?.cancel() }
  private func cancelRequestPresentation() {
    presentTask?.cancel()
    presentTask = nil
    presentedPick = nil
    request.close(animated: false)
  }
  private func scheduleRequestPresentation(for picked: BrowserDesignPick) {
    guard isAttachedToWindow, !bounds.isEmpty else { return }
    presentTask?.cancel()
    presentedPick = picked
    presentTask = Task { @MainActor [weak self] in
      await Task.yield()
      guard !Task.isCancelled, let self else { return }
      presentTask = nil
      guard isAttachedToWindow, !bounds.isEmpty, tools.picked == picked, !request.isPresented else { return }
      anchorView.place(in: picked.hit.rect(in: bounds.size))
      let card = BrowserAnnotateRequestCard(tools: tools)
      request.present(card, size: CGSize(width: 320, height: 188), from: anchorView) { [weak self, tools] in
        if self?.isAttachedToWindow == true && !tools.isPreparing { tools.unpick() }
      }
      if request.isPresented { Task { @MainActor in card.request.editor.focusKeyboard() } }
    }
  }
  private func fraction(_ point: CGPoint) -> CGPoint? { bounds.width > 0 && bounds.height > 0 ? CGPoint(x: point.x / bounds.width, y: point.y / bounds.height) : nil }
  private func press(_ point: CGPoint) {
    if tools.picked != nil { tools.unpick() }
    else if let fraction = fraction(point) { Task { [tools] in await tools.pick(at: fraction) } }
  }
  override func arrange(in rect: CGRect) {
    input.place(in: rect)
    outline.place(in: rect)
    placeCentered(hint, in: rect, inset: 24) { _ in 12 }
    guard let picked = tools.picked, !rect.isEmpty else { return }
    anchorView.place(in: picked.hit.rect(in: rect.size))
    if isAttachedToWindow, picked != presentedPick, presentTask == nil {
      scheduleRequestPresentation(for: picked)
    }
  }
}
final class BrowserAnnotateRequestCard: NativeLayoutView {
  let request = BrowserTextEditor("What should change?", identifier: "browser.design.request")
  private let element = NativeLabel.browser(secondary: true, style: .callout), send = NativeButton.bordered("Send to Agent", role: .primary, id: "browser.design.send"), stack = NativeStack(.vertical, spacing: 10, insets: ContentInsets(14)), observation = NativeObservation()
  init(tools: BrowserDesignTools) {
    super.init(frame: .zero)
    applyTouchBackground(.system)
    send.onPress = { Task { await tools.sendAnnotation() } }
    let header = NativeStack(.horizontal, spacing: 6).with(NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel), fixed: 18).with(element, share: 1)
    let footer = NativeStack(.horizontal, spacing: 8).withSpace().with([NativeButton.bordered("Cancel", role: .cancel, pressed: tools.close), send])
    addSubview(stack.with(header).with(request, share: 1).with(footer))
    request.changed = { tools.request = $0 }
    observation.observe { [weak self] in
      guard let self else { return }
      element.value = tools.picked?.hit.element.shortName ?? ""
      if request.text != tools.request { request.text = tools.request }
      (request.editor.isEditable, send.isEnabled) = (!tools.isPreparing, tools.annotationBlocked == nil)
      send.setTitle(tools.isPreparing ? "Sending…" : "Send to Agent")
      send.setHelp(tools.annotationBlocked ?? "Send this request to the session's agent")
      requestLayout()
    }
  }
  override func arrange(in rect: CGRect) { stack.place(in: safeContentRect(in: rect)) }
}
final class BrowserDesignOutline: NativeLayoutView {
  private let marker = NativeView(), badge = NativeView(), title = NativeLabel.browser()
  private var hit: BrowserDesignHit?, picked = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    configureAccessibility(id: "browser.design.outline", role: .staticText, isElement: true)
    addSubviews([marker, badge])
    badge.addSubview(title)
    (title.textColor, title.font) = (.white, .systemFont(ofSize: 12, weight: .medium))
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
    marker.setSurface(background: NativeColor.controlAccent.withAlphaComponent(picked ? 0.06 : 0.12), border: .controlAccent, borderWidth: 2, cornerRadius: 4)
    badge.setSurface(background: .controlAccent, cornerRadius: 4)
    marker.place(x: target.minX, y: target.minY, width: max(target.width, 2), height: max(target.height, 2))
    let width = min(rect.width, 260, ceil(title.intrinsicContentSize.width) + 12)
    badge.place(x: max(0, min(target.minX, rect.width - width)), y: target.minY >= 24 ? target.minY - 22 : target.minY + 4, width: width, height: 20)
    title.place(in: badge.bounds.insetBy(dx: 6, dy: 2))
  }
}
class BrowserDesignBar: NativeBlurSurface {
  init(content: NativeView? = nil) { super.init(style: .popover, cornerRadius: 0, content: content) }
  static func closeButton(_ tool: BrowserDesignTool, close: @escaping @MainActor () -> Void) -> NativeButton {
    let title = "Close \(tool.title)"
    let button = NativeButton.plain(browserValue(mac: title, touch: "Done"), symbol: browserValue(mac: "xmark.circle.fill", touch: nil), id: "browser.design.close", pressed: close)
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
    let row = NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 6)).with(NativeIcon(symbol: BrowserDesignTool.annotate.systemImage, tintColor: .primaryLabel), fixed: 18).with(NativeLabel.browser(browserValue(mac: "Pick an element to change", touch: "Tap an element to change"), style: .callout))
    if browserValue(mac: true, touch: false) {
      let escape = NativeLabel("esc", font: .monospaced(size: 12), secondary: true, lines: 1)
      escape.configureAccessibility(isElement: false)
      row.append(escape)
    }
    super.init(content: row.with(Self.closeButton(.annotate, close: close)))
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    return CGSize(width: min(limit.width ?? size.width, size.width), height: max(size.height, browserValue(mac: 34, touch: 52)))
  }
}
final class BrowserDesignNoticeView: BrowserDesignBar {
  init(notice: BrowserDesignNotice) {
    super.init(content: NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 8)).with(NativeIcon(symbol: notice.isError ? "exclamationmark.triangle.fill" : "paperplane.fill", tintColor: notice.isError ? .systemOrange : .controlAccent), fixed: 18).with(NativeLabel.browser(notice.message, lines: 3, style: .callout), share: 1))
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
  private let observation = NativeObservation(), row = NativeStack(.horizontal, alignment: .fill), buttons: [NativeButton]
  init(tools: BrowserDesignTools) {
    buttons = BrowserDesignTool.allCases.map { tool in
      let button = NativeButton.plain(tool.title, symbol: tool.systemImage, id: "browser.design.\(tool.rawValue)") { tools.toggle(tool) }
      button.setHelp(tool == .annotate ? "Annotate: pick an element on the page and say what should change" : "Draw: mark up the page and send a screenshot to the agent")
      button.setToggleStyle()
      return button
    }
    super.init(frame: .zero)
    addSubview(row.with(buttons, share: 1))
    observation.bind { tools.tool } update: { [weak self] selected in
      guard let self else { return }
      for (button, tool) in zip(buttons, BrowserDesignTool.allCases) {
        let active = selected == tool
        button.setSelected(active)
        button.setTint(active ? .controlAccent : .primaryLabel)
      }
    }
  }
}
