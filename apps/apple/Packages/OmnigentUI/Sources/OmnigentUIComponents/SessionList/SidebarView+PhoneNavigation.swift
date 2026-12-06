#if os(iOS)
  import SwiftUI

  enum PhoneSidebarSection {
    case home, projects, allSessions
  }

  extension EnvironmentValues {
    @Entry var isPhoneRecentSession = false
  }

  enum PhoneSidebarStyle {
    static let surface = Color(
      uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
          ? .secondarySystemBackground : UIColor(white: 246 / 255, alpha: 1)
      })
    static let divider = Color(uiColor: .separator).opacity(0.45)
    static let ink = UIColor { traits in
      traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
        ? .label : UIColor(white: 24 / 255, alpha: 1)
    }
    static let caption = Color(
      uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
          ? .secondaryLabel : UIColor(white: 98 / 255, alpha: 1)
      })
    static let rowInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)
  }

  private struct PhoneNavigationLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: 16) {
        configuration.icon.frame(width: 24)
        configuration.title
      }
    }
  }

  extension SidebarView {
    @ViewBuilder var mobileList: some View {
      if let phoneSection {
        PhoneSidebarPages(section: phoneSection) { page in
          phoneList(page: page, section: phoneSection)
            .font(.body)
            .foregroundStyle(Color(uiColor: PhoneSidebarStyle.ink))
            .environment(\.defaultMinListRowHeight, 48)
        }
      } else {
        groupedList
      }
    }

    func phoneNavigation(
      _ section: Binding<PhoneSidebarSection>, close: (() -> Void)? = nil
    ) -> Self {
      var view = self
      view.phoneSection = section
      view.closePhoneSidebar = close
      return view
    }

    @ViewBuilder func phoneList(
      page: PhoneSidebarSection, section: Binding<PhoneSidebarSection>
    ) -> some View {
      switch page {
      case .home:
        phoneHome(section: section)
      case .projects:
        let index = SidebarFamilies.Index(state.list.sessions)
        let expanded = expandedProjects
        PhoneProjectDirectory(projects: state.projects, selection: phoneDestination) { project in
          mobileProjectRows(project, index: index, expanded: expanded.contains(project.id))
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 12, for: .scrollContent)
      case .allSessions:
        groupedList
      }
    }

    private func phoneHome(section: Binding<PhoneSidebarSection>) -> some View {
      List(selection: phoneDestination) {
        Group {
          SidebarNavigationRow(
            item: .newSession, state: state, selection: selection, actions: actions)
          Button {
            section.wrappedValue = .projects
          } label: {
            HStack {
              Label("Projects", systemImage: "folder").neutralSidebarIcon()
              Spacer()
              Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .listRowBackground(Color.clear)
          .accessibilityIdentifier("phone-sidebar-projects")
        }
        .listRowInsets(PhoneSidebarStyle.rowInsets)
        .listRowSeparator(.hidden)
        Section {
          ForEach(SidebarSections.recents(state)) { session in
            row(session, place: .init(family: .standalone, target: nil, detail: nil))
              .environment(\.isPhoneRecentSession, true)
          }
          Button("View all sessions") { section.wrappedValue = .allSessions }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("phone-sidebar-all-sessions")
        } header: {
          Text("Recents").font(.subheadline.weight(.medium))
            .foregroundStyle(PhoneSidebarStyle.caption).textCase(nil)
        }
        .listRowInsets(PhoneSidebarStyle.rowInsets)
        .listRowSeparator(.hidden)
        Section {
          SidebarNavigationRows(
            state: state, selection: selection, actions: actions, showsNewSession: false)
        }
        .listRowInsets(PhoneSidebarStyle.rowInsets)
        .listRowSeparator(.hidden)
        gridSection
      }
      .listStyle(.plain)
      .labelStyle(PhoneNavigationLabelStyle())
      .listSectionSeparator(.hidden)
      .contentMargins(.horizontal, 12, for: .scrollContent)
    }

    // The selected row draws from the detail destination. A tap can reopen that same detail.
    var phoneDestination: Binding<SidebarDestination?> {
      Binding(get: { nil }, set: select)
    }

    @ViewBuilder func phoneHeader(section: Binding<PhoneSidebarSection>) -> some View {
      HStack(spacing: 0) {
        if section.wrappedValue == .home {
          SidebarHeader(state: state, actions: actions, phoneStyle: true)
        } else {
          Button {
            cancelSelection()
            section.wrappedValue = .home
          } label: {
            Image(systemName: "chevron.backward").frame(width: 44, height: 44)
          }
          .accessibilityLabel("Back")
          .accessibilityIdentifier("phone-sidebar-back")
          Text(section.wrappedValue == .projects ? "Projects" : "All sessions")
            .font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          if section.wrappedValue == .projects {
            HStack(spacing: 12) { projectsHeaderButtons }.labelStyle(.iconOnly)
          }
        }
        if let closePhoneSidebar {
          Button(action: closePhoneSidebar) {
            Image(systemName: "sidebar.left").frame(width: 48, height: 48)
              .background(.background, in: Circle())
              .overlay { Circle().strokeBorder(PhoneSidebarStyle.divider) }
          }
          .accessibilityLabel("Close sidebar")
          .accessibilityIdentifier("phone-sidebar-close")
        }
      }
      .buttonStyle(.plain)
      .padding(.trailing, 20)
      .padding(.top, 12)
      .padding(.bottom, 8)
    }
  }

  private struct PhoneSidebarPages<Content: View>: View {
    @Binding var section: PhoneSidebarSection
    @ViewBuilder let content: (PhoneSidebarSection) -> Content

    var body: some View {
      content(section).id(section)
    }
  }

  private struct PhoneProjectDirectory<Rows: View>: View {
    let projects: [SessionProject]
    @Binding var selection: SidebarDestination?
    @ViewBuilder let rows: (SessionProject) -> Rows
    @State private var query = ""

    var body: some View {
      let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let matches =
        text.isEmpty
        ? projects
        : projects.filter {
          $0.name.localizedStandardContains(text)
        }
      return List(selection: $selection) {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
          TextField("Find a project", text: $query).textFieldStyle(.plain)
            .autocorrectionDisabled().submitLabel(.search)
        }
        .listRowInsets(PhoneSidebarStyle.rowInsets)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        ForEach(matches, content: rows)
          .listRowInsets(PhoneSidebarStyle.rowInsets)
          .listRowSeparator(.hidden)
        if matches.isEmpty {
          Text(text.isEmpty ? "No projects" : "No matching projects").foregroundStyle(.secondary)
        }
      }
      .scrollDismissesKeyboard(.interactively)
    }
  }
#endif
