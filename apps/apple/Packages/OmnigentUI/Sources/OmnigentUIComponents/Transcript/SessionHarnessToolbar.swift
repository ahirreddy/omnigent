import SwiftUI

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

extension EnvironmentValues {
  @Entry var showsModelInSessionToolbar = false
  @Entry var showsApprovalsInSessionToolbar = false

  var usesVerticalSessionToolbar: Bool {
    #if os(iOS)
      if #available(iOS 27.1, *) { return hasDeviceHinge && toolbarVerticalEdge != nil }
    #endif
    return false
  }
}

#if os(iOS)
  struct PhoneInspectorToggle: View {
    @Binding var isPresented: Bool

    var body: some View {
      Button {
        isPresented.toggle()
      } label: {
        Label(
          isPresented ? "Close right sidebar" : "Open right sidebar",
          systemImage: "sidebar.trailing")
      }
      .symbolVariant(isPresented ? .fill : .none)
      .keyboardShortcut(AppShortcuts.rightPanel)
      .accessibilityIdentifier("toggle-inspector")
    }
  }

  @available(iOS 27.1, *)
  struct SessionHarnessToolbar: ToolbarContent {
    let menus: SessionHarnessMenus
    let sessionID: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some ToolbarContent {
      if let menu = menus.configuration, menus.offersModel {
        ToolbarItem(placement: .topBarTrailing) {
          menu.modelToolbarButton(scheme: scheme, scale: scale).id(sessionID)
        }
        .axisBehavior(.verticalPreferred)
        .visibilityPriority(.high)
      }
      if let menu = menus.configuration, menus.offersEffort {
        ToolbarItem(placement: .topBarTrailing) { menu.effortToolbarButton.id(sessionID) }
          .axisBehavior(.verticalPreferred)
          .visibilityPriority(.high)
      }
      if let approval = menus.approval {
        ToolbarItem(placement: .topBarTrailing) { approval.toolbarButton.id(sessionID) }
          .axisBehavior(.verticalPreferred)
          .visibilityPriority(.high)
      }
    }

  }

  /// Horizontal system bars leave the focused conversation a dedicated trailing control column.
  struct SessionHarnessSideColumn: View {
    let menus: SessionHarnessMenus?
    @Binding var showsInspector: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
      ScrollView {
        VStack(spacing: 0) {
          PhoneInspectorToggle(isPresented: $showsInspector)
          if let menus, let menu = menus.configuration, menus.offersModel {
            menu.modelToolbarButton(scheme: scheme, scale: scale)
          }
          if let menus, let menu = menus.configuration, menus.offersEffort {
            menu.effortToolbarButton
          }
          if let approval = menus?.approval { approval.toolbarButton }
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(SideColumnButtonStyle())
        .glassEffect(in: Capsule())
        .padding(.vertical, Theme.Spacing.extraSmall)
      }
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize)
      .frame(width: Theme.Control.target)
      .padding(.trailing, Theme.Spacing.extraSmall)
    }

    private struct SideColumnButtonStyle: ButtonStyle {
      func makeBody(configuration: Configuration) -> some View {
        configuration.label
          .frame(width: Theme.Control.target, height: Theme.Control.target)
          .contentShape(Rectangle())
          .opacity(configuration.isPressed ? 0.6 : 1)
      }
    }
  }

  extension ConfigurationMenu {
    fileprivate func modelToolbarButton(scheme: ColorScheme, scale: CGFloat) -> some View {
      Menu {
        availableChoices {
          agentChoices
          modelChoices
        }
      } label: {
        Label {
          Text("Model")
        } icon: {
          modelImage(scheme: scheme, scale: scale)
        }
      }
      .disabled(configuration.isApplying)
      .accessibilityLabel("Model")
      .accessibilityValue(configuration.modelTitle)
      .accessibilityIdentifier("session-toolbar-model")
    }

    private func modelImage(scheme: ColorScheme, scale: CGFloat) -> Image {
      if let harness = configuration.harness ?? configuration.selectedAgent?.harness,
        let image = AgentHarnessImageKey(identifier: harness, scheme: scheme, scale: scale).image()
      {
        return Image(uiImage: image).renderingMode(.original)
      }
      return Image(systemName: "cpu")
    }

    fileprivate var effortToolbarButton: some View {
      Menu {
        availableChoices { effortChoices }
      } label: {
        Label("Reasoning effort", systemImage: "gauge.with.dots.needle.67percent")
      }
      .disabled(configuration.isApplying)
      .accessibilityValue(configuration.effortTitle ?? configuration.defaultEffortTitle)
      .accessibilityIdentifier("session-toolbar-effort")
    }

  }

  extension NativeApprovalMenu {
    fileprivate var toolbarButton: some View {
      let selection = Binding<String?>(
        get: { modes.selectedID }, set: { id in if let id { choose(id) } })
      return Menu {
        Picker(modes.title, selection: selection) {
          ForEach(options) { option in
            Label {
              Text(option.label)
              if let detail = option.detail { Text(detail) }
            } icon: {
              Image(systemName: option.risk.systemImage)
            }
            .tag(Optional(option.id))
            .disabled(!canSelect(option))
            .accessibilityIdentifier("composer-approval-mode-\(option.id)")
          }
        }.pickerStyle(.inline)
      } label: {
        Label("Approval mode", systemImage: modes.selected?.risk.systemImage ?? "shield")
      }
      .tint(modes.selected?.risk == .fullAccess ? .orange : nil)
      .accessibilityValue(modes.selected?.label ?? "Not reported")
      .accessibilityIdentifier("session-toolbar-approvals")
    }
  }
#endif
