#if os(macOS)
  import AppKit
  import QuartzCore
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS)
  final class TurnRailMacScroll: NSScrollView {
    private final class Page: NSView {
      override var isFlipped: Bool { true }
    }

    private let page = Page()
    private let ticks = TurnRailMacTicks.Document()
    private let fade = TurnRailFade()
    private var content: TurnRailContent?
    private var follow = TurnRailFollow()
    private var live = false
    private var wheel = false
    private var positioning = false
    private var lastOffset: CGFloat = 0

    init() {
      super.init(frame: .zero)
      borderType = .noBorder
      drawsBackground = false
      hasVerticalScroller = false
      hasHorizontalScroller = false
      automaticallyAdjustsContentInsets = false
      documentView = page
      page.addSubview(ticks)
      wantsLayer = true
      layer?.mask = fade.layer
      contentView.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(moved(_:)), name: NSView.boundsDidChangeNotification,
        object: contentView)
      center.addObserver(
        self, selector: #selector(startLive(_:)),
        name: NSScrollView.willStartLiveScrollNotification,
        object: self)
      center.addObserver(
        self, selector: #selector(endLive(_:)), name: NSScrollView.didEndLiveScrollNotification,
        object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool) {
      content = next
      ticks.show(next, enabled: enabled)
      positionDocument()
    }

    override func layout() {
      super.layout()
      fade.fit(bounds)
      positionDocument()
    }

    private func positionDocument() {
      guard let content, !positioning else { return }
      let viewport = contentView.bounds
      guard !viewport.isEmpty else { return }
      positioning = true
      defer { positioning = false }
      let size = NSSize(width: viewport.width, height: content.documentHeight)
      if page.frame.size != size { page.setFrameSize(size) }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let frame = NSRect(
        x: rtl ? 0 : Theme.Spacing.small, y: TurnRail.fade, width: TurnRail.tickWidth,
        height: CGFloat(content.turns.count) * TurnRail.pitch)
      ticks.fit(to: frame)
      if let target = follow.target(
        for: content, offset: viewport.minY, height: viewport.height, scrolling: live || wheel)
      {
        contentView.scroll(to: NSPoint(x: 0, y: target))
        reflectScrolledClipView(contentView)
      }
    }

    override func scrollWheel(with event: NSEvent) {
      wheel = true
      super.scrollWheel(with: event)
      wheel = false
    }

    @objc private func startLive(_ notification: Notification) { live = true }
    @objc private func endLive(_ notification: Notification) { live = false }

    @objc private func moved(_ notification: Notification) {
      let offset = contentView.bounds.minY
      guard lastOffset != offset else { return }
      lastOffset = offset
      content?.offsetChanged(offset)
      if !positioning, live || wheel, offset < 40 { content?.loadOlder() }
    }
  }
#endif

// MARK: - TurnRailMacTicks

