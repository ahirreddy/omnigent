import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The focused conversation's pickers use the same choices and callbacks as its composer.
struct SessionHarnessMenus {
  let configuration: ConfigurationMenu?
  let offersModel: Bool
  let offersEffort: Bool
  let approval: NativeApprovalMenu?

  init?(state: ComposerViewState, actions: ComposerActions) {
    guard state.purpose == .session, state.isEditable, !state.isReadOnly else { return nil }
    configuration = state.configuration.map {
      ConfigurationMenu(configuration: $0, actions: actions)
    }
    if let config = state.configuration {
      offersModel =
        (actions.selectModel != nil && !config.visibleModels.isEmpty)
        || (actions.extras.setSmartRouting != nil && config.smartRouting != .unavailable)
      offersEffort =
        actions.selectEffort != nil && !config.efforts.isEmpty && !config.isSmartRoutingOn
    } else {
      offersModel = false
      offersEffort = false
    }
    if let modes = state.approvalModes, let select = actions.extras.selectApprovalMode,
      modes.options.contains(where: \.isSwitchable)
    {
      approval = NativeApprovalMenu(modes: modes, style: .footer, select: select)
    } else {
      approval = nil
    }
    if !offersModel && !offersEffort && approval == nil { return nil }
  }
}

extension NativeViewContext {
  var usesCompactHeightComposer: Bool {
    get { self[CompactHeightComposer.self] }
    set { self[CompactHeightComposer.self] = newValue }
  }

  private enum CompactHeightComposer: NativeContextKey {
    static let defaultValue = false
  }

  var usesPhonePortraitComposer: Bool {
    get { self[UsesPhonePortraitComposerOption.self] }
    set { self[UsesPhonePortraitComposerOption.self] = newValue }
  }

  private enum UsesPhonePortraitComposerOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
  var showsModelInSessionToolbar: Bool {
    get { self[ShowsModelInSessionToolbarOption.self] }
    set { self[ShowsModelInSessionToolbarOption.self] = newValue }
  }

  private enum ShowsModelInSessionToolbarOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
  var showsApprovalsInSessionToolbar: Bool {
    get { self[ShowsApprovalsInSessionToolbarOption.self] }
    set { self[ShowsApprovalsInSessionToolbarOption.self] = newValue }
  }

  private enum ShowsApprovalsInSessionToolbarOption: NativeContextKey {
    static let defaultValue: Bool = false
  }

  var usesVerticalSessionToolbar: Bool {
    get { self[VerticalToolbar.self] }
    set { self[VerticalToolbar.self] = newValue }
  }

  private enum VerticalToolbar: NativeContextKey {
    static let defaultValue = false
  }
}

#if os(iOS)
  struct PhoneInspectorToggle {
    @NativeValue var isPresented: Bool

    var title: String { isPresented ? "Close right sidebar" : "Open right sidebar" }

    func makeView(in context: NativeViewContext) -> NativeView {
      let action = ContentAction(
        title, symbol: isPresented ? "sidebar.trailing.fill" : "sidebar.trailing",
        iconOnly: true, in: context
      ) { isPresented.toggle() }
      return action.named("toggle-inspector")
    }

    var menuEntry: TabMenuEntry {
      .action(
        .init(title: title, symbol: "sidebar.trailing", identifier: "toggle-inspector") {
          isPresented.toggle()
        })
    }
  }

  struct SessionHarnessToolbar {
    let menus: SessionHarnessMenus
    let sessionID: String

    func makeView(in context: NativeViewContext) -> NativeView {
      let column = NativeStack(.vertical, spacing: 6, alignment: .center)
      if let menu = menus.configuration {
        let configuration = menu.configuration
        if menus.offersModel {
          let button = contentMenu("Model", symbol: "cpu", in: context) {
            menu.availableChoices(menu.agentChoices + menu.modelChoices)
          }
          if let harness = configuration.harness ?? configuration.selectedAgent?.harness,
            let image = AgentHarnessImageKey(
              identifier: harness, scheme: context.colorScheme,
              scale: context.displayScale
            ).image()
          {
            button.configuration?.image = image.withRenderingMode(.alwaysOriginal)
          }
          button.isEnabled = !configuration.isApplying
          button.accessibilityValue = configuration.modelTitle
          column.append(button.named("session-toolbar-model"))
        }
        if menus.offersEffort {
          let button = contentMenu(
            "Reasoning effort", symbol: "gauge.with.dots.needle.67percent",
            in: context
          ) { menu.availableChoices(menu.effortChoices) }
          button.isEnabled = !configuration.isApplying
          button.accessibilityValue = configuration.effortTitle ?? configuration.defaultEffortTitle
          column.append(button.named("session-toolbar-effort"))
        }
      }
      if let approval = menus.approval {
        let button = contentMenu(
          "Approval mode", symbol: approval.modes.selected?.risk.systemImage ?? "shield",
          in: context
        ) { approval.toolbarEntries }
        if approval.modes.selected?.risk == .fullAccess { button.tintColor = .systemOrange }
        button.accessibilityValue = approval.modes.selected?.label ?? "Not reported"
        column.append(button.named("session-toolbar-approvals"))
      }
      return column
    }
  }

  extension NativeApprovalMenu {
    var toolbarEntries: [TabMenuEntry] {
      options.map { option in
        .action(
          .init(
            title: option.label,
            symbol: modes.selectedID == option.id ? "checkmark" : option.risk.systemImage,
            identifier: "composer-approval-mode-\(option.id)", help: option.detail,
            enabled: canSelect(option)
          ) {
            choose(option.id)
          })
      }
    }
  }
#endif
