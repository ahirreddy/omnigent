public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Re-exported preference observer for callers importing `OmnigentWorkspaceUI`.
public typealias StoredPreference = OmnigentPlatform.StoredPreference

typealias WorkspaceRule = NativeRule
typealias WorkspaceSymbol = NativeIcon

/// A workspace presentation creates a platform view once and updates it in place.
@MainActor
public protocol WorkspaceScreen {
  /// Creates and configures the content.
  func makeView() -> NativeView
  /// Creates the native content with the supplied appearance, renderers and actions.
  func makeView(in context: NativeViewContext) -> NativeView
  /// Supplies a new model and any appearance overrides from the containing panel.
  func update(_ view: NativeView, context: NativeViewContext?)
}

extension WorkspaceScreen {
  /// Creates a view with the caller's rendering options and actions.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let view = makeView()
    update(view, context: context)
    return view
  }

  /// Updates the current view using explicit appearance and presentation values.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    update(view, context: context)
  }

  /// Reuses a platform view with its current window and system appearance.
  public func update(_ view: NativeView) { update(view, context: nil) }
}

/// Retains a single native control hierarchy and follows the models its controls read.
@MainActor
public class WorkspaceSurface: NativeObservedSurface {
  enum SaveChoice { case save, discard, cancel }

  var rtl: Bool { isRightToLeft }

  public override func arrange(in rect: CGRect) { placeContents() }

  func placeContents() {}

  #if os(iOS)
    func attach(_ controller: UIViewController) { attachChildController(controller) }
    func detach(_ controller: UIViewController) { detachChildController(controller) }
  #endif

  @discardableResult
  func askToSave(
    _ title: String, message: String? = nil,
    answer: @escaping @MainActor (SaveChoice) -> Void
  ) -> Bool {
    var presentation = context
    if presentation.presentationAnchor == nil { presentation.presentationAnchor = self }
    return presentation.choose(
      title, message: message,
      choices: [
        NativeChoice("Save") { answer(.save) },
        NativeChoice("Don't Save", role: .destructive) { answer(.discard) },
        NativeChoice("Cancel", role: .cancel) { answer(.cancel) },
      ],
      animated: WorkspaceTheme.animates)
  }
}

extension NativeLayoutView {
  /// Applies explicit layout direction overrides to non-observed layout containers.
  fileprivate func applyDirection(_ context: NativeViewContext) {
    #if os(macOS)
      if userInterfaceLayoutDirection != context.layoutDirection {
        userInterfaceLayoutDirection = context.layoutDirection
        requestLayout()
      }
    #else
      let direction: UISemanticContentAttribute =
        context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != direction {
        semanticContentAttribute = direction
        requestLayout()
      }
    #endif
  }
}

extension NativeScrollPane {
  func use(_ context: NativeViewContext) { applyDirection(context) }
}

extension NativeWrapRow {
  func use(_ context: NativeViewContext) { applyDirection(context) }
}

// MARK: - Page & Save Prompt

/// A document, list or status message, retaining its controls when the model updates.
final class WorkspacePage: WorkspaceSurface {
  private var identity: ObjectIdentifier?
  private var path: String?
  private var child: NativeView?

  func show(_ screen: any WorkspaceScreen, path: String? = nil, context: NativeViewContext) {
    let type = ObjectIdentifier(type(of: screen))
    if let child, identity == type, self.path == path {
      screen.update(child, context: context)
    } else {
      identity = type
      self.path = path
      install(screen.makeView(in: context))
    }
  }

  func status(_ context: NativeViewContext) -> WorkspaceStatus {
    let status = child as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
    identity = nil
    status.use(context)
    install(status)
    return status
  }

  private func install(_ view: NativeView) {
    guard child !== view else { return }
    child?.removeFromSuperview()
    child = view
    addSubview(view)
    requestLayout()
  }

  override func placeContents() { child?.place(in: bounds) }
}

struct WorkspaceSavePrompt {
  let title: String
  let message: String?
  let complete: @MainActor (WorkspaceSurface.SaveChoice) async -> Void

  init(_ request: WorkspaceBrowserModel.DocumentClose, browser: WorkspaceBrowserModel) {
    let count = request.edited.count
    if count > 1 {
      title = "Save changes to \(count) files?"
      message = request.edited.map(\.path).joined(separator: "\n")
    } else {
      let name = request.edited.first.map { WorkspacePaths.name(of: $0.path) } ?? "the file"
      title = "Save changes to \(name)?"
      message = "Your changes will be lost if you don't save them."
    }
    complete = { answer in
      if answer == .cancel {
        browser.pendingClose = nil
      } else {
        await browser.finishClose(request, saving: answer == .save)
      }
    }
  }

  init(_ visit: WorkspaceFileVisit, browser: WorkspaceBrowserModel) {
    title = "Save changes before leaving this file?"
    message = nil
    complete = { answer in
      if answer == .cancel {
        browser.pendingFileVisit = nil
      } else {
        await browser.finishVisit(visit, save: answer == .save)
      }
    }
  }
}

// MARK: - Status & Notice

