import Foundation

struct ProcessCounter: Equatable {
  let pid: Int32
  let startIdentity: UInt64
  let cumulativeCPUNanoseconds: UInt64
  let residentBytes: UInt64
  let displayName: String
}

private func readLiveProcessCounters() -> [ProcessCounter] {
  var capacity = 256
  while capacity <= 32_768 {
    var rawCounters = [EDProcessCounter](repeating: EDProcessCounter(), count: capacity)
    let count = rawCounters.withUnsafeMutableBufferPointer { buffer in
      ed_read_process_counters(buffer.baseAddress, buffer.count)
    }
    if count >= capacity {
      capacity *= 2
      continue
    }
    return rawCounters.prefix(Int(count)).map { raw in
      let name = withUnsafeBytes(of: raw.display_name) { bytes -> String in
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        return String(decoding: bytes[..<end], as: UTF8.self)
      }
      return ProcessCounter(
        pid: raw.pid,
        startIdentity: raw.start_identity,
        cumulativeCPUNanoseconds: raw.cumulative_cpu_nanoseconds,
        residentBytes: raw.resident_bytes,
        displayName: name)
    }
  }
  return []
}

final class ProcessSampler {
  typealias CounterReader = () -> [ProcessCounter]

  private let readCounters: CounterReader
  private var previous: [LiveProcessIdentity: ProcessCounter] = [:]

  init(readCounters: @escaping CounterReader) {
    self.readCounters = readCounters
  }

  static func live() -> ProcessSampler {
    ProcessSampler(readCounters: readLiveProcessCounters)
  }

  func sample(awakeIntervalNanoseconds: UInt64?) -> [LiveProcess] {
    let counters = readCounters().sorted {
      if $0.pid != $1.pid { return $0.pid < $1.pid }
      return $0.startIdentity < $1.startIdentity
    }
    let current = Dictionary(uniqueKeysWithValues: counters.map {
      (LiveProcessIdentity(pid: $0.pid, startIdentity: $0.startIdentity), $0)
    })
    guard let awakeIntervalNanoseconds, awakeIntervalNanoseconds > 0 else {
      previous = current
      return []
    }
    defer { previous = current }

    return counters.compactMap { counter in
      let identity = LiveProcessIdentity(pid: counter.pid, startIdentity: counter.startIdentity)
      guard let baseline = previous[identity],
        counter.cumulativeCPUNanoseconds >= baseline.cumulativeCPUNanoseconds
      else { return nil }
      let delta = counter.cumulativeCPUNanoseconds - baseline.cumulativeCPUNanoseconds
      return LiveProcess(
        pid: counter.pid,
        startIdentity: counter.startIdentity,
        displayName: counter.displayName,
        cpuPercent: Double(delta) * 100 / Double(awakeIntervalNanoseconds),
        residentBytes: counter.residentBytes)
    }
  }
}