#if os(macOS)
  /// The rail document keeps the visible turns in real buttons at their fixed positions.
  enum TurnRailMacTicks {
    final class Document: NSView {
      private var turns: [TranscriptTurn] = []
      private var firstTickY: CGFloat = 0
      private var indices: [String: Int] = [:]
      private var activeID: String?
      private var hoveredID: String?
      private var buttonsEnabled = true
      private var jump: (String) -> Void = { _ in }
      private var buttons: [String: Tick] = [:]
      private var spare: [Tick] = []
      private static let overscan = 8
      private weak var clip: NSClipView?
      private var drawnRange: Range<Int>?
      private var accessibleTurns: [String: AccessibleTurn] = [:]
      private var accessibleOrder: [AccessibleTurn] = []
      override var isFlipped: Bool { true }

      func show(_ content: TurnRailContent, enabled: Bool) {
        jump = content.jump
        let changed = turns != content.turns
        let reload = changed || buttonsEnabled != enabled
        let previousActive = activeID
        let previousHover = hoveredID
        guard
          changed || activeID != content.markedID || hoveredID != content.hoveredID
            || buttonsEnabled != enabled
        else { return }
        if changed {
          if content.turns.first?.id != turns.first?.id {
            // Keep retained buttons at their local coordinates as older turns arrive.
            if content.turns.count > turns.count, let first = turns.first,
              let nextIndex = content.indices[first.id]
            {
              firstTickY -= CGFloat(nextIndex) * TurnRail.pitch
            } else {
              firstTickY = 0
            }
          }
          turns = content.turns
          indices = content.indices
          accessibleOrder = []
        }
        activeID = content.markedID
        hoveredID = content.hoveredID
        buttonsEnabled = enabled
        if reload {
          drawnRange = nil
          needsLayout = true
        } else {
          let affected = Set(
            [previousActive, previousHover, activeID, hoveredID].compactMap { $0 })
          for id in affected {
            if let button = buttons[id], let turn = button.turn {
              button.show(turn, active: id == activeID, hovered: id == hoveredID)
            }
          }
        }
      }

      func fit(to rect: NSRect) {
        if frame != rect { frame = rect }
        if bounds.origin.y != firstTickY { setBoundsOrigin(NSPoint(x: 0, y: firstTickY)) }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        bindClip()
        drawnRange = nil
        needsLayout = true
      }

      override func layout() {
        super.layout()
        bindClip()
        tile()
      }

      private func bindClip() {
        let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
        guard next !== clip else { return }
        let center = NotificationCenter.default
        if let clip {
          center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        }
        clip = next
        if let next {
          next.postsBoundsChangedNotifications = true
          center.addObserver(
            self, selector: #selector(clipChanged(_:)), name: NSView.boundsDidChangeNotification,
            object: next)
        }
      }

      @objc private func clipChanged(_ notification: Notification) { tile() }

      private func tile() {
        guard let clip else { return }
        let viewport = convert(clip.bounds, from: clip).offsetBy(dx: 0, dy: -bounds.minY)
        let range = TurnRailContent.visibleRange(
          in: viewport, count: turns.count, overscan: Self.overscan)
        guard drawnRange != range else { return }
        drawnRange = range
        let rows = turns[range]
        var reusable = inactiveButtons(excluding: Set(rows.map(\.id)))
        for (offset, turn) in rows.enumerated() {
          let rect = frame(at: range.lowerBound + offset)
          let button: Tick
          if let existing = buttons[turn.id] {
            button = existing
          } else {
            button = reusable.popLast() ?? spare.popLast() ?? Tick(frame: rect)
            button.target = self
            button.action = #selector(press(_:))
            if unsafe button.superview !== self { addSubview(button) }
            buttons[turn.id] = button
          }
          if button.frame != rect { button.frame = rect }
          if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
          button.show(turn, active: turn.id == activeID, hovered: turn.id == hoveredID)
        }
        for button in reusable {
          button.removeFromSuperview()
          if spare.count < 2 * Self.overscan { spare.append(button) }
        }
      }

      /// Keep the keyboard target attached while the viewport moves past it.
      private func inactiveButtons(excluding wanted: Set<String>) -> [Tick] {
        var reusable: [Tick] = []
        let focused = unsafe window?.firstResponder as? Tick
        for (id, button) in buttons where !wanted.contains(id) {
          if focused === button, let index = indices[id] {
            let rect = frame(at: index)
            if button.frame != rect { button.frame = rect }
            if button.isEnabled != buttonsEnabled { button.isEnabled = buttonsEnabled }
            button.show(turns[index], active: id == activeID, hovered: id == hoveredID)
            continue
          }
          buttons[id] = nil
          reusable.append(button)
        }
        return reusable
      }

      private func frame(at index: Int) -> NSRect {
        NSRect(
          x: 0, y: bounds.minY + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
          height: TurnRail.pitch)
      }

      @objc private func press(_ sender: Tick) {
        if let id = sender.turn?.id { jump(id) }
      }

      override func isAccessibilityElement() -> Bool { true }
      override func accessibilityRole() -> NSAccessibility.Role? { .group }
      override func accessibilityChildren() -> [Any] {
        if !accessibleOrder.isEmpty { return accessibleOrder }
        var updated: [String: AccessibleTurn] = [:]
        let children = turns.map { turn in
          let element = accessibleTurns[turn.id] ?? AccessibleTurn(id: turn.id, owner: self)
          element.show(turn.text)
          updated[turn.id] = element
          return element
        }
        accessibleTurns = updated
        accessibleOrder = children
        return children
      }

      fileprivate func moveFocus(from turn: TranscriptTurn, backwards: Bool) -> Bool {
        guard let index = indices[turn.id] else { return false }
        let next = backwards ? index - 1 : index + 1
        guard turns.indices.contains(next) else { return false }
        return focus(turns[next].id)
      }

      @discardableResult
      private func focus(_ id: String) -> Bool {
        guard buttonsEnabled, let index = indices[id],
          let window = unsafe window
        else { return false }
        scrollToVisible(frame(at: index))
        tile()
        guard let button = buttons[id] else { return false }
        return window.makeFirstResponder(button)
      }

    }

  }

  extension TurnRailMacTicks {
    fileprivate final class Tick: NSButton {
      private(set) var turn: TranscriptTurn?
      private var active = false
      private var hovered = false
      @objc dynamic var markWidth: CGFloat = TurnRail.restingTickWidth {
        didSet { needsDisplay = true }
      }

      override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        if key == #keyPath(markWidth) { return CABasicAnimation() }
        return super.defaultAnimation(forKey: key)
      }

      override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        focusRingType = .exterior
        // Expose the labelled button itself in the hosting view's accessibility tree.
        setAccessibilityElement(true)
        cell?.setAccessibilityElement(false)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func show(_ turn: TranscriptTurn, active: Bool, hovered: Bool) {
        if self.turn != turn {
          self.turn = turn
          setAccessibilityLabel(TurnRailContent.label(turn.text))
          setAccessibilityIdentifier(TurnRailContent.identifier(turn.id))
        }
        if self.active != active { setAccessibilitySelected(active) }
        if self.hovered != hovered {
          let width = hovered ? TurnRail.tickWidth : TurnRail.restingTickWidth
          if Theme.Motion.isEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
              context.duration = 0.15
              context.timingFunction = CAMediaTimingFunction(name: .easeOut)
              animator().markWidth = width
            }
          } else {
            markWidth = width
          }
        }
        if self.active != active || self.hovered != hovered {
          self.active = active
          self.hovered = hovered
          needsDisplay = true
        }
      }

      // Recycled buttons have no stable AppKit key-view order as the visible range shifts.
      override func keyDown(with event: NSEvent) {
        if event.keyCode == 48,
          event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
          let turn, let owner = unsafe superview as? Document,
          owner.moveFocus(from: turn, backwards: event.modifierFlags.contains(.shift))
        {
          return
        }
        super.keyDown(with: event)
      }

      override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        scrollToVisible(bounds)
        return true
      }

      override func draw(_ dirtyRect: NSRect) {
        let tint =
          active || hovered
          ? NSColor.labelColor : NSColor.secondaryLabelColor.withAlphaComponent(0.4)
        (isEnabled ? tint : NSColor.disabledControlTextColor).setFill()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let line = NSRect(
          x: rtl ? bounds.maxX - markWidth : 0, y: bounds.midY - 1, width: markWidth, height: 2)
        NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill()
      }

      override func accessibilityRole() -> NSAccessibility.Role? { .button }

      override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action else { return false }
        return sendAction(action, to: target)
      }

      override var focusRingMaskBounds: NSRect { bounds }

      override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
      }
    }
  }
  extension TurnRailMacTicks.Document {
    // An assistive client can retain a turn while its visual button is reused for another.
    fileprivate nonisolated final class AccessibleTurn: NSAccessibilityElement {
      let id: String
      private weak var owner: TurnRailMacTicks.Document?
      private var text: String?

      init(id: String, owner: TurnRailMacTicks.Document) {
        self.id = id
        self.owner = owner
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityIdentifier(TurnRailContent.identifier(id))
      }

      func show(_ text: String) {
        guard self.text != text else { return }
        self.text = text
        setAccessibilityLabel(TurnRailContent.label(text))
      }

      override func accessibilityParent() -> Any? { owner }
      override func isAccessibilityElement() -> Bool { true }
      override func isAccessibilitySelected() -> Bool {
        MainActor.assumeIsolated { [owner, id] in owner?.activeID == id }
      }
      override func isAccessibilityEnabled() -> Bool {
        MainActor.assumeIsolated { [owner] in owner?.buttonsEnabled == true }
      }
      override func isAccessibilityFocused() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let button = owner?.buttons[id] else { return false }
          return unsafe owner?.window?.firstResponder === button
        }
      }
      override func setAccessibilityFocused(_ focused: Bool) {
        if focused { MainActor.assumeIsolated { [owner, id] in _ = owner?.focus(id) } }
      }
      override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, owner.buttonsEnabled, owner.indices[id] != nil
          else { return false }
          owner.jump(id)
          return true
        }
      }

      override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [owner, id] in
          guard let owner, let window = unsafe owner.window,
            let index = owner.indices[id]
          else { return .zero }
          let rect = owner.frame(at: index)
          return window.convertToScreen(owner.convert(rect, to: nil))
        }
      }
    }
  }
