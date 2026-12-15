import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The file tree keeps its selection, disclosure state and scroll offset while diffs update.
struct PullRequestChangesSidebar {
  let state: PullRequestChangesState
  let actions: PullRequestChangesActions
  let width: NativeValue<CGFloat>
  static let widths: ClosedRange<CGFloat> = 140...560

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestFileTree(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestFileTree)?.show(self, in: context)
  }
}

final class RequestFileTree: NativeLayoutView {
  private let filter = NativeSlot()
  private let list = NativeSlot()
  private let resize = TreeResizeHandle(frame: .zero)
  private let collapsed = NativeValue<Set<String>>.local([])
  private var width = NativeValue<CGFloat>.local(192)
  private let body = NativeStack()

  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(filter)
    body.append(list, share: 1)
    addSubview(body)
    addSubview(resize)
    identify("pr-file-tree")
    resize.change = { [weak self] delta in
      guard let self else { return }
      let range = PullRequestChangesSidebar.widths
      let adjusted = self.width.value + (self.isLayoutRightToLeft ? -delta : delta)
      self.width.value = min(max(adjusted, range.lowerBound), range.upperBound)
      self.invalidateMeasurement()
    }
  }

  func show(_ input: PullRequestChangesSidebar, in context: NativeViewContext) {
    let state = input.state
    width = input.width
    filter.isHidden = !state.offersFilter
    if state.offersFilter {
      PullRequestPathFilterField(value: state.pathFilter, set: input.actions.setPathFilter)
        .show(in: filter, context: context)
    }
    if state.treeLoading {
      list.content = inspectorCentered(inspectorSpinner())
    } else if let message = state.treeMessage {
      let label = contentLabel(message, font: context.font(.callout), color: .secondaryText)
      list.content = NativeScrollPane(
        content: NativeStack(insets: .init(Theme.Spacing.small), views: [label]))
    } else {
      list.mount(
        PullRequestFileOutline(
          files: state.treeFiles, activePath: state.activePath,
          viewedPaths: state.viewedPaths, collapsed: collapsed, jump: input.actions.jumpToFile),
        in: context)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: width.value, height: limit.height ?? 0)
  }

  override func arrange(in rect: CGRect) {
    body.place(in: rect)
    let handle = rect.divided(atDistance: 6, from: isLayoutRightToLeft ? .minXEdge : .maxXEdge)
    resize.place(in: handle.slice)
  }
}

private final class TreeResizeHandle: NativeView {
  var change: (@MainActor (CGFloat) -> Void)?
  #if os(macOS)
    private var previous: CGFloat?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    describeContent("Resize file list")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.splitter)
    #else
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) { previous = event.locationInWindow.x }
    override func mouseUp(with event: NSEvent) { previous = nil }
    override func mouseDragged(with event: NSEvent) {
      guard let previous else { return }
      self.previous = event.locationInWindow.x
      change?(event.locationInWindow.x - previous)
    }

    override func accessibilityPerformIncrement() -> Bool {
      change?(isLayoutRightToLeft ? -16 : 16)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      change?(isLayoutRightToLeft ? 16 : -16)
      return true
    }
  #else
    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
      guard gesture.state == .changed else { return }
      change?(gesture.translation(in: window).x)
      gesture.setTranslation(.zero, in: window)
    }
    override func accessibilityIncrement() { change?(isLayoutRightToLeft ? -16 : 16) }
    override func accessibilityDecrement() { change?(isLayoutRightToLeft ? 16 : -16) }
  #endif
}

/// Path filters share the same native search control in the tree and the inline toolbar.
struct PullRequestPathFilterField {
  let value: String
  let set: (@MainActor (String) -> Void)?

  func show(in slot: NativeSlot, context: NativeViewContext) {
    var small = context
    #if os(macOS)
      small.controlSize = .small
    #endif
    let field = SearchField(
      "Filter files…",
      text: NativeValue(get: { value }, set: { set?($0) }), identifier: "pr-path-filter",
      escape: {
        guard !value.isEmpty else { return false }
        set?("")
        return true
      })
    let controls: BoundControl<SearchField>
    if let current = slot.content?.subviews.first as? BoundControl<SearchField> {
      controls = current
      current.apply(field, in: small)
    } else {
      controls = field.makeView(in: small)
      slot.content = NativeStack(insets: .init(Theme.Spacing.small), views: [controls])
    }
    controls.control.describeContent("Filter changed files")
  }
}

/// The file glyph carrying how a file changed, as the web's `STATUS_META`.
enum PullRequestFileGlyph {
  static func symbol(_ kind: ChangedFileKind) -> String {
    switch kind {
    case .added: "doc.badge.plus"
    case .modified: "doc.badge.ellipsis"
    case .deleted: "doc.badge.minus"
    case .renamed: "arrow.right.doc.on.clipboard"
    }
  }

  static func color(_ kind: ChangedFileKind) -> NativeColor {
    switch kind {
    case .added: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .renamed: .systemBlue
    }
  }
}
