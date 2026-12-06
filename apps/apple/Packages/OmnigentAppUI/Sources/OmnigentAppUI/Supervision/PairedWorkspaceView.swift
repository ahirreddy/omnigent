#if os(iOS)
  import OmnigentPlatform
  import OmnigentServices
  import SwiftUI

  struct PairedWorkspaceView: View {
    let link: PhoneRelayLink
    let disconnect: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var sessions: [PairedWorkspaceReply.Session] = []
    @State private var selection: String?
    @State private var messages: [PairedWorkspaceReply.Message] = []
    @State private var drafts: [String: String] = [:]
    @State private var submitting: Set<String> = []
    @State private var loaded = false
    @State private var failure: String?
    @State private var delivery: String?

    var body: some View {
      NavigationStack {
        List(sessions) { session in
          Button(session.title.isEmpty ? session.id : session.title) {
            messages = []
            loaded = false
            selection = session.id
          }
        }
        .overlay { placeholder(empty: sessions.isEmpty, title: "No sessions") }
        .navigationTitle("Sessions")
        .navigationSubtitle(link.host)
        .toolbar { Button("Disconnect", action: disconnect) }
        .navigationDestination(item: $selection) { id in
          conversation(id)
        }
      }
      .task(id: phase == .active ? selection ?? "" : nil) {
        if phase == .active { await refreshWhileActive() }
      }
      .onChange(of: phase) { _, next in
        if next != .active { failure = nil }
      }
      .alert(
        "Message delivery",
        isPresented: Binding(get: { delivery != nil }, set: { if !$0 { delivery = nil } })
      ) {
        Button("OK") { delivery = nil }
      } message: {
        Text(delivery ?? "")
      }
    }

    private func conversation(_ id: String) -> some View {
      let session = sessions.first { $0.id == id }
      return VStack(spacing: 0) {
        List(messages) { message in
          VStack(alignment: .leading, spacing: 4) {
            Text(message.author).font(.caption.bold()).foregroundStyle(.secondary)
            Text(verbatim: message.text).textSelection(.enabled)
          }
        }
        .overlay { placeholder(empty: messages.isEmpty, title: "No messages") }
        if session?.readOnly == false {
          HStack(alignment: .bottom) {
            TextField(
              "Message", text: Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 }),
              axis: .vertical
            )
            .lineLimit(1...6).textFieldStyle(.roundedBorder)
            Button("Send", systemImage: "arrow.up.circle.fill") { send(id) }
              .labelStyle(.iconOnly)
              .disabled(
                submitting.contains(id)
                  || (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  || failure != nil)
          }.padding()
        }
      }
      .navigationTitle(session?.title ?? "Conversation")
      .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func placeholder(empty: Bool, title: String) -> some View {
      if let failure {
        ContentUnavailableView(
          "Mac workspace unavailable", systemImage: "laptopcomputer", description: Text(failure))
      } else if empty {
        if loaded {
          ContentUnavailableView(title, systemImage: "bubble.left")
        } else {
          ProgressView("Opening Mac workspace…")
        }
      }
    }

    private func refreshWhileActive() async {
      let id = selection
      while !Task.isCancelled {
        if phase == .active {
          do {
            let request: PairedWorkspaceRequest = id.map { .conversation(id: $0) } ?? .sessions
            let reply = try await PhoneRelayRoutes.shared.workspaceRequest(request, through: link)
            try Task.checkCancellation()
            guard selection == id else { return }
            apply(reply)
          } catch {
            if Task.isCancelled { return }
            failure =
              "Check that this Mac is awake, signed in and still sharing on the same network."
          }
          if failure != nil {
            messages = []
            if id == nil { sessions = [] }
          }
        }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
    }

    private func apply(_ reply: PairedWorkspaceReply) {
      failure = nil
      switch reply {
      case .sessions(let list, let ready):
        sessions = list
        loaded = ready
      case .conversation(let rows, let ready):
        messages = rows
        loaded = ready
      case .unavailable(let reason): failure = reason
      case .sent: failure = "The Mac returned an unexpected response."
      }
    }

    private func send(_ id: String) {
      guard let text = drafts[id], submitting.insert(id).inserted else { return }
      Task {
        defer { submitting.remove(id) }
        do {
          let reply = try await PhoneRelayRoutes.shared.workspaceRequest(
            .send(id: id, text: text), through: link)
          switch reply {
          case .sent: if drafts[id] == text { drafts[id] = nil }
          case .unavailable(let reason): delivery = reason
          default:
            delivery =
              "The Mac could not confirm delivery. Check the conversation before sending again."
          }
        } catch {
          delivery =
            "The Mac could not confirm delivery. Check the conversation before sending again."
        }
      }
    }
  }
#endif
