#if os(iOS)
  import SwiftUI

  enum PhoneSidebarSection {
    case home, projects, allSessions
  }

  extension SidebarView {
    @ViewBuilder var mobileList: some View {
      if let phoneSection {
        PhoneSidebarPages(section: phoneSection) { page in
          phoneList(page: page, section: phoneSection)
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
        List(selection: phoneDestination) {
          SidebarNavigationRow(
            item: .newSession, state: state, selection: selection, actions: actions)
          Button {
            section.wrappedValue = .projects
          } label: {
            HStack {
              Label("Projects", systemImage: "folder")
              Spacer()
              Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("phone-sidebar-projects")
          Section {
            ForEach(SidebarSections.recents(state)) { session in
              row(session, place: .init(family: .standalone, target: nil, detail: nil))
            }
            Button("View all sessions") { section.wrappedValue = .allSessions }
              .accessibilityIdentifier("phone-sidebar-all-sessions")
          } header: {
            Text("Recents").textCase(nil)
          }
          Section {
            SidebarNavigationRows(
              state: state, selection: selection, actions: actions, showsNewSession: false)
          }
          gridSection
        }
      case .projects:
        let index = SidebarFamilies.Index(state.list.sessions)
        let expanded = expandedProjects
        PhoneProjectDirectory(projects: state.projects, selection: phoneDestination) { project in
          mobileProjectRows(project, index: index, expanded: expanded.contains(project.id))
        }
      case .allSessions:
        groupedList
      }
    }

    // The selected row draws from the detail destination. A tap can reopen that same detail.
    var phoneDestination: Binding<SidebarDestination?> {
      Binding(get: { nil }, set: select)
    }

    @ViewBuilder func phoneHeader(section: Binding<PhoneSidebarSection>) -> some View {
      HStack(spacing: 0) {
        if section.wrappedValue == .home {
          SidebarHeader(state: state, actions: actions)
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
            Image(systemName: "sidebar.left").frame(width: 44, height: 44)
          }
          .accessibilityLabel("Close sidebar")
          .accessibilityIdentifier("phone-sidebar-close")
        }
      }
      .buttonStyle(.plain)
      .padding(.trailing, 4)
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
        ForEach(matches, content: rows)
        if matches.isEmpty {
          Text(text.isEmpty ? "No projects" : "No matching projects").foregroundStyle(.secondary)
        }
      }
      .scrollDismissesKeyboard(.interactively)
    }
  }
#endif
