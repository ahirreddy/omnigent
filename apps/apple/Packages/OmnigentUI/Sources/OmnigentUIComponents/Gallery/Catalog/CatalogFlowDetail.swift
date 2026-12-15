import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Jump within a scripted flow, or step through it in order.
final class CatalogFlowDetail: NativeLayoutView {
  private let list: NativeScrollPane
  private let main = NativeStack()
  private let session: CatalogSession
  private let navigator: CatalogFlowNavigator
  private let entry: CatalogEntry

  init(
    entry: CatalogEntry, session: CatalogSession, canvas: NativeView, in context: NativeViewContext
  ) {
    self.session = session
    self.entry = entry
    navigator = CatalogFlowNavigator(stepIDs: entry.states.map(\.id), current: session.step)
    let steps = NativeStack(spacing: 10, insets: .init(12))
    list = NativeScrollPane(content: steps)
    super.init(frame: .zero)
    for (index, step) in entry.states.enumerated() {
      let inset: CGFloat = step.branchesFrom == nil ? 0 : Theme.Spacing.large
      let row = NativeStack(
        spacing: 4, insets: .init(top: 6, leading: inset + 6, bottom: 6, trailing: 6))
      let button = ContentAction("\(index+1)  \(step.title)", in: context) {
        session.step = step.id
      }
      button.identify("gallery-step-\(step.id)")
      row.append(button)
      if let note = step.note { row.append(context.formDetail(note)) }
      if index == navigator.index {
        row.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 6)
      }
      steps.append(row)
    }
    main.append(canvas, share: 1)
    main.append(contentDivider())
    main.append(controls(in: context))
    addSubview(list)
    addSubview(main)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func controls(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    let back = ContentAction("Back", symbol: "chevron.backward", in: context) { [weak self] in
      self?.back()
    }
    back.identify("gallery-flow-back")
    back.isEnabled = navigator.canGoBack
    let next = ContentAction("Next", symbol: "chevron.forward", in: context) { [weak self] in
      self?.advance()
    }
    next.identify("gallery-flow-next")
    next.isEnabled = navigator.canGoNext
    #if os(macOS)
      back.keyEquivalent = "["
      next.keyEquivalent = "]"
    #endif
    let position = NativeStack(spacing: 2, alignment: .center)
    position.append(contentLabel(navigator.position, font: context.font(.callout, weight: .medium)))
    if let step = entry.state(navigator.currentID) {
      position.append(context.formDetail(step.title))
    }
    position.identify("gallery-flow-position")
    row.append(back)
    row.append(position, share: 1)
    row.append(next)
    return row
  }

  override func arrange(in rect: CGRect) {
    let width: CGFloat = rect.width >= 650 ? 260 : 0
    list.isHidden = width == 0
    list.place(
      in: CGRect(
        x: isLayoutRightToLeft ? rect.maxX - width : 0, y: 0, width: width, height: rect.height))
    main.place(
      in: CGRect(
        x: isLayoutRightToLeft ? 0 : width, y: 0, width: rect.width - width, height: rect.height))
  }

  @objc private func back() {
    var current = navigator
    current.back()
    session.step = current.currentID
  }

  @objc private func advance() {
    var current = navigator
    current.next()
    session.step = current.currentID
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      var commands: [UIKeyCommand] = []
      if navigator.canGoBack {
        commands.append(UIKeyCommand(input: "[", modifierFlags: .command, action: #selector(back)))
      }
      if navigator.canGoNext {
        commands.append(
          UIKeyCommand(input: "]", modifierFlags: .command, action: #selector(advance)))
      }
      return commands
    }
  #endif
}
