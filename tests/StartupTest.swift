import Foundation
import ServiceManagement

private final class Registration: StartupRegistration {
  var status: SMAppService.Status = .notRegistered
  var result: SMAppService.Status = .enabled
  var registrations = 0
  var removals = 0
  func register() { registrations += 1; status = result }
  func unregister() { removals += 1; status = .notRegistered }
}

@main struct StartupTest {
  static func transitions(_ root: URL) throws {
    for (first, second) in [("monitor", "viewer"), ("viewer", "monitor")] {
      let service = Registration()
      @discardableResult func apply(_ operation: String) throws -> Int {
        try Startup.control(operation, in: root, service: service)
      }
      try Startup().write(root)
      service.status = .requiresApproval
      do { try apply(first + "-on"); fatalError("unclaimed pending item") }
      catch let error as POSIXError where error.code == .EPERM {}
      let unchanged = try Startup.read(root)
      precondition(!unchanged.needsLogin && service.registrations == 0)
      for result in [SMAppService.Status.enabled, .requiresApproval] {
        service.status = .notRegistered
        service.result = result
        let count = service.registrations
        let removals = service.removals
        try apply(first + "-on")
        let inactive = try apply(second + "-status")
        precondition(inactive == 0)
        do {
          let actual = try apply(second + "-on")
          precondition(actual == Int(result.rawValue))
        } catch {
          print("FAIL: cannot add \(second) to \(first), status \(result.rawValue): \(error)")
          exit(1)
        }
        let both = try Startup.read(root)
        precondition(both.monitor && both.viewer && service.registrations == count + 1)
        precondition(both.collect(result) == (result == .enabled))
        precondition(both.showViewer(atLogin: true, status: result) == (result == .enabled))
        try apply(first + "-off")
        let remaining = try apply(second + "-status")
        precondition(remaining == Int(result.rawValue) && service.removals == removals)
        try apply(second + "-off")
        let empty = try Startup.read(root)
        precondition(!empty.needsLogin && service.removals == removals + 1)
      }
      try Startup(monitor: first == "monitor", viewer: first == "viewer").write(root)
      service.result = .enabled
      try apply(second + "-on")
      let stale = try apply(first + "-status")
      precondition(stale == 0)
      try apply(second + "-off")
      print("PASS: shared login \(first) then \(second), including pending and stale states")
    }
  }

  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var state = try Startup.read(root)
    precondition(!state.monitor && !state.viewer)
    precondition(!state.collect(.enabled)) // old GUI login registration is not consent
    precondition(!state.showViewer(atLogin: true, status: .enabled))
    precondition(state.showViewer(atLogin: false, status: .notRegistered))
    state.viewer = true
    precondition(state.needsLogin && !state.collect(.enabled))
    precondition(state.showViewer(atLogin: true, status: .enabled))
    state.monitor = true
    state.viewer = false
    precondition(state.needsLogin && state.collect(.enabled))
    precondition(!state.showViewer(atLogin: true, status: .enabled))
    for status in [SMAppService.Status.requiresApproval, .notFound, .notRegistered] {
      precondition(!state.collect(status))
    }
    try state.write(root)
    let saved = try Startup.read(root)
    precondition(saved == state)
    state.monitor = false
    precondition(!state.needsLogin)
    try state.write(root)
    try Data("broken".utf8).write(to: root.appendingPathComponent(Startup.filename))
    do { _ = try Startup.read(root); fatalError("bad consent accepted") } catch {}
    print("PASS: separate consent, approval, launch, persistence and corruption")
    try transitions(root)
  }
}
