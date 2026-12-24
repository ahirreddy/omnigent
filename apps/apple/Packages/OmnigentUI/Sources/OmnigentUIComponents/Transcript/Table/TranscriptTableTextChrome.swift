#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  /// A text cell's chrome: the actions hover reveals, and the message's context menu.
  extension TranscriptTableTextCell {
    // MARK: Actions

    /// A pending prompt keeps its note and submit button visible without hover.
    var revealsActions: Bool {
      awaitingPrompt != nil || isHovered || message?.decoration.showsActions == true
        || hasKeyboardFocus
        || Self.assistive.voiceOverIsOn()
    }

    /// Creates the actions on first use and updates their visibility for hover and focus.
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
      // One area that follows the visible rect, so scrolling rebuilds nothing.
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

    /// The message's menu, as ``MessageContextMenu`` builds it: its actions (one that doesn't
    /// apply disabled, with why), Share, then Copy Message ID.
    override func menu(for event: NSEvent) -> NSMenu? {
      guard let message, let values = style.environment.values else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions,
        copy: values.copyWithConfirmation)
      for item in items {
        let menuItem = menuItem(
          item.menuTitle, systemImage: item.systemImage, enabled: item.unavailableReason == nil,
          perform: item.perform)
        if let reason = item.unavailableReason {
          menuItem.subtitle = reason
          menuItem.toolTip = reason
        }
        menu.addItem(menuItem)
      }
      menu.addItem(shareItem(for: message.row.text))
      menu.addItem(.separator())
      let id = message.row.id
      let copy = values.copyWithConfirmation
      menu.addItem(
        menuItem("Copy Message ID", systemImage: "number", enabled: true) {
          copy(id, confirmation: "Message ID copied")
        })
      return menu
    }

    /// The system Share item is disabled for messages with no text.
    private func shareItem(for text: String) -> NSMenuItem {
      let picker = NSSharingServicePicker(items: [text])
      let item = picker.standardShareMenuItem
      item.title = "Share"
      item.image = Self.menuImage("square.and.arrow.up", title: "Share")
      item.isEnabled = !text.isEmpty
      return item
    }

    private func menuItem(
      _ title: String, systemImage: String, enabled: Bool,
      perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled
      item.image = Self.menuImage(systemImage, title: title)
      item.representedObject = TranscriptMenuAction(perform)
      return item
    }

    /// Use the menu item’s title as the symbol’s accessibility description.
    private static func menuImage(_ name: String, title: String) -> NSImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: title)
    }

    @objc private func runMenuItem(_ item: NSMenuItem) {
      (item.representedObject as? TranscriptMenuAction)?.perform()
    }
  }

  /// A user message's bubble: a rounded fill behind the text.
  final class TranscriptTableBubbleView: NSView {
    var color = NSColor.clear {
      didSet { if color != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      NSBezierPath(
        roundedRect: bounds, xRadius: Theme.Radius.bubble, yRadius: Theme.Radius.bubble
      ).fill()
    }
  }

  /// What a context-menu item runs, held by the item.
  final class TranscriptMenuAction: NSObject {
    let perform: @MainActor () -> Void

    @objc func performAction(_ sender: Any?) { perform() }

    init(_ perform: @escaping @MainActor () -> Void) {
      self.perform = perform
    }
  }

  /// A message's action buttons (Copy, Fork from here, Copy link) and its timestamp, in AppKit,
  /// as ``MessageActionRow`` draws them.
  final class TranscriptMessageActionsView: NSView {
    private(set) var buttons: [TranscriptMessageActionButton] = []
    /// Told when one of the buttons takes or gives up the keyboard.
    var focusChanged: (() -> Void)?
    private var performs: [@MainActor () -> Void] = []
    private let timestamp = NSTextField(labelWithString: "")
    var submitPending: (() -> Void)?
    private var submitButton: NSButton?
    private var awaitingLabel: NSTextField?
    private var shownAwaiting: TranscriptAwaitingPrompt?
    private var copyReset: Task<Void, Never>?
    private var copyIndex: Int?

    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      timestamp.font = .preferredFont(forTextStyle: .caption1)
      timestamp.textColor = .secondaryLabelColor
      addSubview(timestamp)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    /// The buttons' looks, so items that look the same keep their buttons.
    private var shownItems: [ShownItem] = []
    private var shownTimestamp: String?

    private struct ShownItem: Equatable {
      var systemImage: String
      var title: String
      var identifier: String
      var unavailableReason: String?
    }

    /// Whether the row is to show, which a fade out still under way may not show yet.
    private(set) var isShown = false

    /// Fades the actions when animation is enabled and motion is allowed.
    func setShown(_ shown: Bool, animated: Bool) {
      guard shown != isShown || (shown && (isHidden || alphaValue < 1)) else { return }
      isShown = shown
      if !shown, shownAwaiting != nil {
        shownAwaiting = nil
        layOutControls()
      }
      guard animated, Theme.Motion.isEnabled else {
        alphaValue = 1
        isHidden = !shown
        return
      }
      if shown, isHidden {
        alphaValue = 0
        isHidden = false
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = TranscriptMessageActionButton.hoverFade
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().alphaValue = shown ? 1 : 0
      } completionHandler: { [weak self] in
        MainActor.assumeIsolated {
          // A row shown again meanwhile stays.
          guard let self, !self.isShown else { return }
          self.isHidden = true
          self.alphaValue = 1
        }
      }
    }

    /// Shows `items`' buttons and the timestamp; an enabled button under the pointer takes
    /// `hover` behind it.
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
      // A cell shown again, or hovered again, keeps its buttons: only their actions change.
      guard looks != shownItems || stamp != shownTimestamp else {
        if captionChanged { layOutControls() }
        return
      }
      shownItems = looks
      shownTimestamp = stamp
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
        button.contentTintColor = .secondaryLabelColor
        button.tag = index
        button.isEnabled = item.unavailableReason == nil
        button.toolTip = item.unavailableReason ?? item.title
        button.setAccessibilityLabel(item.title)
        button.setAccessibilityIdentifier(item.identifier)
        addSubview(button)
        buttons.append(button)
      }
      timestamp.stringValue = stamp ?? ""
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
      let controls: [NSView] = buttons + [timestamp]
      for control in controls {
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
      label.setAccessibilityIdentifier(awaiting.identifier)
      let offset = width - awaiting.width
      label.frame = awaiting.labelFrame.offsetBy(dx: offset, dy: 0)
      if let submission = awaiting.submission, let frame = awaiting.buttonFrame {
        let button = submitButton ?? TranscriptAwaitingPrompt.makeButton()
        if submitButton == nil {
          submitButton = button
          button.target = self
          button.action = #selector(submitNow)
          addSubview(button)
        }
        button.title = submission.title
        button.isEnabled = submission.isEnabled
        button.toolTip = submission.unavailableReason
        button.setAccessibilityHelp(submission.unavailableReason)
        button.setAccessibilityIdentifier(submission.identifier)
        button.frame = frame.offsetBy(dx: offset, dy: 0)
        button.isHidden = false
      } else {
        submitButton?.isHidden = true
      }
    }

    private static var symbols: [String: NSImage] = [:]

    /// The action's symbol, looked up once.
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
      sender.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
      sender.setAccessibilityLabel("Copied")
      copyReset?.cancel()
      copyReset = Task { [weak sender] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5)))
        } catch {
          // A newer copy or the view going away cancelled it; that one shows its own state.
          return
        }
        sender?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
        sender?.setAccessibilityLabel("Copy")
      }
    }
  }

  // MARK: - TranscriptTableTextFlash

  /// A native chat row that can be highlighted when a link opens its message.
  @MainActor
  protocol TranscriptTableFlashCell: TranscriptTableCell {
    var style: TranscriptTableTextStyle { get }
    var flashFrame: CGRect { get }
    var flashView: NSView? { get set }
    var flashingRowID: String? { get set }
    var flashFading: Task<Void, Never>? { get set }
  }

  extension TranscriptTableTextCell: TranscriptTableFlashCell {
    var flashFrame: CGRect {
      contentFrame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
  }

  extension TranscriptTableFlashCell {
    /// Tints the message while `flashedRowID` is the row shown, and stops otherwise.
    func showFlash(_ flashedRowID: String?) {
      guard let id = shown?.id, flashedRowID == id else {
        endFlash()
        return
      }
      guard flashingRowID != id else { return }
      flashingRowID = id
      let view = flashView ?? makeFlashView()
      view.layer?.backgroundColor = flashColor()
      view.frame = flashFrame
      view.alphaValue = 1
      view.isHidden = false
      flashFading?.cancel()
      flashFading = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(.seconds(0.6)))
        } catch {
          return  // The flash ended, or another took over, with a fade of its own.
        }
        self?.fadeFlash()
      }
    }

    /// Takes the tint away at once: the flash ended, or the cell shows another row.
    func endFlash() {
      flashFading?.cancel()
      flashFading = nil
      flashingRowID = nil
      flashView?.isHidden = true
    }

    private func fadeFlash() {
      guard let view = flashView else { return }
      let reduceMotion = style.environment.values?.accessibilityReduceMotion ?? false
      guard Theme.Motion.isEnabled, !reduceMotion else {
        view.alphaValue = 0
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.9
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.animator().alphaValue = 0
      }
    }

    /// The warning color at the flash's strength for the transcript's light or dark look.
    private func flashColor() -> CGColor? {
      guard let values = style.environment.values else { return nil }
      let warning = ThemeColor.warning.resolve(in: values)
      return warning.withAlphaComponent(values.colorScheme == .dark ? 0.24 : 0.16).cgColor
    }

    private func makeFlashView() -> NSView {
      let view = TranscriptTableFlashView()
      view.wantsLayer = true
      view.layer?.cornerRadius = Theme.Radius.medium
      view.layer?.cornerCurve = .continuous
      addSubview(view, positioned: .below, relativeTo: nil)
      flashView = view
      return view
    }
  }

  /// The tint behind a flashed message: it takes no clicks and reads as nothing.
  final class TranscriptTableFlashView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }
  }

  extension TranscriptTableController {
    /// Tint the visible message named by the window’s linked-message focus.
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

  // MARK: - TranscriptTableTextFocus

  /// What the system's assistive settings say, read as a text cell shows its actions; a test
  /// gives its own.
  @MainActor
  struct TranscriptTableAssistive {
    /// Full Keyboard Access allows the message itself to take focus.
    var keyboardNavigates: @MainActor () -> Bool = {
      NSApplication.shared.isFullKeyboardAccessEnabled
    }
    /// VoiceOver keeps message actions visible.
    var voiceOverIsOn: @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
  }

  /// Keyboard focus rings the message and reveals its actions. Keep them visible as focus
  /// moves from the message to one of its controls.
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
      // After the change settles, so the actions see whether focus went to one of them.
      if resigned { focusMoved() }
      return resigned
    }

    /// The actions show again or hide once focus has moved, here or within them.
    func focusMoved() {
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.refreshActions(animated: true) }
      }
    }

    /// Whether the message or one of its actions has the keyboard.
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

  // MARK: - TranscriptTableTextLinks

  /// A message’s workspace citations become links once the session checks their folders.
  extension TranscriptTableTextCell {
    /// Returns link destinations in citation order. An empty result lets the row reuse its
    /// prebuilt text. Changes to the observed listings refresh the row.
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

    /// A listing the shown row read changed: the row shows again with what it found.
    private func linksChanged(_ watch: Int, recheck: Bool) {
      guard watch == linkWatch else { return }
      if recheck { restartLinkCheck() }
      showAgain()
    }

    /// Lists the cited paths' folders for the row just shown, while the cell is in a window.
    func restartLinkCheck() {
      stopLinkCheck()
      startLinkCheck()
    }

    func stopLinkCheck() {
      linkCheck?.cancel()
      linkCheck = nil
    }

    /// Check cited folders while this message is visible, reusing pending and cached listings.
    private func startLinkCheck() {
      guard linkCheck == nil, unsafe window != nil, let message, !message.row.isStreaming,
        !message.split.cited.isEmpty,
        let links = style.environment.values?.workspaceFileLinks
      else { return }
      let cited = message.split.cited
      linkCheck = Task { await links.check(cited) }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { stopLinkCheck() } else { startLinkCheck() }
    }

    /// Route workspace files through the session and other links through the transcript.
    static func openURL(in values: NativeViewContext) -> @MainActor (URL) -> Void {
      let action =
        values.workspaceFileLinks?.openURLAction(fallback: values.openURL) ?? values.openURL
      return { url in action(url) }
    }
  }

  // MARK: - TranscriptTableTextVoiceOver

  /// Expose the message’s available actions to VoiceOver by title.
  extension TranscriptTableTextCell {
    // AppKit's signature makes them optional.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      guard let message, let values = style.environment.values else { return nil }
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions,
        copy: values.copyWithConfirmation)
      return items.filter { $0.unavailableReason == nil }.map { item in
        let perform = item.perform
        return NSAccessibilityCustomAction(name: item.title) {
          // VoiceOver performs an action on the main thread.
          MainActor.assumeIsolated { perform() }
          return true
        }
      }
    }
  }

  extension TranscriptTableController {
    /// Shows or hides the text cells' actions as VoiceOver turns on or off.
    func watchVoiceOver() {
      guard voiceOverWatch == nil else { return }
      voiceOverWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.refreshTextCellActions() }
        }
      }
    }

    /// The text cells on screen show their actions or hide them again.
    func refreshTextCellActions() {
      tableView.enumerateAvailableRowViews { rowView, _ in
        guard rowView.numberOfColumns > 0 else { return }
        (rowView.view(atColumn: 0) as? TranscriptTableTextCell)?.refreshActions()
      }
    }
  }

  // MARK: - TranscriptMessageActionButton

  /// A hoverable action button that keeps its message controls visible while focused.
  final class TranscriptMessageActionButton: NSButton {
    /// Told once the button has taken or given up the keyboard.
    var focusChanged: (() -> Void)?
    /// The highlight's color; `nil` shows none.
    var hoverColor: NSColor?
    private var hoverArea: NSTrackingArea?
    private(set) var isHovered = false

    /// Duration of the hover transition in seconds.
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
      // One area that follows the visible rect, so scrolling rebuilds nothing.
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

    /// Highlight enabled buttons on hover, respecting reduced motion.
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
