#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileSidebarServerMenu: UIViewRepresentable {
    private static let dotSize: CGFloat = 6
    let state: SidebarViewState
    let actions: SidebarActions

    func makeUIView(context: Context) -> Button {
      let button = Button(type: .system)
      button.prepareLabel()
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "server-switcher"
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in
          complete(button?.sections() ?? [])
        }
      ])
      return button
    }

    func updateUIView(_ button: Button, context: Context) {
      let environment = context.environment
      button.source = SidebarServerMenu(
        state: state, actions: actions, locale: environment.locale,
        openSettingsScreen: environment.openSettingsScreen,
        openAppearanceSettings: environment.openAppearanceSettings,
        openNotificationSettings: environment.openNotificationSettings)
      button.isEnabled = environment.isEnabled
      button.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft
        ? .forceRightToLeft : .forceLeftToRight
      button.show(state.currentServer, in: environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Button, context: Context) -> CGSize? {
      let ideal = uiView.titleLabel?.intrinsicContentSize ?? .zero
      let width =
        min(Theme.Control.serverNameWidth, ideal.width) + Self.dotSize + Theme.Spacing.extraSmall
      return CGSize(width: min(width, proposal.width ?? width), height: ideal.height)
    }

    private struct Face: Equatable {
      let name: String?
      let connected: Bool
      let font: UIFont
      let dot: UIColor
      let locale: Locale
    }

    final class Button: UIButton {
      private let statusDot = CALayer()

      fileprivate func prepareLabel() {
        titleLabel?.lineBreakMode = .byTruncatingMiddle
        setTitleColor(.secondaryLabel, for: .normal)
        statusDot.cornerRadius = MobileSidebarServerMenu.dotSize / 2
        layer.addSublayer(statusDot)
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        let size = MobileSidebarServerMenu.dotSize
        let inset = size + Theme.Spacing.extraSmall
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        statusDot.frame = CGRect(
          x: rtl ? bounds.maxX - size : bounds.minX, y: bounds.midY - size / 2, width: size,
          height: size)
        titleLabel?.frame = bounds.inset(
          by: .init(top: 0, left: rtl ? 0 : inset, bottom: 0, right: rtl ? inset : 0))
      }

      fileprivate var source: SidebarServerMenu?
      private var face: Face?

      fileprivate func show(_ server: ServerChoice?, in environment: EnvironmentValues) {
        let connected = server?.isConnected != false
        let traits = UITraitCollection {
          $0.preferredContentSizeCategory = UIContentSizeCategory(environment.dynamicTypeSize)
          $0.legibilityWeight = environment.legibilityWeight == .bold ? .bold : .regular
        }
        let next = Face(
          name: server?.name, connected: connected,
          font: .preferredFont(forTextStyle: .caption1, compatibleWith: traits),
          dot: UIColor((connected ? ThemeColor.success : .secondary).resolve(in: environment))
            .resolvedColor(with: traitCollection),
          locale: environment.locale)
        guard next != face else { return }
        face = next
        titleLabel?.font = next.font
        setTitle(server?.name ?? String(localized: "Server", locale: next.locale), for: .normal)
        statusDot.backgroundColor = next.dot.cgColor
        invalidateIntrinsicContentSize()
        setNeedsLayout()

        let name = server?.name ?? "none"
        accessibilityLabel = String(localized: "Server: \(name)", locale: next.locale)
        accessibilityValue =
          connected
          ? String(localized: "Connected", locale: next.locale)
          : String(localized: "Disconnected", locale: next.locale)
        accessibilityHint = String(
          localized: "Switches the server, connects another, or opens server settings",
          locale: next.locale)
        toolTip = String(
          localized: "Server: \(name). Switch server or open its settings", locale: next.locale)
      }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }

      func sections() -> [UIMenu] {
        guard let source else { return [] }
        return source.groups.compactMap { group in
          guard !group.items.isEmpty else { return nil }
          let actions = group.items.map { item in
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : .disabled, state: item.checked ? .on : .off
            ) { [weak self] _ in
              guard let self, isEnabled, window != nil, let source = self.source else { return }
              item.perform(source)
            }
            action.accessibilityIdentifier = item.identifier
            return action
          }
          return UIMenu(title: group.title ?? "", options: .displayInline, children: actions)
        }
      }
    }
  }
#endif