#endif

// MARK: - TurnRailMobileScroll

#if os(iOS)
  final class TurnRailMobileScroll: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let ticks = TurnRailMobileTicks()
    private let fade = TurnRailFade()
    private var follow = TurnRailFollow()
    private var positioning = false
    private var lastOffset: CGFloat = 0

    init() {
      super.init(frame: .zero)
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.showsVerticalScrollIndicator = false
      scroll.showsHorizontalScrollIndicator = false
      scroll.scrollsToTop = false
      scroll.alwaysBounceVertical = true
      scroll.delegate = self
      addSubview(scroll)
      scroll.addSubview(ticks)
      layer.mask = fade.layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      ticks.show(next, enabled: enabled, reduceMotion: reduceMotion)
      positionDocument()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if scroll.frame != bounds { scroll.frame = bounds }
      fade.fit(bounds)
      positionDocument()
    }

    private func positionDocument() {
      guard !positioning, let content = ticks.content, !scroll.bounds.isEmpty else { return }
      positioning = true
      let offset = scroll.contentOffset.y
      let size = CGSize(width: scroll.bounds.width, height: content.documentHeight)
      if ticks.frame.size != size { ticks.frame = CGRect(origin: .zero, size: size) }
      if scroll.contentSize != size { scroll.contentSize = size }
      if let target = follow.target(
        for: content, offset: offset, height: scroll.bounds.height,
        scrolling: scroll.isTracking || scroll.isDragging || scroll.isDecelerating)
      {
        scroll.contentOffset = CGPoint(x: 0, y: target)
      }
      positioning = false
      ticks.tile(in: scroll.bounds)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      let offset = scrollView.contentOffset.y
      guard offset != lastOffset else { return }
      lastOffset = offset
      ticks.content?.offsetChanged(offset)
      guard !positioning else { return }
      ticks.tile(in: scrollView.bounds)
      if scrollView.isTracking || scrollView.isDragging, offset < 40 { ticks.content?.loadOlder() }
    }
  }
