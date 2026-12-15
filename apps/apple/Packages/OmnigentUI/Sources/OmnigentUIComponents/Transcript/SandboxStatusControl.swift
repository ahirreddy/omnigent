import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SandboxStatusControl {
  let state: SandboxStatusState
  let actions: SandboxStatusActions

  func makeView(in context: NativeViewContext) -> NativeView { SandboxControl(self, in: context) }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SandboxControl)?.apply(self, in: context)
  }
}

private final class SandboxControl: NativeLayoutView {
  private let model = SandboxPanelModel()
  private let popover = PullRequestPopover()
  private let observer = NativeObservation()
  private let mark = NativeSlot(frame: .zero)
  private let panel = NativeSlot(frame: .zero)
  private let button = NativeSlot(frame: .zero)
  private var input: SandboxStatusControl
  private var context: NativeViewContext

  init(_ input: SandboxStatusControl, in context: NativeViewContext) {
    self.input = input
    self.context = context
    super.init(frame: .zero)
    addSubview(mark)
    addSubview(button)
    apply(input, in: context)
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.popover.close() }
    }
    observer.bind { [model] in
      model.isPresented
    } update: { [weak self] presented in
      guard let self else { return }
      if presented, contentIsAttached { show() } else { popover.close() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: SandboxStatusControl, in context: NativeViewContext) {
    if self.input.state.mark != input.state.mark { model.sandboxChanged() }
    self.input = input
    self.context = context
    let state = input.state
    let action = ContentAction(
      state.title, symbol: "shippingbox", iconOnly: true, in: context,
      action: { [model] in model.toggle() })
    action.identify("header-sandbox")
    action.explain("Shows the sandbox’s state and what it can do")
    #if os(macOS)
      WorkspaceToolbarIcon.style(action)
      action.setAccessibilityValue(state.statusLine)
    #else
      action.accessibilityValue = state.statusLine
    #endif
    button.content = ComposerHover(action) { [model] in model.pointerChanged(overControl: $0) }
    mark.content = SandboxStatusMark(mark: state.mark).makeView(in: context)
    if popover.isShown { fillPanel() }
  }

  private func fillPanel() {
    let body = SandboxStatusPanel(state: input.state, actions: input.actions, model: model)
      .makeView(in: context)
    panel.content = ComposerHover(body) { [model] in model.pointerChanged(overPanel: $0) }
    panel.sizeDidChange = { [weak self] in
      if let self, popover.isShown { popover.resize(panelSize) }
    }
  }

  private var panelSize: CGSize {
    CGSize(width: 320, height: min(560, panel.contentSizeThatFits(width: 320).height))
  }

  private func show() {
    fillPanel()
    let region = NativeScrollPane(content: panel)
    region.attachmentDidChange = { [weak model] attached in
      if !attached { model?.isPresented = false }
    }
    popover.present(region, size: panelSize, from: button, in: context)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: 30, height: 28)
  }

  override func arrange(in rect: CGRect) {
    button.place(in: rect)
    mark.place(in: CGRect(x: rect.maxX - 10, y: rect.maxY - 10, width: 10, height: 10))
  }
}

struct SandboxStatusMark {
  let mark: SandboxStatusState.Mark

  func makeView(in context: NativeViewContext) -> NativeView {
    let status: NativeView
    switch mark {
    case .progress:
      status = LiveIndicator.makeView(in: context, color: .success)
    case .attention:
      status = contentIcon(
        "exclamationmark.circle.fill", size: 10, color: Theme.attention.resolve(in: context))
    case .failed:
      status = contentIcon("xmark.circle.fill", size: 10, color: Theme.failure.resolve(in: context))
    case .running:
      status = contentIcon("circle.fill", size: 10, color: Theme.success.resolve(in: context))
    case .resting:
      status = contentIcon("moon.circle.fill", size: 10, color: .secondaryText)
    }
    status.describeContent(mark.label)
    return status.named("sandbox-mark-\(mark.rawValue)")
  }
}

/// Whether the sandbox panel shows, and the operation it is asking the server for.
@MainActor
@Observable
final class SandboxPanelModel {
  /// How long the pointer rests on the control before the panel opens.
  let openDelay: Duration
  /// How long the pointer may be off the control and the panel before the panel closes: time
  /// to cross from one to the other.
  let closeDelay: Duration

  /// The panel shows.
  var isPresented = false {
    didSet {
      guard !isPresented else { return }
      isPinned = false
      confirmingID = nil
    }
  }
  /// A click, the keyboard or a request opened the panel: the pointer leaving does not close it.
  private(set) var isPinned = false
  /// The operation whose request is in flight.
  private(set) var runningID: String?
  /// The destructive operation waiting for the user to confirm it.
  private(set) var confirmingID: String?
  /// Why the last operation failed.
  private(set) var failure: String?

  @ObservationIgnored private var isOverControl = false
  @ObservationIgnored private var isOverPanel = false
  /// The wait before the panel follows the pointer; `nil` when the pointer asks for nothing.
  @ObservationIgnored private(set) var pending: Task<Void, Never>?
  /// The request in flight.
  @ObservationIgnored private(set) var inFlight: Task<Void, Never>?

  /// Creates the model.
  /// - Parameters:
  ///   - openDelay: How long the pointer rests before the panel opens.
  ///   - closeDelay: How long the pointer may be away before the panel closes.
  init(openDelay: Duration = .milliseconds(350), closeDelay: Duration = .milliseconds(400)) {
    self.openDelay = openDelay
    self.closeDelay = closeDelay
  }

  /// The control was clicked or activated: opens the panel to stay, or closes one that stays.
  func toggle() {
    pending?.cancel()
    pending = nil
    if isPresented, isPinned {
      isPresented = false
    } else {
      isPinned = true
      isPresented = true
    }
  }

  /// The pointer entered or left the control.
  func pointerChanged(overControl inside: Bool) {
    isOverControl = inside
    followPointer()
  }

  /// The pointer entered or left the open panel.
  func pointerChanged(overPanel inside: Bool) {
    isOverPanel = inside
    followPointer()
  }

  /// The sandbox moved on, so the last failure no longer describes it.
  func sandboxChanged() {
    failure = nil
  }

  /// Opens the panel once the pointer has rested on the control, and closes an unpinned one
  /// once the pointer has left both.
  private func followPointer() {
    pending?.cancel()
    pending = nil
    let wantsOpen = isOverControl || isOverPanel
    guard wantsOpen != isPresented, wantsOpen || !isPinned else { return }
    let delay = wantsOpen ? openDelay : closeDelay
    pending = Task { [weak self] in
      do {
        try await Task.sleep(for: Theme.Timing.pause(delay))
      } catch {
        // The pointer moved on before the delay ended.
        return
      }
      self?.isPresented = wantsOpen
    }
  }

  /// A button was pressed: runs `operation`, after a confirmation when it would end a turn.
  func request(
    _ operation: SandboxStatusState.Operation, isTurnRunning: Bool,
    perform: @escaping @MainActor (String) async -> String?
  ) {
    if operation.isDestructive, isTurnRunning, confirmingID != operation.id {
      confirmingID = operation.id
      return
    }
    confirmingID = nil
    failure = nil
    runningID = operation.id
    isPinned = true
    inFlight = Task {
      let reason = await perform(operation.id)
      runningID = nil
      failure = reason.map { "\(operation.title) failed: \($0)" }
    }
  }

  /// The user backed out of a confirmation.
  func cancelConfirmation() {
    confirmingID = nil
  }
}
