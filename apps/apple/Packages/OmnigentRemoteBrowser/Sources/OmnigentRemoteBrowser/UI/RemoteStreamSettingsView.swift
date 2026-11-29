import OmnigentCoreFFI
import SwiftUI

/// Live settings for this tab. Selections move when the host confirms them.
struct RemoteStreamSettingsView: View {
  let store: RemoteBrowserStore
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Video Settings").font(.headline)
        Spacer()
        Button("Done") { dismiss() }
      }
      if let settings = store.liveStreamSettings {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
          choices(settings)
            .disabled(!store.canSendInput || store.pendingStreamChange != nil)
          GridRow {
            Text("Delivered rate")
            if let fps = store.snapshot.stats?.fps, fps.isFinite {
              Text("\(fps.formatted(.number.precision(.fractionLength(1)))) fps")
                .monospacedDigit()
            } else {
              Text("Measuring…").foregroundStyle(.secondary)
            }
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        if store.pendingStreamChange != nil {
          Text("Waiting for the host to confirm…").font(.caption)
        } else if !store.canSendInput {
          Text("Only the person controlling this tab can change its video settings.").font(.caption)
        }
        Text("The host targets at least 30 fps during user control. Idle pages send fewer frames.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        Text("Waiting for the host’s video settings…")
      }
      if let notice = store.notice {
        Text(notice).font(.callout).accessibilityIdentifier("remote-browser.video.notice")
      }
    }
    .padding()
    .onAppear { store.inspectStream(true) }
    .onDisappear { store.inspectStream(false) }
  }

  @ViewBuilder private func choices(_ settings: RemoteBrowserSettings) -> some View {
    GridRow {
      Text("Frame-rate target")
      Picker("Frame-rate target", selection: binding(settings.maxFps, RemoteStreamChange.frameRate))
      {
        ForEach(Set([5, 10, 15, 24, 30, 45, 60, settings.maxFps]).sorted(), id: \.self) { fps in
          Text("\(fps) fps").tag(fps)
        }
      }
      .accessibilityIdentifier("remote-browser.video.fps")
    }
    GridRow {
      Text("Quality")
      Picker("Quality", selection: binding(settings.quality, RemoteStreamChange.quality)) {
        Text("Low").tag(StreamQuality.low)
        Text("Medium").tag(StreamQuality.medium)
        Text("High").tag(StreamQuality.high)
      }
      .accessibilityIdentifier("remote-browser.video.quality")
    }
    GridRow {
      Text("Codec")
      Picker("Codec", selection: binding(settings.codec, RemoteStreamChange.codec)) {
        ForEach(store.snapshot.offeredCodecs, id: \.self) { codec in
          Text(codec.title).tag(codec)
        }
        if !store.snapshot.offeredCodecs.contains(settings.codec) {
          Text(settings.codec.title).tag(settings.codec).disabled(true)
        }
      }
      .accessibilityIdentifier("remote-browser.video.codec")
    }
    GridRow {
      Text("H.264 scale")
      Picker("H.264 scale", selection: binding(settings.scale, RemoteStreamChange.scale)) {
        ForEach(Set([0.25, 0.5, 0.75, 1, settings.scale]).sorted(), id: \.self) { scale in
          Text(scale.formatted(.percent)).tag(scale)
        }
      }
      .disabled(settings.codec == .jpeg)
      .accessibilityIdentifier("remote-browser.video.scale")
    }
  }

  private func binding<Value>(_ value: Value, _ change: @escaping (Value) -> RemoteStreamChange)
    -> Binding<Value>
  {
    Binding(get: { value }, set: { store.changeStream(change($0)) })
  }
}

extension StreamCodec {
  fileprivate var title: String {
    switch self {
    case .auto: "Automatic"
    case .h264: "H.264"
    case .jpeg: "JPEG"
    }
  }
}
