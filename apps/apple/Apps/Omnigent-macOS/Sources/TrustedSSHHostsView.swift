import OmnigentBrowser
import OmnigentDesktop
import SwiftUI

/// Local preview grants are separate from OpenSSH's host keys.
struct TrustedSSHHostsView: View {
  let hosts: TrustedSSHHosts
  let browser: BrowserEnvironment
  var server: URL?
  @State private var granting: SSHHostRecord?
  @State private var opening: SSHHostRecord?
  @State private var address = ""
  @State private var error: String?
  @State private var preview: BrowserTabModel?
  private var visibleRecords: [SSHHostRecord] {
    if let server { return hosts.records(for: server) }
    return hosts.records
  }

  var body: some View {
    Section {
      if visibleRecords.isEmpty {
        Text("Connect a machine over SSH from Host Manager to verify its identity.")
          .foregroundStyle(.secondary)
      }
      ForEach(visibleRecords) { record in
        HStack {
          VStack(alignment: .leading) {
            Text(record.destination)
            Text(record.server).font(.caption).foregroundStyle(.secondary)
            Text(record.hostID).font(.caption.monospaced()).textSelection(.enabled)
          }
          Spacer()
          if record.trusted {
            Button("Open Preview…") {
              opening = record
              address = ""
              error = nil
            }
            Button("Revoke") { hosts.setTrusted(false, for: record) }
          } else {
            Button("Trust…") { granting = record }
          }
          Button("Forget", role: .destructive) { hosts.forget(record) }
        }
      }
    } header: {
      Text("Trusted Remote Hosts")
    } footer: {
      Text(
        "Trust permits opening a loopback web address that you have already forwarded for this host."
      )
    }
    .confirmationDialog(
      "Trust remote host?",
      isPresented: Binding(get: { granting != nil }, set: { if !$0 { granting = nil } }),
      presenting: granting
    ) { record in
      Button("Trust Host") { hosts.setTrusted(true, for: record) }
    } message: { record in
      Text("Allow forwarded previews for \(record.destination) on \(record.server)?")
    }
    .sheet(item: $opening, onDismiss: closePreview) { record in
      if let preview {
        VStack(alignment: .trailing) {
          Button("Done") { opening = nil }.padding([.top, .trailing])
          BrowserTabContentView(model: preview, environment: browser)
        }.frame(minWidth: 640, minHeight: 420)
      } else {
        VStack(alignment: .leading, spacing: 12) {
          Text("Open Forwarded Preview").font(.headline)
          TextField("http://localhost:3000", text: $address)
          if let error { Text(error).foregroundStyle(.secondary) }
          HStack {
            Spacer()
            Button("Cancel") { opening = nil }.keyboardShortcut(.cancelAction)
            Button("Open") { open(address, for: record) }.keyboardShortcut(.defaultAction)
          }
        }.padding().frame(minWidth: 320)
      }
    }
    .onChange(of: hosts.records) {
      if let record = opening,
        !visibleRecords.contains(where: {
          $0.id == record.id && $0.destination == record.destination && $0.trusted
        })
      {
        opening = nil
      }
    }
  }

  private func closePreview() {
    preview?.close()
    preview = nil
  }

  private func open(_ raw: String, for record: SSHHostRecord) {
    guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
      hosts.permits(url, for: record)
    else {
      error = "Enter an HTTP or HTTPS loopback address for this trusted host."
      return
    }
    preview = browser.makeTab(url: url)
  }
}
