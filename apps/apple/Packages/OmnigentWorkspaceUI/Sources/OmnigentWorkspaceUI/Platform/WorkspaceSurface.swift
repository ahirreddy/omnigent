public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Re-exported preference observer for callers importing `OmnigentWorkspaceUI`.
public typealias StoredPreference = OmnigentPlatform.StoredPreference
/// Workspace presentation that creates a platform view once and updates it in place.
@MainActor public protocol WorkspaceScreen {
  /// Creates and configures the content view.
  func makeView() -> NativeView
  /// Creates the native view with appearance, renderers, and actions.
  func makeView(in context: NativeViewContext) -> NativeView
  /// Updates an existing view with new model state and context overrides.
  func update(_ view: NativeView, context: NativeViewContext?)
}
extension WorkspaceScreen {
  /// Creates a view configured with `context`.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let view = makeView()
    update(view, context: context)
    return view
  }
  /// Updates `view` with explicit `context`.
  public func update(_ view: NativeView, in context: NativeViewContext) { update(view, context: context) }
  /// Updates `view` keeping its existing context.
  public func update(_ view: NativeView) { update(view, context: nil) }
  func makeBoundView<Surface: WorkspaceSurface>(_ surface: Surface) -> NativeView {
    update(surface)
    return surface
  }
  func updateBoundView<Surface: WorkspaceSurface>(_ view: NativeView, as _: Surface.Type, context: NativeViewContext?, render: @escaping @MainActor (Surface) -> Void) {
    guard let pane = view as? Surface else { return }
    pane.bind(context) { [weak pane] in if let pane { render(pane) } }
  }
}
protocol FrameSurface: WorkspaceSurface { init(frame: CGRect) }
protocol SurfaceScreen: WorkspaceScreen {
  associatedtype Surface: FrameSurface
  func render(in surface: Surface)
}
extension HTMLPreviewControls: FrameSurface {}
extension MarkdownGrid: FrameSurface {}
extension FilePreviewPane: FrameSurface {}
extension ImagePreviewPane: FrameSurface {}
extension PDFPane: FrameSurface {}
extension ModelPane: FrameSurface {}
extension SourcePane: FrameSurface {}
extension DataTablePane: FrameSurface {}
extension SpreadsheetPane: FrameSurface {}
extension FileCommentsPane: FrameSurface {}
extension CommentSheet: FrameSurface {}
extension FileEditorPane: FrameSurface {}
extension CodeEditorPane: FrameSurface {}
extension SurfaceScreen {
  func makeView() -> NativeView { makeBoundView(Surface(frame: .zero)) }
  func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: Surface.self, context: context) { render(in: $0) } }
}
struct WorkspaceKeyBinding {
  let input: String
  var command = true, shift = false, option = false, handleOnMac = false
  var title: String?
  let perform: @MainActor () -> Void
  init(_ input: String, command: Bool = true, shift: Bool = false, option: Bool = false, title: String? = nil, handleOnMac: Bool = false, perform: @escaping @MainActor () -> Void) {
    (self.input, self.command, self.shift, self.option, self.title, self.handleOnMac, self.perform) = (input, command, shift, option, title, handleOnMac, perform)
  }
}
/// Retains a native control hierarchy and follows the models its controls read.
@MainActor public class WorkspaceSurface: NativeObservedSurface {
  enum SaveChoice { case save, discard, cancel }
  var rtl: Bool { isRightToLeft }
  var workspaceKeyBindings: [WorkspaceKeyBinding] { [] }
  var acceptsTouchFocus: Bool { false }
  /// Arranges the surface contents within `rect`.
  public override func arrange(in rect: CGRect) { placeContents() }
  func placeContents() { super.arrange(in: bounds) }
  func performAccessibilityPress() -> Bool { false }
  #if os(macOS)
    /// Handles registered macOS key equivalents for this surface.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let bindings = workspaceKeyBindings.filter(\.handleOnMac)
      guard !bindings.isEmpty, context.isEnabled, !isHiddenOrHasHiddenAncestor,
        let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
      let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
      for binding in bindings where key == binding.input && flags == [binding.command ? .command : [], binding.shift ? .shift : [], binding.option ? .option : []] {
        binding.perform()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
    /// Invokes accessibility press handling on macOS.
    public override func accessibilityPerformPress() -> Bool { performAccessibilityPress() || super.accessibilityPerformPress() }
  #else
    /// Whether this surface accepts first-responder focus on touch platforms.
    public override var canBecomeFirstResponder: Bool { acceptsTouchFocus }
    /// Hardware keyboard commands exposed by this surface.
    public override var keyCommands: [UIKeyCommand] {
      workspaceKeyBindings.enumerated().map { index, binding in
        let flags: UIKeyModifierFlags = [binding.command ? .command : [], binding.shift ? .shift : [], binding.option ? .alternate : []]
        let command = UIKeyCommand(title: binding.title ?? "", action: #selector(handleWorkspaceKey(_:)), input: binding.input, modifierFlags: flags, propertyList: index)
        if let title = binding.title { command.discoverabilityTitle = title }
        return command
      }
    }
    @objc private func handleWorkspaceKey(_ command: UIKeyCommand) {
      let bindings = workspaceKeyBindings
      if let index = command.propertyList as? Int, bindings.indices.contains(index) { bindings[index].perform() }
    }
  #endif
  @discardableResult func askToSave(_ title: String, message: String? = nil, answer: @escaping @MainActor (SaveChoice) -> Void) -> Bool {
    var presentation = context
    if presentation.presentationAnchor == nil { presentation.presentationAnchor = self }
    return presentation.choose(title, message: message, choices: [
      NativeChoice("Save") { answer(.save) }, NativeChoice("Don't Save", role: .destructive) { answer(.discard) },
      NativeChoice("Cancel", role: .cancel) { answer(.cancel) }], animated: WorkspaceTheme.animates)
  }
}
class WorkspaceMeasuredSurface: WorkspaceSurface {
  func measure(_ width: CGFloat, place: Bool) -> CGSize { .zero }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { measure(limit.width ?? bounds.width, place: false) }
  override func placeContents() { _ = measure(bounds.width, place: true) }
}
extension NativeScrollPane { func use(_ context: NativeViewContext) { applyDirection(context) } }
extension NativeWrapRow { func use(_ context: NativeViewContext) { applyDirection(context) } }
final class WorkspacePage: WorkspaceSurface {
  private var identity: ObjectIdentifier?
  private var path: String?
  private var child: NativeView?
  func show(_ screen: any WorkspaceScreen, path: String? = nil, context: NativeViewContext) {
    let type = ObjectIdentifier(type(of: screen))
    if let child, identity == type, self.path == path { screen.update(child, context: context) } else {
      (identity, self.path) = (type, path)
      installChild(\.child, screen.makeView(in: context))
      requestLayout()
    }
  }
  func status(_ context: NativeViewContext) -> WorkspaceStatus {
    let status = child as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
    identity = nil
    status.use(context)
    installChild(\.child, status)
    requestLayout()
    return status
  }
}
struct WorkspaceSavePrompt {
  let title: String
  let message: String?
  let complete: @MainActor (WorkspaceSurface.SaveChoice) async -> Void
  init(_ request: WorkspaceBrowserModel.DocumentClose, browser: WorkspaceBrowserModel) {
    let name = request.edited.first.map { WorkspacePaths.name(of: $0.path) } ?? "the file"
    (title, message) = request.edited.count > 1
      ? ("Save changes to \(request.edited.count) files?", request.edited.map(\.path).joined(separator: "\n"))
      : ("Save changes to \(name)?", "Your changes will be lost if you don't save them.")
    complete = { if $0 == .cancel { browser.pendingClose = nil } else { await browser.finishClose(request, saving: $0 == .save) } }
  }
  init(_ visit: WorkspaceFileVisit, browser: WorkspaceBrowserModel) {
    (title, message) = ("Save changes before leaving this file?", nil)
    complete = { if $0 == .cancel { browser.pendingFileVisit = nil } else { await browser.finishVisit(visit, save: $0 == .save) } }
  }
}
final class WorkspaceStatus: WorkspaceSurface {
  private let title = WorkspaceLabel(style: .title), message = WorkspaceLabel(style: .small, secondary: true)
  private let selectableDetail = NativeSelectableText(font: WorkspaceTextStyle.small.font, secondary: true)
  private let icon = NativeIcon(), action = WorkspaceButton("Try Again"), spinner = NativeSpinner(size: .small, spinning: false)
  private var progress: LoadingCaptionView?
  private var performAction: (() -> Void)?
  private var showsSelectableDetail = false, isInline = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    title.align(.center)
    message.align(.center)
    selectableDetail.alignment = .center
    action.invoke = { [weak self] in self?.performAction?() }
    addSubview(title)
  }
  func loading(_ text: String) {
    guard progress?.title != text else { return }
    let caption = progress ?? LoadingCaptionView(title: text)
    caption.title = text
    installChild(\.progress, caption)
    (title.isHidden, showsSelectableDetail) = (true, false)
    for child: NativeView in [message, selectableDetail, action, icon] { child.removeFromSuperview() }
    configureInline(false, loading: false)
    requestLayout()
  }
  func failure(_ error: WorkspaceFailure, retry: (() -> Void)? = nil) { show(error.presentationTitle, symbol: error.symbol, detail: error.displayMessage, selectable: true, perform: retry) }
  func show(_ text: String, symbol: String? = nil, detail: String = "", selectable: Bool = false, button: String = "Try Again", buttonID: String? = nil, inline: Bool = false, perform: (() -> Void)? = nil) {
    installChild(\.progress, nil)
    display(icon, when: symbol != nil)
    icon.show(symbol: symbol)
    (title.isHidden, title.value, message.value, selectableDetail.text) = (false, text, detail, detail)
    showsSelectableDetail = selectable && !detail.isEmpty && !inline
    configureInline(inline, loading: inline && symbol == nil)
    display(message, when: !detail.isEmpty && !showsSelectableDetail)
    display(selectableDetail, when: showsSelectableDetail)
    display(action, when: perform != nil)
    performAction = perform
    action.identify(buttonID)
    action.rename(button)
    requestLayout()
  }
  private func configureInline(_ inline: Bool, loading: Bool) {
    if isInline != inline {
      isInline = inline
      title.font = (inline ? WorkspaceTextStyle.heading : .title).font
      title.align(inline ? .natural : .center)
      message.align(inline ? .natural : .center)
    }
    spinner.isSpinning = loading
    spinner.configureAccessibility(label: title.value)
    display(spinner, when: loading)
  }
  override func placeContents() {
    if isInline {
      let (available, headingWidth) = (max(0, bounds.width - 32), max(0, bounds.width - 52))
      let height = max(14, title.height(for: headingWidth))
      position(spinner.isSpinning ? spinner : icon, leading: 16, top: 6 + floor((height - 14) / 2), width: 14, height: 14)
      position(title, leading: 36, top: 6, width: headingWidth, height: height)
      message.place(x: 16, y: height + 10, width: available, height: message.height(for: available))
      return
    }
    if let progress {
      progress.place(in: bounds)
      return
    }
    let width = max(0, min(540, bounds.width - 24))
    let (left, iconHeight, header) = ((bounds.width - width) / 2, CGFloat(icon.image == nil ? 0 : 38), title.height(for: width))
    let button: CGFloat = performAction == nil ? 0 : max(36, action.intrinsicContentSize.height)
    let detailView: NativeView = showsSelectableDetail ? selectableDetail : message
    let detail = min(max(0, bounds.height - iconHeight - header - button - 20), showsSelectableDetail ? selectableDetail.height(for: width) : message.height(for: width))
    let top = max(0, floor((bounds.height - (iconHeight + header + detail + button + (detail > 0 ? 8 : 0))) / 2))
    let detailTop = top + iconHeight + header + (detail > 0 ? 8 : 0)
    icon.place(x: bounds.midX - 15, y: top, width: 30, height: 30)
    title.place(x: left, y: top + iconHeight, width: width, height: header)
    detailView.place(x: left, y: detailTop, width: width, height: detail)
    let span = min(width, action.intrinsicContentSize.width + 12)
    action.place(x: bounds.midX - span / 2, y: detailTop + detail + 4, width: span, height: button)
  }
}
final class WorkspaceNotice: NativeCardView {
  private let icon = NativeIcon(pointSize: 12), message = WorkspaceLabel(style: .caption, secondary: true)
  private let row = NativeStack(.horizontal, spacing: 6, insets: ContentInsets(horizontal: 10, vertical: 5), alignment: .center)
  init(frame: CGRect = .zero) {
    super.init(cornerRadius: 0, borderWidth: 0)
    fillColor = NativeColor.systemYellow.withAlphaComponent(0.12)
    row.append(icon, fixed: 14)
    row.append(message, share: 1)
    content = row
  }
  func show(_ text: String, symbol: String = "exclamationmark.triangle") {
    icon.show(symbol: symbol, pointSize: 12)
    message.value = text
    invalidateMeasurement()
  }
  func height(for width: CGFloat) -> CGFloat { max(24, contentSizeThatFits(width: width).height) }
}
