import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only present a confirmation after the provider has supplied the available methods.
final class RequestMergeContent: NativeSlot {
  private struct Target: Equatable {
    let url: String
    let account: String?
  }

  private var target: Target?
  private var awaitingMethods = false

  func show(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, in context: NativeViewContext
  ) {
    let identity = Target(
      url: state.url, account: state.mergeAccounts.first(where: \.selected)?.login)
    if identity != target {
      target = identity
      awaitingMethods = false
    }
    if case .ready = merge {} else { awaitingMethods = false }
    let column = NativeStack(spacing: Theme.Spacing.small, alignment: .start)
    switch merge {
    case .autoMerge:
      column.append(
        contentLabel(
          "This pull request will merge automatically when all requirements are met.",
          font: context.font(.callout)))
      if let disable = extras.actions.disableAutoMerge {
        let action = ContentAction("Disable Auto-Merge", in: context, action: disable)
        action.isEnabled = context.isEnabled && !extras.isBusy
        column.append(action)
      }
    case .checking(let hint):
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      row.append(inspectorSpinner(compact: true))
      row.append(note(hint, in: context), share: 1)
      column.append(row)
    case .blocked(let hint):
      column.append(button(state, merge: merge, extras: extras, blocked: true, in: context))
      column.append(note(hint, in: context))
    case .ready(let hint):
      if !state.mergeAccounts.isEmpty, let choose = extras.actions.setAccount {
        column.append(
          PullRequestAccountPicker(
            title: "Merge as", accounts: state.mergeAccounts,
            isBusy: extras.isBusy, choose: choose
          ).makeView(in: context))
      }
      let unknown = !state.mergeAccounts.isEmpty && identity.account == nil
      column.append(button(state, merge: merge, extras: extras, blocked: unknown, in: context))
      if let hint { column.append(note(hint, in: context)) }
    }
    content = column
    if awaitingMethods { showMethods(state, identity: identity, extras: extras, in: context) }
  }

  private func note(_ text: String, in context: NativeViewContext) -> NativeView {
    contentLabel(text, font: context.font(.callout), color: .secondaryText)
  }

  private func button(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, blocked: Bool, in context: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let button = ContentAction(
      "Merge…", symbol: "arrow.triangle.merge", in: context
    ) { [weak self] in
      guard let self else { return }
      awaitingMethods = true
      extras.actions.loadMergeMethods?()
      show(state, merge: merge, extras: extras, in: context)
    }
    let tint = PullRequestStatusIcon.color(.ready).resolve(in: context)
    #if os(macOS)
      button.isBordered = true
      button.bezelColor = tint
      button.contentTintColor = nil
    #else
      button.configuration?.background.backgroundColor = tint
      button.configuration?.baseForegroundColor = .white
    #endif
    button.identify("pr-merge")
    button.isEnabled =
      !blocked && context.isEnabled && !extras.isBusy && extras.actions.merge != nil
    row.append(button)
    if awaitingMethods && (extras.mergeMethods == .loading || extras.isBusy) {
      row.append(inspectorSpinner(compact: true))
    }
    return row
  }

  private func showMethods(
    _ state: PullRequestDetailViewState, identity: Target,
    extras: PullRequestPanelExtras, in context: NativeViewContext
  ) {
    if case .failed(let message) = extras.mergeMethods {
      (content as? NativeStack)?.append(
        contentLabel(
          message, font: context.font(.callout),
          color: Theme.failure.resolve(in: context)))
    }
    guard case .loaded(let methods) = extras.mergeMethods, !methods.isEmpty, !extras.isBusy else {
      return
    }
    awaitingMethods = false
    let title = "Merge pull request \(state.numberLabel)?"
    let message =
      "“\(state.title)” will be merged\(identity.account.map { " as \($0)" } ?? ""). "
      + "This can't be undone."
    confirm(title, message: message, methods: methods) { [weak self] method in
      guard self?.target == identity else { return }
      if let account = identity.account, let mergeAs = extras.actions.mergeAs {
        mergeAs(method.id, account)
      } else {
        extras.actions.merge?(method.id)
      }
    }
  }

  private func confirm(
    _ title: String, message: String, methods: [PullRequestChip],
    choose: @escaping @MainActor (PullRequestChip) -> Void
  ) {
    #if os(macOS)
      guard let owner = unsafe window, owner.attachedSheet == nil else { return }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      for method in methods {
        let button = alert.addButton(withTitle: method.title)
        button.keyEquivalent = ""
      }
      let cancel = alert.addButton(withTitle: "Cancel")
      cancel.keyEquivalent = "\r"
      alert.beginSheetModal(for: owner) { response in
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if methods.indices.contains(index) { choose(methods[index]) }
      }
    #else
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for method in methods {
        alert.addAction(UIAlertAction(title: method.title, style: .default) { _ in choose(method) })
      }
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
      containingController?.present(alert, animated: true)
    #endif
  }
}