#endif

// MARK: - TurnRailMobileTick

#if os(iOS)
  final class TurnRailMobileTick: UIButton {
    private let mark = UIView()
    private(set) var key: TurnRailMobileTicks.Key?
    private var turn: TranscriptTurn?
    private var showsHover = false
    private var active = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      // The document exposes stable accessibility elements even when these buttons are reused.
      isAccessibilityElement = false
      mark.isUserInteractionEnabled = false
      mark.layer.cornerRadius = 1
      addSubview(mark)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ turn: TranscriptTurn, key: TurnRailMobileTicks.Key, content: TurnRailContent,
      enabled: Bool, reduceMotion: Bool
    ) {
      let active = key.id == content.markedID
      let hovered = key.id == content.hoveredID
      let sameTurn = self.key == key
      guard
        !sameTurn || self.turn != turn || self.active != active || self.showsHover != hovered
          || isEnabled != enabled
      else { return }
      self.key = key
      self.active = active
      if self.turn != turn {
        self.turn = turn
        accessibilityIdentifier = TurnRailContent.identifier(turn.id)
        accessibilityLabel = TurnRailContent.label(turn.text)
      }
      if isEnabled != enabled { isEnabled = enabled }
      mark.backgroundColor =
        enabled && (active || hovered) ? .label : UIColor.secondaryLabel.withAlphaComponent(0.4)
      guard self.showsHover != hovered else { return }
      self.showsHover = hovered
      if sameTurn, Theme.Motion.isEnabled, !reduceMotion {
        UIView.animate(
          withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]
        ) {
          self.placeMark()
        }
      } else {
        mark.layer.removeAllAnimations()
        placeMark()
      }
    }

    func retire() {
      key = nil
      isEnabled = false
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      placeMark()
    }

    private func placeMark() {
      let width = showsHover ? TurnRail.tickWidth : TurnRail.restingTickWidth
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      mark.frame = CGRect(
        x: rtl ? bounds.maxX - width : 0, y: bounds.midY - 1, width: width, height: 2)
    }
  }

  final class TurnRailMobileElement: UIAccessibilityElement {
    let key: TurnRailMobileTicks.Key
    private(set) weak var document: TurnRailMobileTicks?

    init(key: TurnRailMobileTicks.Key, document: TurnRailMobileTicks) {
      self.key = key
      self.document = document
      super.init(accessibilityContainer: document)
      isAccessibilityElement = true
      accessibilityIdentifier = TurnRailContent.identifier(key.id)
    }

    override var accessibilityLabel: String? {
      get {
        guard let document, let index = document.index(of: key), let content = document.content
        else { return nil }
        return TurnRailContent.label(content.turns[index].text)
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityTraits: UIAccessibilityTraits {
      get {
        var traits: UIAccessibilityTraits = [.button]
        if document?.content?.markedID == key.id { traits.insert(.selected) }
        if document?.buttonsEnabled != true { traits.insert(.notEnabled) }
        return traits
      }
      set { super.accessibilityTraits = newValue }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
      get {
        guard let document, let index = document.index(of: key) else { return .null }
        return document.rect(at: index)
      }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }

    override func accessibilityActivate() -> Bool { document?.activate(key) == true }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      guard let document, let scroll = document.superview as? UIScrollView,
        let index = document.index(of: key)
      else { return }
      scroll.scrollRectToVisible(document.rect(at: index), animated: false)
    }
  }
#endif

// MARK: - TurnRailMobileTicks

#if os(iOS)
  final class TurnRailMobileTicks: UIView {
    struct Key: Hashable {
      let id: String
      let occurrence: Int
    }

    private(set) var content: TurnRailContent?
    private(set) var buttonsEnabled = true
    private var reduceMotion = false
    private var repeats: [Int: Key] = [:]
    private var repeatIndices: [Key: Int] = [:]
    private var buttons: [Key: TurnRailMobileTick] = [:]
    private var spare: [TurnRailMobileTick] = []
    private var accessible: [Key: TurnRailMobileElement] = [:]
    private var drawnRange: Range<Int>?
    private var lastRTL = false
    private static let overscan = 4

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      accessibilityContainerType = .list
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      let changed = next.turns != content?.turns
      if changed || next.markedID != content?.markedID || next.hoveredID != content?.hoveredID
        || enabled != buttonsEnabled || reduceMotion != self.reduceMotion
      {
        drawnRange = nil
      }
      content = next
      buttonsEnabled = enabled
      self.reduceMotion = reduceMotion
      if changed {
        indexRepeatedTurns(in: next)
        if !accessible.isEmpty { accessible = accessible.filter { index(of: $0.key) != nil } }
      }
    }

    private func indexRepeatedTurns(in content: TurnRailContent) {
      repeats.removeAll(keepingCapacity: true)
      repeatIndices.removeAll(keepingCapacity: true)
      guard content.indices.count != content.turns.count else { return }
      var counts: [String: Int] = [:]
      for (index, turn) in content.turns.enumerated() where content.indices[turn.id] != index {
        counts[turn.id, default: 0] += 1
        let key = Key(id: turn.id, occurrence: counts[turn.id, default: 0])
        repeats[index] = key
        repeatIndices[key] = index
      }
    }

    private func key(at index: Int, in content: TurnRailContent) -> Key {
      repeats[index] ?? Key(id: content.turns[index].id, occurrence: 0)
    }

    func index(of key: Key) -> Int? {
      key.occurrence == 0 ? content?.indices[key.id] : repeatIndices[key]
    }

    func rect(at index: Int) -> CGRect {
      CGRect(
        x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : Theme.Spacing.small,
        y: TurnRail.fade + CGFloat(index) * TurnRail.pitch, width: TurnRail.tickWidth,
        height: TurnRail.pitch)
    }

    func tile(in viewport: CGRect) {
      guard let content else { return }
      let range = TurnRailContent.visibleRange(
        in: viewport.offsetBy(dx: 0, dy: -TurnRail.fade), count: content.turns.count,
        overscan: Self.overscan)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      guard drawnRange != range || lastRTL != rtl else { return }
      drawnRange = range
      lastRTL = rtl
      let visible = Set(range.map { key(at: $0, in: content) })
      for key in buttons.keys.filter({ !visible.contains($0) }) {
        guard let button = buttons[key] else { continue }
        if button.isFocused, let index = index(of: key) {
          button.frame = rect(at: index)
          button.show(
            content.turns[index], key: key, content: content, enabled: buttonsEnabled,
            reduceMotion: reduceMotion)
          continue
        }
        buttons.removeValue(forKey: key)
        button.retire()
        button.removeFromSuperview()
        if spare.count < visible.count { spare.append(button) }
      }
      for index in range {
        let key = key(at: index, in: content)
        let button = buttons[key] ?? spare.popLast() ?? makeButton()
        if button.superview == nil {
          addSubview(button)
          buttons[key] = button
        }
        let frame = rect(at: index)
        if button.frame != frame { button.frame = frame }
        button.show(
          content.turns[index], key: key, content: content, enabled: buttonsEnabled,
          reduceMotion: reduceMotion)
      }
    }

    private func makeButton() -> TurnRailMobileTick {
      let button = TurnRailMobileTick(frame: .zero)
      button.addTarget(self, action: #selector(press(_:)), for: .primaryActionTriggered)
      return button
    }

    @objc private func press(_ sender: TurnRailMobileTick) {
      if let key = sender.key { _ = activate(key) }
    }

    func activate(_ key: Key) -> Bool {
      guard buttonsEnabled, index(of: key) != nil, let content else { return false }
      content.jump(key.id)
      return true
    }

    override func accessibilityElementCount() -> Int { content?.turns.count ?? 0 }

    override func accessibilityElement(at index: Int) -> Any? {
      guard let content, content.turns.indices.contains(index) else { return nil }
      let key = key(at: index, in: content)
      if let element = accessible[key] { return element }
      let element = TurnRailMobileElement(key: key, document: self)
      accessible[key] = element
      return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
      guard let element = element as? TurnRailMobileElement, element.document === self else {
        return NSNotFound
      }
      return index(of: element.key) ?? NSNotFound
    }
  }
#endif
