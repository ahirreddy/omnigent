import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct NewSessionOptionsBar {
  let options: NewSessionOptions
  let actions: NewSessionOptionActions
  var integrated = false

  func makeView(in context: NativeViewContext) -> NativeView { LaunchOptions(self, in: context) }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? LaunchOptions)?.refresh(self, in: context)
  }
}

/// Retains the name field and any open picker while catalog changes arrive.
private final class LaunchOptions: NativeSlot {
  private var options: NewSessionOptions
  private var actions: NewSessionOptionActions
  private var context: NativeViewContext
  private let notices = NativeSlot(frame: .zero)
  private let chips = FlowLayout(spacing: Theme.Spacing.small)
  private let name: ContentField
  private var integrated = false
  private var showsName = false
  private let branch = NativeValue.local("")
  private let base = NativeValue.local("")
  private weak var repositories: NativeView?
  private weak var profiles: NativeView?
  private var pickerContext: NativeViewContext?
  #if os(macOS)
    private weak var traySurface: NewSessionSurface?
  #endif

  init(_ value: NewSessionOptionsBar, in context: NativeViewContext) {
    self.context = context
    options = value.options
    actions = value.actions
    name = ContentField("Name (optional)", value: options.name, in: context) { _ in }
    super.init(frame: .zero)
    name.field.identify("new-session-name")
    name.field.describeContent("Session name, optional")
    identify("new-session-options")
    refresh(value, in: context, initial: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func layoutChoices() {
    name.removeFromSuperview()
    let choices: NativeView
    #if os(macOS)
      name.field.isBordered = !integrated
      name.field.isBezeled = !integrated
      name.field.drawsBackground = !integrated
      name.field.font = context.font(integrated ? .callout : .body)
    #endif
    if integrated {
      let row: NativeView
      if showsName {
        let label = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
        label.append(contentIcon("pencil", size: 13))
        label.append(SizedContent(name, width: 120, height: 18))
        row = ContentPair(chips, label, minimumLeading: 240, spacing: Theme.Spacing.small)
      } else {
        row = chips
      }
      let tray = NativeStack(
        insets: .init(
          top: 8, leading: Theme.Spacing.medium, bottom: 7, trailing: Theme.Spacing.medium),
        views: [row])
      #if os(macOS)
        let surface = NewSessionSurface(.workspace, in: context)
        tray.backdrop = surface
        traySurface = surface
      #endif
      choices = tray
    } else {
      let flow = FlowLayout(spacing: Theme.Spacing.small, views: [chips])
      if showsName { flow.addSubview(SizedContent(name, width: 170)) }
      choices = flow
    }
    content = NativeStack(.vertical, spacing: Theme.Spacing.small, views: [notices, choices])
  }

  func refresh(_ next: NewSessionOptionsBar, in context: NativeViewContext, initial: Bool = false) {
    let previous = options
    actions = next.actions
    options = next.options
    self.context = context
    self.context.presentationAnchor = self
    if initial || integrated != next.integrated || showsName != (actions.setName != nil) {
      integrated = next.integrated
      showsName = actions.setName != nil
      layoutChoices()
    }
    name.update(value: options.name) { [weak self] value in self?.actions.setName?(value) }
    name.setEditable(context.isEnabled)
    #if os(macOS)
      traySurface?.configure(in: context)
    #endif
    if let pickerContext {
      if let repositories, let changes = actions.repositories {
        SandboxRepositoriesEditor(state: options.repositories, actions: changes).update(
          repositories, in: pickerContext)
      }
      if let profiles, let state = options.profiles, let changes = actions.profiles {
        SandboxProfileList(state: state, actions: changes, close: pickerContext.dismiss).update(
          profiles, in: pickerContext)
      }
    }
    var prior = previous
    prior.name = options.name
    if initial || prior != options || chips.subviews.isEmpty || previous.name == options.name {
      updateChips()
      updateNotices()
      invalidateMeasurement()
    }
  }

  private func updateChips() {
    for view in chips.subviews { view.removeFromSuperview() }
    if options.isSandbox {
      addSandboxChoices()
    } else {
      chips.addSubview(folderMenu())
      if options.offersWorktrees, actions.selectWorktree != nil { chips.addSubview(worktreeMenu()) }
    }
    if actions.selectProject != nil, !options.projects.isEmpty || options.project != nil {
      let menu = NewSessionProjectMenu(
        project: options.project, projects: options.projects,
        select: { [weak self] in
          self?.actions.selectProject?($0)
        })
      chips.addSubview(menu.makeView(in: context))
    }
    if options.mcpServices != nil, actions.mcpServices != nil {
      chips.addSubview(
        McpLaunchMenu(state: options.mcpServices, actions: actions.mcpServices).makeView(
          in: context))
    }
    if options.isPlanMode {
      chips.addSubview(
        contentCaption("Plan mode", symbol: "doc.text", in: context).named("new-session-plan-mode"))
    }
    #if os(macOS)
      if integrated {
        for case let button as NSButton in chips.subviews {
          button.font = context.font(.callout)
          if let icon = button.image?.withSymbolConfiguration(
            .init(pointSize: 13, weight: .regular))
          {
            button.image = icon
          }
          if button.accessibilityIdentifier() != "new-session-repositories"
            || options.repositories.problem == nil
          {
            button.contentTintColor = .secondaryText
          }
          button.cell?.lineBreakMode = .byTruncatingTail
        }
      }
    #endif
  }

  private func addSandboxChoices() {
    if let repositories = actions.repositories {
      let label = options.repositories.label(name: repositories.repoName)
      let button = ContentAction(
        label, symbol: "arrow.triangle.branch", in: context,
        action: { [weak self] in self?.openRepositories() })
      button.explain(options.repositories.problem ?? "Repositories cloned into the sandbox")
      button.describeContent("Sandbox repositories, \(label)")
      if options.repositories.problem != nil {
        #if os(macOS)
          button.contentTintColor = Theme.warning.resolve(in: context)
        #else
          button.tintColor = Theme.warning.resolve(in: context)
        #endif
      }
      chips.addSubview(button.named("new-session-repositories"))
    }
    if let profiles = options.profiles, let changes = actions.profiles {
      let picker = SandboxProfilePicker(state: profiles, actions: changes)
      chips.addSubview(
        picker.button(in: context) { [weak self] view, sheet in
          self?.profiles = view
          self?.pickerContext = sheet
        })
    }
  }

  private func updateNotices() {
    let messages = NativeStack(.vertical, spacing: Theme.Spacing.small)
    if options.needsHost {
      messages.append(
        notice(
          "No host is connected, so agents can't run yet.", title: "Connect a Host…",
          identifier: "new-session-connect-host", action: actions.connectHost
        ).named("new-session-host-notice"))
    }
    if let text = options.harnessNotice {
      messages.append(
        notice(
          text, title: "Set Up \(options.setUpName ?? "Agent")…",
          identifier: "new-session-harness-setup",
          action: actions.setUpHarness
        ).named("new-session-harness-notice"))
    }
    notices.isHidden = messages.subviews.isEmpty
    notices.content = messages
  }

  private func notice(
    _ text: String, title: String, identifier: String, action: (@MainActor () -> Void)?
  ) -> NativeView {
    let label = contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: context,
      color: Theme.warning.resolve(in: context))
    if let action {
      return ContentPair(label, ContentAction(title, in: context, action: action).named(identifier))
    }
    return label
  }

}

extension LaunchOptions {
  private func folderMenu() -> NativeView {
    let title = options.folder.map { URL(filePath: $0).lastPathComponent } ?? "Choose folder"
    let menu = contentMenu(
      title, symbol: "folder", iconOnly: false, sectionTitle: "Folders", in: context
    ) { [weak self] in
      guard let self else { return [] }
      var items: [TabMenuEntry] = []
      if let browse = actions.browse {
        items.append(
          .action(
            .init(
              title: "Browse Folders…", symbol: "folder.badge.gearshape",
              identifier: "new-session-browse-folders"
            ) { [weak self] in
              guard let self else { return }
              context.presentSheet("Choose a Folder", showsDone: false) { sheet in
                FolderBrowserView(
                  initialPath: options.folder, load: browse,
                  choose: { [weak self] path in
                    self?.actions.selectFolder?(path)
                    sheet.dismiss()
                  }, cancel: sheet.dismiss
                ).makeView(in: sheet)
              }
            }))
      }
      if !items.isEmpty && !options.offeredFolders.isEmpty { items.append(.divider) }
      for folder in options.offeredFolders {
        items.append(
          .action(.init(title: folder) { [weak self] in self?.actions.selectFolder?(folder) }))
      }
      return items
    }
    menu.explain(options.folder ?? "Choose the folder the session works in")
    menu.describeContent("Folder, \(options.folder ?? "none")")
    return menu.named("new-session-folder")
  }

