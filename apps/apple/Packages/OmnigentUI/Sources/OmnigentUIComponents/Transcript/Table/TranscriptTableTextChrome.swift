#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  extension TranscriptTableTextCell {
    var revealsActions: Bool {
      awaitingPrompt != nil || isHovered || message?.decoration.showsActions == true
        || hasKeyboardFocus || Self.assistive.voiceOverIsOn()
    }
    func refreshActions(animated: Bool = false) {
      let fades = animated && !(style.environment.values?.accessibilityReduceMotion ?? false)
      guard let message, !message.row.isStreaming, revealsActions,
        let values = style.environment.values
      else {
        actionsView?.setShown(false, animated: fades)
        return
      }
      let view = actionsView ?? makeActionsView()
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions,
        copy: values.copyWithConfirmation)
      view.show(
        items, timestamp: message.decoration.timestamp ?? message.row.awaitingAgentSince,
        hover: style.palette?.hover, awaiting: awaitingPrompt)
      let size = view.frame.size
      let top =
        actionsLineHeight > 0
        ? actionsTop + ((actionsLineHeight - size.height) / 2).rounded() : actionsTop
      view.frame = CGRect(
        x: actionsTrailing - size.width, y: top, width: size.width, height: size.height)
      view.setShown(true, animated: fades)
    }
    private func makeActionsView() -> TranscriptMessageActionsView {
      let view = TranscriptMessageActionsView()
      view.focusChanged = { [weak self] in self?.focusMoved() }
      view.submitPending = { [weak self] in
        guard let self, let row = message?.row, row.awaitingAgentSince != nil,
          let values = style.environment.values, values.isEnabled,
          let current = values.conversationActions.pendingSubmission?(row.id), current.isEnabled
        else { return }
        current.submit()
      }
      addSubview(view)
      actionsView = view
      return view
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hoverArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      refreshActions(animated: true)
    }
    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refreshActions(animated: true)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      guard let message, let values = style.environment.values else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions,
        copy: values.copyWithConfirmation)
      for item in items {
        let menuItem = NSMenuItem.action(
          title: item.menuTitle, symbol: item.systemImage, perform: item.perform)
        menuItem.isEnabled = item.unavailableReason == nil
        menuItem.image = NSImage(
          systemSymbolName: item.systemImage, accessibilityDescription: item.menuTitle)
        if let reason = item.unavailableReason {
          menuItem.subtitle = reason
          menuItem.toolTip = reason
        }
        menu.addItem(menuItem)
      }
      let share = NSSharingServicePicker(items: [message.row.text]).standardShareMenuItem
      share.title = "Share"
      share.image = NSImage(
        systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
      share.isEnabled = !message.row.text.isEmpty
      menu.addItem(share)
      menu.addItem(.separator())
      let id = message.row.id
      let copy = values.copyWithConfirmation
      let copyID = NSMenuItem.action(title: "Copy Message ID", symbol: "number") {
        copy(id, confirmation: "Message ID copied")
      }
      copyID.image = NSImage(
        systemSymbolName: "number", accessibilityDescription: "Copy Message ID")
      menu.addItem(copyID)
      return menu
    }
  }

  final class TranscriptTableBubbleView: TranscriptFlippedView {
    var color = NSColor.clear {
      didSet { if color != oldValue { setNeedsRedraw() } }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      NSBezierPath(
        roundedRect: bounds, xRadius: Theme.Radius.bubble, yRadius: Theme.Radius.bubble
      ).fill()
    }
  }

  final class TranscriptMessageActionsView: TranscriptFlippedView {
    private(set) var buttons: [TranscriptMessageActionButton] = []
    var focusChanged: (() -> Void)?
    private var performs: [@MainActor () -> Void] = []
    private let timestamp = NativeLabel("", secondary: true, lines: 1)
    var submitPending: (() -> Void)?
    private var submitButton: NSButton?
    private var awaitingLabel: NSTextField?
    private var shownAwaiting: TranscriptAwaitingPrompt?
    private var copyReset: Task<Void, Never>?
    private var copyIndex: Int?
    private var shownItems: [ShownItem] = []
    private var shownTimestamp: String?
    private(set) var isShown = false

    private struct ShownItem: Equatable {
      var systemImage: String
      var title: String
      var identifier: String
      var unavailableReason: String?
    }
    init() {
      super.init(frame: .zero)
      timestamp.font = .preferredFont(forTextStyle: .caption1)
      addSubview(timestamp)
    }
    required init?(coder: NSCoder) { nil }
    func setShown(_ shown: Bool, animated: Bool) {
      guard shown != isShown || (shown && (isHidden || alphaValue < 1)) else { return }
      isShown = shown
      if !shown, shownAwaiting != nil {
        shownAwaiting = nil
        layOutControls()
      }
      guard animated, Theme.Motion.isEnabled else {
        setOpacity(1)
        isHidden = !shown
        return
      }
      if shown, isHidden {
        setOpacity(0)
        isHidden = false
      }
      fadeOpacity(
        to: shown ? 1 : 0, duration: TranscriptMessageActionButton.hoverFade, animated: true
      ) { [weak self] in
        guard let self, !self.isShown else { return }
        self.isHidden = true
        self.setOpacity(1)
      }
    }
    func show(
      _ items: [MessageActionItem], timestamp date: Date?, hover: NSColor? = nil,
      awaiting: TranscriptAwaitingPrompt? = nil
    ) {
      performs = items.map(\.perform)
      for button in buttons { button.hoverColor = hover }
      copyIndex = items.firstIndex { $0.kind == .copy }
      let looks = items.map {
        ShownItem(
          systemImage: $0.systemImage, title: $0.title, identifier: $0.identifier,
          unavailableReason: $0.unavailableReason)
      }
      let stamp = date.map { MessageTimestamp.format($0, now: Date()) }
      let captionChanged = shownAwaiting != awaiting
      shownAwaiting = awaiting
      guard looks != shownItems || stamp != shownTimestamp else {
        if captionChanged { layOutControls() }
        return
      }
      (shownItems, shownTimestamp) = (looks, stamp)
      copyReset?.cancel()
      for button in buttons { button.removeFromSuperview() }
      buttons = []
      for (index, item) in items.enumerated() {
        let button = TranscriptMessageActionButton(
          image: Self.symbol(item.systemImage, title: item.title), target: self,
          action: #selector(press(_:)))
        button.focusChanged = { [weak self] in self?.focusChanged?() }
        button.hoverColor = hover
        button.isBordered = false
        button.contentTintColor = .secondaryLabel
        button.tag = index
        button.isEnabled = item.unavailableReason == nil
        button.setToolTip(item.unavailableReason ?? item.title)
        button.configureAccessibility(id: item.identifier, label: item.title)
        addSubview(button)
        buttons.append(button)
      }
      timestamp.value = stamp ?? ""
      timestamp.isHidden = stamp == nil
      layOutControls()
    }
    private func layOutControls() {
      let target = Theme.Control.target
      var leading: CGFloat = 0
      for button in buttons {
        button.frame = CGRect(x: leading, y: 0, width: target, height: target)
        leading += target + Theme.Spacing.medium
      }
      if !timestamp.isHidden {
        let size = timestamp.intrinsicContentSize
        timestamp.frame = CGRect(
          x: leading, y: ((target - size.height) / 2).rounded(), width: size.width.rounded(.up),
          height: size.height)
        leading += size.width.rounded(.up)
      } else if !buttons.isEmpty {
        leading -= Theme.Spacing.medium
      }
      guard let awaiting = shownAwaiting else {
        awaitingLabel?.isHidden = true
        submitButton?.isHidden = true
        setFrameSize(NSSize(width: max(0, leading), height: target))
        return
      }
      let width = max(leading, awaiting.width)
      layOutAwaiting(awaiting, width: width)
      for control in (buttons as [NSView]) + [timestamp] {
        control.frame = control.frame.offsetBy(dx: width - leading, dy: awaiting.height - target)
      }
      setFrameSize(NSSize(width: width, height: awaiting.height))
    }
    private func layOutAwaiting(_ awaiting: TranscriptAwaitingPrompt, width: CGFloat) {
      let label = awaitingLabel ?? TranscriptAwaitingPrompt.makeLabel()
      if awaitingLabel == nil {
        addSubview(label)
        awaitingLabel = label
      }
      label.isHidden = false
      label.stringValue = awaiting.title
      label.identify(awaiting.identifier)
      let offset = width - awaiting.width
      label.frame = awaiting.labelFrame.offsetBy(dx: offset, dy: 0)
      if let submission = awaiting.submission, let frame = awaiting.buttonFrame {
        let button = mount(&submitButton) {
          let control = TranscriptAwaitingPrompt.makeButton()
          control.setPrimaryAction(target: self, action: #selector(submitNow))
          return control
        }
        button.title = submission.title
        button.isEnabled = submission.isEnabled
        button.setToolTip(submission.unavailableReason)
        button.identify(submission.identifier)
        button.setAccessibilityHelpOptional(submission.unavailableReason)
        button.frame = frame.offsetBy(dx: offset, dy: 0)
        button.isHidden = false
      } else {
        submitButton?.isHidden = true
      }
    }
    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, title: String) -> NSImage {
      if let kept = symbols[name] { return kept }
      let image = NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
      symbols[name] = image
      return image
    }
    @objc private func submitNow() { submitPending?() }
    @objc private func press(_ sender: NSButton) {
      guard performs.indices.contains(sender.tag) else { return }
      performs[sender.tag]()
      guard sender.tag == copyIndex else { return }
      sender.image = NativeImage.symbol("checkmark")
      sender.configureAccessibility(label: "Copied")
      copyReset?.cancel()
      copyReset = Task { [weak sender] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        sender?.image = NativeImage.symbol("doc.on.doc")
        sender?.configureAccessibility(label: "Copy")
      }
    }
  }

  extension TranscriptTableTextCell: TranscriptTableFlashCell {
    var flashFrame: CGRect {
      contentFrame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
  }

  extension TranscriptTableController {
    func watchFlash() {
      guard !awaitsFlash, let focus = environment.values?.transcriptFocus else { return }
      awaitsFlash = true
      let flashed = withObservationTracking {
        focus.flashedRowID
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            self?.awaitsFlash = false
            self?.watchFlash()
          }
        }
      }
      tableView.enumerateAvailableRowViews { rowView, _ in
        guard rowView.numberOfColumns > 0 else { return }
        (rowView.view(atColumn: 0) as? any TranscriptTableFlashCell)?.showFlash(flashed)
      }
    }
  }
  @MainActor
  struct TranscriptTableAssistive {
    var keyboardNavigates: @MainActor () -> Bool = {
      NSApplication.shared.isFullKeyboardAccessEnabled
    }
    var voiceOverIsOn: @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
  }

  extension TranscriptTableTextCell {
    static var assistive = TranscriptTableAssistive()
    override var acceptsFirstResponder: Bool {
      message != nil && Self.assistive.keyboardNavigates()
    }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became { refreshActions(animated: true) }
      return became
    }
    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { focusMoved() }
      return resigned
    }
    func focusMoved() {
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.refreshActions(animated: true) }
      }
    }
    var hasKeyboardFocus: Bool {
      guard let responder = unsafe window?.firstResponder as? NSView else { return false }
      if responder === self { return true }
      guard let actionsView else { return false }
      return responder.isDescendant(of: actionsView)
    }
    override var focusRingMaskBounds: NSRect { contentFrame }
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: contentFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }
  }

  extension TranscriptTableTextCell {
    func linkedPaths(of message: TranscriptTableTextMessage, links: WorkspaceFileLinks?)
      -> [URL?]
    {
      let cited = message.split.cited
      guard let links, !cited.isEmpty else { return [] }
      linkWatch += 1
      let watch = linkWatch
      let scope = links.scope
      let linked = withObservationTracking {
        cited.map { links.link(for: $0) }
      } onChange: { [weak self, weak links] in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.linksChanged(watch, recheck: links?.scope != scope) }
        }
      }
      return linked.contains { $0 != nil } ? linked : []
    }
    private func linksChanged(_ watch: Int, recheck: Bool) {
      guard watch == linkWatch else { return }
      if recheck { restartLinkCheck() }
      showAgain()
    }
    func restartLinkCheck() {
      stopLinkCheck()
      startLinkCheck()
    }
    func stopLinkCheck() {
      linkCheck?.cancel()
      linkCheck = nil
    }
    private func startLinkCheck() {
      guard linkCheck == nil, isAttachedToWindow, let message, !message.row.isStreaming,
        !message.split.cited.isEmpty,
        let links = style.environment.values?.workspaceFileLinks
      else { return }
      let cited = message.split.cited
      linkCheck = Task { await links.check(cited) }
    }
    override func attachmentChanged() {
      if isAttachedToWindow { startLinkCheck() } else { stopLinkCheck() }
    }
    static func openURL(in values: NativeViewContext) -> @MainActor (URL) -> Void {
      let action =
        values.workspaceFileLinks?.openURLAction(fallback: values.openURL) ?? values.openURL
      return { url in action(url) }
    }
  }

  extension TranscriptTableTextCell {
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      guard let message, let values = style.environment.values else { return nil }
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions,
        copy: values.copyWithConfirmation)
      return items.filter { $0.unavailableReason == nil }.map { item in
        let perform = item.perform
        return NSAccessibilityCustomAction(name: item.title) {
          MainActor.assumeIsolated { perform() }
          return true
        }
      }
    }
  }

  extension TranscriptTableController {
    func watchVoiceOver() {
      guard voiceOverWatch == nil else { return }
      voiceOverWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.refreshTextCellActions() }
        }
      }
    }
    func refreshTextCellActions() {
      tableView.enumerateAvailableRowViews { rowView, _ in
        guard rowView.numberOfColumns > 0 else { return }
        (rowView.view(atColumn: 0) as? TranscriptTableTextCell)?.refreshActions()
      }
    }
  }

  final class TranscriptMessageActionButton: NSButton {
    var focusChanged: (() -> Void)?
    var hoverColor: NSColor?
    private var hoverArea: NSTrackingArea?
    private(set) var isHovered = false
    static let hoverFade: CFTimeInterval = 0.16
    override func accessibilityPerformPress() -> Bool {
      isEnabled && sendAction(action, to: target)
    }
    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became { focusChanged?() }
      return became
    }
    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { focusChanged?() }
      return resigned
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hoverArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      setHovered(true)
    }
    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      setHovered(false)
    }
    func setHovered(_ hovered: Bool) {
      isHovered = hovered
      wantsLayer = true
      guard let layer else { return }
      layer.cornerRadius = Theme.Radius.small
      layer.cornerCurve = .continuous
      let shown = hovered && isEnabled ? hoverColor : nil
      let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      CATransaction.begin()
      CATransaction.setDisableActions(!Theme.Motion.isEnabled || reduced)
      CATransaction.setAnimationDuration(Self.hoverFade)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
      layer.backgroundColor = (shown ?? .clear).cgColor
      CATransaction.commit()
    }
  }
#endif
