import Foundation
import ServiceManagement

protocol StartupRegistration {
  var status: SMAppService.Status { get }
  func register() throws
  func unregister() throws
}
extension SMAppService: StartupRegistration {}

// One macOS login item; two independently chosen reasons to launch it.
struct Startup: Codable, Equatable {
  static let filename = ".startup.json"
  var monitor = false
  var viewer = false
  var needsLogin: Bool { monitor || viewer }

  func collect(_ status: SMAppService.Status) -> Bool { monitor && status == .enabled }
  func showViewer(atLogin: Bool, status: SMAppService.Status) -> Bool {
    !atLogin || (viewer && status == .enabled)
  }

  static let identifier = "ru.devxops.energy-dashboard"
  static let changed = Notification.Name(identifier + ".startupChanged")
  static func installed(_ outer: URL) -> Bool {
    let path = outer.resolvingSymlinksInPath().deletingLastPathComponent().path
    return (path == "/Applications" || path == FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Applications").resolvingSymlinksInPath().path)
      && Bundle(url: outer)?.bundleIdentifier == identifier
      && Bundle(url: outer)?.executableURL?.lastPathComponent == "EnergyDashboardAgent"
  }

  // Only the outer executable can ask ServiceManagement about its own registration.
  static func control(_ operation: String, in root: URL,
                      service: StartupRegistration = SMAppService.mainApp) throws -> Int {
    let old = try read(root)
    var next = old
    let status = service.status
    switch operation {
    case "monitor-status", "viewer-status":
      let requested = operation == "monitor-status" ? old.monitor : old.viewer
      if status == .requiresApproval && (requested || !old.needsLogin) { return Int(status.rawValue) }
      return requested ? Int(status.rawValue) : 0
    case "monitor-on": next.monitor = true
    case "monitor-off": next.monitor = false
    case "viewer-on": next.viewer = true
    case "viewer-off": next.viewer = false
    default: throw POSIXError(.EINVAL)
    }
    if operation.hasSuffix("-on") {
      if status == .requiresApproval {
        // Record another explicit choice only for an existing local opt-in.
        // This never re-registers the item or grants permission to run it.
        guard old.needsLogin else { throw POSIXError(.EPERM) }
        try next.write(root)
        return Int(status.rawValue)
      }
      if status != .enabled {
        // Never revive another stale opt-in after the OS registration disappeared.
        next = Startup(monitor: operation == "monitor-on", viewer: operation == "viewer-on")
        try service.register()
        guard service.status == .enabled || service.status == .requiresApproval else {
          throw POSIXError(.EACCES)
        }
        do { try next.write(root) } catch { try? service.unregister(); throw error }
        return Int(service.status.rawValue)
      }
    }
    try next.write(root)
    if !next.needsLogin && (status == .enabled || status == .requiresApproval) {
      do { try service.unregister() } catch { try old.write(root); throw error }
    }
    return operation.hasSuffix("-on") ? Int(service.status.rawValue) : 0
  }

  static func read(_ root: URL) throws -> Startup {
    let url = root.appendingPathComponent(filename)
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return Startup() }
      throw CocoaError(.fileReadNoPermission)
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_size <= 1024 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try JSONDecoder().decode(Startup.self, from: Data(contentsOf: url))
  }
  func write(_ root: URL) throws {
    try JSONEncoder().encode(self).write(to: root.appendingPathComponent(Self.filename), options: .atomic)
  }
}