  private func worktreeMenu() -> NativeView {
    let menu = contentMenu(
      options.worktreeTitle, symbol: "arrow.triangle.branch", iconOnly: false,
      sectionTitle: "Existing worktrees", in: context
    ) { [weak self] in
      guard let self else { return [] }
      var items: [TabMenuEntry] = [
        .action(
          .init(title: "No worktree") { [weak self] in self?.actions.selectWorktree?(.none) }),
        .action(
          .init(title: "New Worktree…", symbol: "plus") { [weak self] in self?.openBranch() }),
      ]
      if !options.worktrees.isEmpty { items.append(.divider) }
      for tree in options.worktrees {
        let label = tree.branch ?? URL(filePath: tree.path).lastPathComponent
        items.append(
          .action(
            .init(title: label) { [weak self] in self?.actions.selectWorktree?(.existing(tree)) }))
      }
      return items
    }
    menu.explain("Work in the folder, a new worktree branch, or an existing worktree")
    return menu.named("new-session-worktree")
  }

  private func openBranch() {
    if case .new(let current, let initial) = options.worktree {
      branch.value = current
      base.value = initial
    } else if base.value.isEmpty {
      base.value = options.defaultBaseBranch.trimmingCharacters(in: .whitespaces)
    }
    context.presentSheet(
      "New Worktree", size: CGSize(width: 380, height: 320), showsDone: false,
      content: { sheet in
        NewWorktreeBranchForm(
          branch: branch, base: base, isValidBranch: actions.isValidBranch,
          use: { [weak self] choice in
            self?.actions.selectWorktree?(choice)
            sheet.dismiss()
          }, cancel: sheet.dismiss
        )
        .makeView(in: sheet)
      })
  }

  private func openRepositories() {
    guard let changes = actions.repositories else { return }
    context.presentSheet(
      "Repositories (optional)", size: CGSize(width: 460, height: 420),
      content: { sheet in
        pickerContext = sheet
        let editor = SandboxRepositoriesEditor(state: options.repositories, actions: changes)
          .makeView(in: sheet)
        repositories = editor
        return NativeScrollPane(
          content: NativeStack(.vertical, insets: .init(Theme.Spacing.large), views: [editor]))
      })
  }
}
