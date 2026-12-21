import Darwin
import Foundation

struct ApplicationMemorySampler {
  static func agentExecutableURL(forDashboardExecutable executable: URL) -> URL {
    // Contents/Helpers/Dashboard.app/Contents/MacOS/EnergyDashboard → outer Contents.
    var contents = executable
    for _ in 0..<5 { contents.deleteLastPathComponent() }
    return contents.appendingPathComponent("MacOS/EnergyDashboardAgent")
  }

  static func agentFootprint(_ pid: pid_t?) -> UInt64 {
    guard let pid, pid > 0, pid != getpid(), let executable = Bundle.main.executableURL else { return 0 }
    let expected = agentExecutableURL(forDashboardExecutable: executable)
    var path = [CChar](repeating: 0, count: 4096)
    func matches() -> Bool {
      proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path) == expected.path
    }
    guard matches() else { return 0 }
    let bytes = physicalFootprint(pid)
    return matches() ? bytes : 0
  }

  static func physicalFootprint(_ pid: pid_t = getpid()) -> UInt64 {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }
    return result == 0 ? usage.ri_phys_footprint : 0
  }

}