/// Shared placeholder for unavailable content, failures with copyable details, and progress.
final class WorkspaceStatus: WorkspaceSurface {
  private let title = WorkspaceLabel(style: .title)
  private let message = WorkspaceLabel(style: .small, secondary: true)
  private let selectableDetail = NativeSelectableText(
    font: WorkspaceTextStyle.small.font, secondary: true)
  private let icon = NativeIcon()
  private let action = WorkspaceButton("Try Again")
  private var performAction: (() -> Void)?
  private var progress: LoadingCaptionView?
  private var showsSelectableDetail = false
  #if os(macOS)
    private var isInline = false
    private var spinner: NSProgressIndicator?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    title.align(.center)
    message.align(.center)
    selectableDetail.alignment = .center
    addSubview(title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func loading(_ text: String) {
    guard progress?.title != text else { return }
    let caption = progress ?? LoadingCaptionView(title: text)
    caption.title = text
    progress = caption
    display(caption, when: true)
    title.isHidden = true
    showsSelectableDetail = false
    for child in [message, selectableDetail, action, icon] as [NativeView] {
      child.removeFromSuperview()
    }
    #if os(macOS)
      configureInline(false, loading: false)
    #endif
    requestLayout()
  }

  func failure(_ error: WorkspaceFailure, retry: (() -> Void)? = nil) {
    show(
      error.presentationTitle, symbol: error.symbol, detail: error.displayMessage,
      selectable: true, perform: retry)
  }

  func show(
    _ text: String, symbol: String? = nil, detail: String = "", selectable: Bool = false,
    button: String = "Try Again", buttonID: String? = nil, inline: Bool = false,
    perform: (() -> Void)? = nil
  ) {
    progress?.removeFromSuperview()
    progress = nil
    display(icon, when: symbol != nil)
    icon.show(symbol: symbol)
    title.isHidden = false
    title.value = text
    message.value = detail
    selectableDetail.text = detail
    showsSelectableDetail = selectable && !detail.isEmpty && !inline
    #if os(macOS)
      configureInline(inline, loading: inline && symbol == nil)
    #endif
    display(message, when: !detail.isEmpty && !showsSelectableDetail)
    display(selectableDetail, when: showsSelectableDetail)
    display(action, when: perform != nil)
    performAction = perform
    if perform != nil {
      action.invoke = { [weak self] in self?.performAction?() }
    } else {
      action.invoke = nil
    }
    action.identify(buttonID)
    action.rename(button)
    requestLayout()
  }

  #if os(macOS)
    private func configureInline(_ inline: Bool, loading: Bool) {
      if isInline != inline {
        isInline = inline
        title.font = inline ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.title.font
        title.align(inline ? .natural : .center)
        message.align(inline ? .natural : .center)
      }
      if loading, spinner == nil {
        let activity = NSProgressIndicator()
        activity.style = .spinning
        activity.controlSize = .small
        activity.setAccessibilityLabel(title.value)
        addSubview(activity)
        activity.startAnimation(nil)
        spinner = activity
      } else if !loading, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    private func placeInlineHint() {
      let available = max(0, bounds.width - 32)
      let headingWidth = max(0, available - 20)
      let height = max(14, title.height(for: headingWidth))
      let reverse = userInterfaceLayoutDirection == .rightToLeft
      let symbol: NSView = spinner ?? icon
      symbol.place(
        x: reverse ? bounds.width - 30 : 16, y: 6 + floor((height - 14) / 2), width: 14, height: 14)
      title.place(x: reverse ? 16 : 36, y: 6, width: headingWidth, height: height)
      message.place(x: 16, y: height + 10, width: available, height: message.height(for: available))
    }
  #endif

  override func placeContents() {
    #if os(macOS)
      if isInline {
        placeInlineHint()
        return
      }
    #endif
    if let progress {
      progress.place(in: bounds)
      return
    }
    let width = max(0, min(540, bounds.width - 24))
    let left = (bounds.width - width) / 2
    let iconHeight: CGFloat = icon.image == nil ? 0 : 38
    let header = title.height(for: width)
    let button: CGFloat = action.invoke == nil ? 0 : max(36, action.intrinsicContentSize.height)
    let limit = max(0, bounds.height - iconHeight - header - button - 20)
    let detailHeight =
      showsSelectableDetail ? selectableDetail.height(for: width) : message.height(for: width)
    let detail = min(limit, detailHeight)
    let height = iconHeight + header + detail + button + (detail > 0 ? 8 : 0)
    var top = max(0, floor((bounds.height - height) / 2))
    icon.place(x: bounds.midX - 15, y: top, width: 30, height: 30)
    top += iconHeight
    title.place(x: left, y: top, width: width, height: header)
    top += header + (detail > 0 ? 8 : 0)
    let rect = CGRect(x: left, y: top, width: width, height: detail)
    if showsSelectableDetail {
      selectableDetail.place(in: rect)
    } else {
      message.place(in: rect)
    }
    let span = min(width, action.intrinsicContentSize.width + 12)
    action.place(x: bounds.midX - span / 2, y: top + detail + 4, width: span, height: button)
  }
}

final class WorkspaceNotice: NativeCardView {
  private let icon = NativeIcon(pointSize: 12)
  private let message = WorkspaceLabel(style: .caption, secondary: true)
  private let row = NativeStack(
    .horizontal, spacing: 6, insets: ContentInsets(horizontal: 10, vertical: 5),
    alignment: .center)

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

  func height(for width: CGFloat) -> CGFloat {
    max(24, contentSizeThatFits(width: width).height)
  }
}
