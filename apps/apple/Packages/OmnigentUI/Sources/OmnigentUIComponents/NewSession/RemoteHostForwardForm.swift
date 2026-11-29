import SwiftUI

/// Sets up an SSH forward without exposing either end beyond its loopback interface.
struct RemoteHostForwardForm: View {
  let name: String
  let submit: (UInt16, UInt16, Bool) -> Void
  @State private var local = ""
  @State private var remote = ""
  @State private var reverse = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Forward a port · \(name)").font(.headline)
      Picker("Listen on", selection: $reverse) {
        Text("This Mac").tag(false)
        Text("Remote host").tag(true)
      }
      TextField("Port on this Mac", text: $local)
      TextField("Port on remote host", text: $remote)
      Button("Start Forward") {
        if let local = UInt16(local), let remote = UInt16(remote), local > 0, remote > 0 {
          submit(local, remote, reverse)
        }
      }
      .disabled((UInt16(local) ?? 0) == 0 || (UInt16(remote) ?? 0) == 0)
    }
    .textFieldStyle(.roundedBorder)
    .padding().frame(width: 300)
  }
}
