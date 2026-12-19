import Foundation

enum Storage {
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let directory = home.appendingPathComponent("Library/Application Support/Energy Dashboard", isDirectory: true)
  static var legacy: Bool {
    ["Library/LaunchAgents/ru.devxops.battery-monitor.plist", "work/tools/battery-monitor/data/.energy-live.sock"].contains {
      FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
    }
  }
  static func prepare() throws {
    guard !legacy, directory.appendingPathComponent(".energy-live.sock").path.utf8.count < 104 else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let attrs = try fm.attributesOfItem(atPath: directory.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory,
          attrs[.ownerAccountID] as? UInt32 == getuid(),
          let mode = attrs[.posixPermissions] as? Int, mode & 0o077 == 0 else {
      throw CocoaError(.fileWriteNoPermission)
    }
  }
}
