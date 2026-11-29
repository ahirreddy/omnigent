import Foundation

extension RemoteHostLauncher {
  /// A utilization reading reported by a Linux instance. Memory and disks are measured in bytes.
  nonisolated public struct Resource: Decodable, Sendable {
    /// Resource label, including the mount point for disks.
    public let name: String
    /// Used amount.
    public let used: Double
    /// Available capacity, including the used amount.
    public let total: Double
  }

  /// Reads resource counters over the selected instance's SSH connection.
  public func resources(instanceName: String) async throws -> [Resource] {
    guard management?.inventory?.linuxResources == true else {
      throw LauncherError.invalidConfiguration
    }
    let command = Self.shellCommand(["python3", "-c", Self.resourceProbe])
    let args =
      sshArguments + [
        "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
        "-o", "ClearAllForwardings=yes", command,
      ]
    let output = try await readOutput(instanceName: instanceName, arguments: args)
    guard let line = output.split(whereSeparator: \.isNewline).last else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try JSONDecoder().decode([Resource].self, from: Data(line.utf8))
  }

  private static let resourceProbe = """
    import json, os, shutil, time
    from pathlib import Path
    def cpu():
        values = list(map(int, Path('/proc/stat').read_text().splitlines()[0].split()[1:9]))
        return sum(values), values[3] + values[4]
    before, idle = cpu()
    time.sleep(0.25)
    after, now_idle = cpu()
    ticks = max(after - before, 1)
    rows = [dict(name='CPU', used=100 * (1 - (now_idle - idle) / ticks), total=100)]
    mem = {line.split(':')[0]: int(line.split()[1]) * 1024
           for line in Path('/proc/meminfo').read_text().splitlines()}
    for label, total, free in [('Memory', 'MemTotal', 'MemAvailable'), ('Swap', 'SwapTotal', 'SwapFree')]:
        rows.append(dict(name=label, used=mem[total] - mem[free], total=mem[total]))
    devices = set()
    for mount in ['/', os.path.expanduser('~'), '/persistent', '/home/ephemeral']:
        if not os.path.isdir(mount):
            continue
        device = os.stat(mount).st_dev
        if device in devices:
            continue
        devices.add(device)
        usage = shutil.disk_usage(mount)
        rows.append(dict(name='Disk ' + mount, used=usage.used, total=usage.total))
    print(json.dumps(rows))
    """
}
