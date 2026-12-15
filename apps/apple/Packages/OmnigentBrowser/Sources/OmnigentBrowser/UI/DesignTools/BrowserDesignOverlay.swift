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
