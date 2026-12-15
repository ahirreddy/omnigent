import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias RequestTable = MacComposerPullRequestList
#else
  import UIKit
  private typealias RequestTable = MobileComposerPullRequestList
#endif

struct ComposerPullRequestChip {
  let label: String
  let status: PullRequestSummary.Status?
  let preview: [PullRequestSummary]
  let open: (@MainActor () -> Void)?
  var openOne: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    RequestPreview(self, in: context)
  }

  func mount(in slot: NativeSlot, context: NativeViewContext) {
    if let preview = slot.content as? RequestPreview {
      preview.apply(self, in: context)
    } else {
      slot.content = makeView(in: context)
    }
  }
}

private final class RequestPreview: NativeSlot {
  private var chip: ComposerPullRequestChip
  private var context: NativeViewContext
  private let face = NativeSlot(frame: .zero)
  private let button: PressableContent
  private let popover = PullRequestPopover()
  private weak var preview: ComposerPullRequestPreview.Body?
  private var hovering = false
  private var inside = false
  private var work: Task<Void, Never>?

  init(_ chip: ComposerPullRequestChip, in context: NativeViewContext) {
    self.chip = chip
    self.context = context
    button = PressableContent(face, label: "", in: context) {}
    super.init(frame: .zero)
    button.button.invoke = { [weak self] in
      self?.cancel()
      self?.chip.open?()
    }
    button.button.identify("composer-pull-requests")
    content = ComposerHover(button) { [weak self] in self?.overChip($0) }
    attachmentDidChange = { [weak self] in if !$0 { self?.cancel() } }
    apply(chip, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: ComposerPullRequestChip, in values: NativeViewContext) {
    let redraw =
      face.content == nil || next.label != chip.label || next.status != chip.status
      || context.isDark != values.isDark || context.dynamicTypeSize != values.dynamicTypeSize
    chip = next
    context = values
    if redraw {
      let status = next.status ?? .unknown
      face.content = contentCaption(
        next.label, symbol: PullRequestStatusIcon.symbol(status),
        in: values, color: PullRequestStatusIcon.color(status).resolve(in: values))
      button.button.describeContent("Pull requests, \(next.label), \(status.title)")
    }
    button.button.isEnabled = values.isEnabled && next.open != nil
    button.button.explain(next.preview.isEmpty ? "Pull requests: \(next.label)" : nil)
    if next.preview.isEmpty || !values.isEnabled {
      cancel()
    } else if let preview, popover.isShown {
      preview.apply(source, in: values)
      popover.resize(preview.size)
    }
  }

  private func cancel() {
    work?.cancel()
    inside = false
    hovering = false
    if popover.isShown { popover.close() }
  }

  private func overChip(_ inside: Bool) {
    hovering = inside
    update()
  }

  private func update() {
    work?.cancel()
    if hovering, !chip.preview.isEmpty, context.isEnabled, !popover.isShown {
      work = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(350)))
        guard !Task.isCancelled else { return }
        self?.present()
      }
    } else if !hovering && !inside && popover.isShown {
      work = Task { [weak self] in
        // Leave time to cross the gap between the chip and the preview.
        try? await Task.sleep(for: .milliseconds(220))
        if !Task.isCancelled { self?.popover.close() }
      }
    }
  }

  private var source: ComposerPullRequestPreview {
    var select: (@MainActor (String) -> Void)?
    if chip.openOne != nil || chip.open != nil {
      select = { [weak self] url in
        guard let self else { return }
        self.cancel()
        if let open = self.chip.openOne { open(url) } else { self.chip.open?() }
      }
    }
    return ComposerPullRequestPreview(pullRequests: chip.preview, open: select)
  }

  private func present() {
    guard contentIsAttached, !chip.preview.isEmpty, context.isEnabled else { return }
    let body = source.makeView(in: context)
    preview = body
    let tracking = ComposerHover(body) { [weak self] over in
      self?.inside = over
      self?.update()
    }
    tracking.attachmentDidChange = { [weak self] shown in if !shown { self?.inside = false } }
    popover.present(tracking, size: body.size, from: self, in: context)
  }
}

final class ComposerHover: NativeSlot {
  private let changed: (Bool) -> Void

  init(_ body: NativeView, changed: @escaping (Bool) -> Void) {
    self.changed = changed
    super.init(frame: .zero)
    content = body
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
          owner: self, userInfo: nil))
    #else
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(track(_:))))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { changed(true) }
    override func mouseExited(with event: NSEvent) { changed(false) }
  #else
    @objc private func track(_ hover: UIHoverGestureRecognizer) {
      if hover.state == .began { changed(true) }
      if hover.state == .ended || hover.state == .cancelled { changed(false) }
    }
  #endif
}

struct ComposerPullRequestPreview {
  let pullRequests: [PullRequestSummary]
  var open: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> Body {
    let body = Body()
    body.apply(self, in: context)
    return body
  }

  /// Keep the table mounted across pushes, reordering and Dynamic Type changes.
  final class Body: NativeSlot {
    private let title = NativeSlot(frame: .zero)
    private let list = NativeSlot(frame: .zero)
    private var textSize: InterfaceTextSize?

    init() {
      super.init(frame: .zero)
      let column = NativeStack(views: [
        NativeStack(
          insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
          views: [title]),
        contentDivider(),
      ])
      column.append(list, share: 1)
      content = column
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var size: CGSize {
      CGSize(width: 360, height: contentSizeThatFits(width: 360).height)
    }

    func apply(_ source: ComposerPullRequestPreview, in context: NativeViewContext = .init()) {
      if textSize != context.dynamicTypeSize {
        textSize = context.dynamicTypeSize
        title.content = contentLabel(
          "Pull requests", font: context.font(.caption1, weight: .medium),
          color: .secondaryText)
      }
      list.mount(RequestTable(pullRequests: source.pullRequests, open: source.open), in: context)
      invalidateMeasurement()
    }
  }
}
