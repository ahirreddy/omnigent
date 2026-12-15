import OmnigentPlatform

#if os(iOS)
  import UIKit

  enum PhoneSidebarSection {
    case home, projects, allSessions
  }

  extension NativeViewContext {
    var isPhoneRecentSession: Bool {
      get { self[IsPhoneRecentSessionOption.self] }
      set { self[IsPhoneRecentSessionOption.self] = newValue }
    }

    private enum IsPhoneRecentSessionOption: NativeContextKey {
      static let defaultValue: Bool = false
    }
  }

  enum PhoneSidebarStyle {
    static let surface = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? .secondarySystemBackground : UIColor(white: 246 / 255, alpha: 1)
    }
    static let divider = UIColor.separator.withAlphaComponent(0.45)
    static let ink = UIColor { traits in
      traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
        ? .label : UIColor(white: 24 / 255, alpha: 1)
    }
    static let caption = UIColor { traits in
      traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
        ? .secondaryLabel : UIColor(white: 98 / 255, alpha: 1)
    }
  }

  extension SidebarView {
    func phoneNavigation(
      _ section: NativeValue<PhoneSidebarSection>, close: (() -> Void)? = nil
    ) -> Self {
      var view = self
      view.phoneSection = section
      view.closePhoneSidebar = close
      return view
    }

    func phoneHeader(section: NativeValue<PhoneSidebarSection>) -> MobilePhoneSidebarHeader {
      MobilePhoneSidebarHeader(
        sidebar: self, page: section.wrappedValue,
        back: {
          cancelSelection()
          section.wrappedValue = .home
        }
      )
    }
  }
#endif
