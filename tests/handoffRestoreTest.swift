import Darwin
import Foundation

private struct MissingHandoffRestore: Error {}

#if HANDOFF_MISSING
extension LiveTelemetryBuffer {
  func restoreFromHandoff(in directory: URL, now: UInt64) throws {
    throw MissingHandoffRestore()
  }
}
#endif

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
  exit(1)
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else { fail(message) }
  print("PASS: \(message)")
}

private func scratchDirectory(_ name: String) throws -> URL {
  let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
  let directory = root.appendingPathComponent(
    "\(name.prefix(8))-\(UUID().uuidString.prefix(8))",
    isDirectory: true)
  try FileManager.default.createDirectory(
    at: directory,
    withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  return directory
}

private func socketAddress(_ path: String) throws -> sockaddr_un {
  let bytes = path.utf8CString
  var address = sockaddr_un()
  guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
    throw POSIXError(.ENAMETOOLONG)
  }
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
  withUnsafeMutableBytes(of: &address.sun_path) { destination in
    bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
  }
  return address
}

private func readExactly(_ count: Int, from descriptor: Int32) throws -> Data {
  var data = Data(count: count)
  var offset = 0
  while offset < count {
    let result = data.withUnsafeMutableBytes { bytes in
      Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), count - offset)
    }
    if result < 0 && errno == EINTR { continue }
    guard result > 0 else { throw POSIXError(.EIO) }
    offset += result
  }
  return data
}

private func readFrame(from descriptor: Int32) throws -> Data {
  let header = try readExactly(4, from: descriptor)
  let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  guard count > 0, count <= TelemetryWire.maximumRequestBytes else {
    throw POSIXError(.EMSGSIZE)
  }
  return try readExactly(Int(count), from: descriptor)
}

private func writeFrame(_ payload: Data, to descriptor: Int32) throws {
  var count = UInt32(payload.count).bigEndian
  var frame = Data(bytes: &count, count: 4)
  frame.append(payload)
  var offset = 0
  while offset < frame.count {
    let result = frame.withUnsafeBytes { bytes in
      Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), frame.count - offset)
    }
    if result < 0 && errno == EINTR { continue }
    guard result > 0 else { throw POSIXError(.EIO) }
    offset += result
  }
}

private final class SyntheticHandoffServer: @unchecked Sendable {
  private let path: String
  private let responses: [TelemetryPageResponse]
  private let responseDelay: TimeInterval
  private let queue = DispatchQueue(label: "handoff-test-server")
  private let finished = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var listener: Int32 = -1
  private var failure: Error?
  private(set) var requests: [TelemetryPageRequest] = []

  init(
    path: String,
    responses: [TelemetryPageResponse],
    responseDelay: TimeInterval = 0
  ) {
    self.path = path
    self.responses = responses
    self.responseDelay = responseDelay
  }

  func start(mode: mode_t = 0o600) throws {
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw POSIXError(.ENOTSOCK) }
    var address = try socketAddress(path)
    let addressLength = socklen_t(address.sun_len)
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, addressLength)
      }
    }
    guard result == 0, chmod(path, mode) == 0, Darwin.listen(descriptor, 4) == 0 else {
      let saved = errno
      Darwin.close(descriptor)
      throw POSIXError(POSIXErrorCode(rawValue: saved) ?? .EIO)
    }
    listener = descriptor
    queue.async { [self] in
      defer { finished.signal() }
      do {
        for response in responses {
          let client = Darwin.accept(descriptor, nil, nil)
          guard client >= 0 else { throw POSIXError(.ECONNABORTED) }
          defer { Darwin.close(client) }
          var noSignal: Int32 = 1
          _ = setsockopt(
            client,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSignal,
            socklen_t(MemoryLayout.size(ofValue: noSignal)))
          let request = try TelemetryWireCodec.decodeRequest(readFrame(from: client))
          lock.lock()
          requests.append(request)
          lock.unlock()
          if responseDelay > 0 { Thread.sleep(forTimeInterval: responseDelay) }
          try writeFrame(TelemetryWireCodec.encodeResponse(response), to: client)
        }
      } catch {
        lock.lock()
        failure = error
        lock.unlock()
      }
    }
  }

  func wait() throws {
    guard finished.wait(timeout: .now() + 3) == .success else {
      throw POSIXError(.ETIMEDOUT)
    }
    lock.lock()
    defer { lock.unlock() }
    if let failure { throw failure }
  }

  func stop() {
    let descriptor = listener
    listener = -1
    if descriptor >= 0 {
      _ = Darwin.shutdown(descriptor, SHUT_RDWR)
      Darwin.close(descriptor)
    }
    _ = unlink(path)
  }
}

private func wireSample(
  sequence: UInt64,
  continuous: UInt64,
  name: String = "top-process",
  source: String = "ac",
  wallTimeUnixMilliseconds: Int64? = nil,
  processCount: Int = 1
) -> TelemetryWireSequencedSample {
  var processes: [TelemetryWireProcess] = []
  for index in 0..<processCount {
    let pid = Int32(index) + 123
    let startIdentity = UInt64(index) + 456
    let cpuPercent = Double(index) + 12.5
    let residentBytes = UInt64(index) + 987_654
    processes.append(TelemetryWireProcess(
      pid: pid,
      startIdentity: startIdentity,
      displayName: name,
      cpuPercent: cpuPercent,
      residentBytes: residentBytes))
  }
  let power = TelemetryWirePower(
    registryTimestamp: sequence >= 40 ? sequence - 40 : sequence,
    watts: Double(sequence),
    state: .fresh)
  let temperatures = TelemetryWireTemperatures(
    batteryC: 31, batteryMaxC: 32, cpuC: 61, cpuMaxC: 68)
  let sample = TelemetryWireSample(
    wallTimeUnixMilliseconds:
      wallTimeUnixMilliseconds ?? Int64(1_800_000_000_000 + continuous),
    continuousNanoseconds: continuous,
    source: source,
    power: power,
    batteryPowerWatts: -2.5,
    batteryCurrentMilliamps: -500,
    gapBeforeNanoseconds: sequence == 41 ? 9 : 0,
    temperatures: temperatures,
    processes: processes)
  return TelemetryWireSequencedSample(
    sequence: sequence,
    sample: sample)
}

private func testAbsentSocketIsNoop() throws {
  let directory = try scratchDirectory("handoff-absent")
  defer { try? FileManager.default.removeItem(at: directory) }
  let buffer = LiveTelemetryBuffer(generation: 17)
  buffer.append(
    continuousNanoseconds: 10,
    registryTimestamp: 1,
    inputPowerWatts: 2)
  do {
    try buffer.restoreFromHandoff(in: directory, now: 20)
    try buffer.restoreFromHandoff(
      in: directory.appendingPathComponent("missing", isDirectory: true),
      now: 20)
  } catch {
    fail("an absent .ed-handoff.sock must not throw: \(error)")
  }
  check(
    buffer.generation == 17 && buffer.samples.map(\.sequence) == [0],
    "an absent .ed-handoff.sock leaves the buffer unchanged")
}

private func testHappyPathPreservesHistoryAndResetsContinuity() throws {
  let directory = try scratchDirectory("handoff-happy")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socket = directory.appendingPathComponent(".ed-handoff.sock")
  let server = SyntheticHandoffServer(
    path: socket.path,
    responses: [
      TelemetryPageResponse(
        generation: 700,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100),
          wireSample(sequence: 42, continuous: 110),
        ],
        hasMore: true),
      TelemetryPageResponse(
        generation: 700,
        reset: false,
        samples: [wireSample(sequence: 43, continuous: 120)],
        hasMore: false),
    ])
  try server.start()
  defer { server.stop() }

  var generations = [99 as UInt64]
  let buffer = LiveTelemetryBuffer(
    capacity: 4,
    windowNanoseconds: 1_000,
    generation: 17,
    nextGeneration: { generations.removeFirst() })
  do {
    try buffer.restoreFromHandoff(in: directory, now: 150)
  } catch {
    fail("a valid handoff must restore: \(error)")
  }
  try server.wait()

  check(buffer.generation == 99, "a successful handoff creates a local generation")
  check(
    buffer.samples.map(\.sequence) == [41, 42, 43],
    "handoff preserves contiguous source sequences")
  check(
    buffer.samples.last?.processes
      == [
        LiveProcess(
          pid: 123,
          startIdentity: 456,
          displayName: "top-process",
          cpuPercent: 12.5,
          residentBytes: 987_654)
      ],
    "handoff preserves retained TOP process data")
  check(
    server.requests
      == [
        TelemetryPageRequest(generation: nil, afterSequence: nil, limit: 256),
        TelemetryPageRequest(generation: 700, afterSequence: 42, limit: 256),
      ],
    "handoff requests bounded wire pages with the source cursor")

  buffer.append(
    continuousNanoseconds: 160,
    registryTimestamp: 3,
    inputPowerWatts: 44,
    gapBeforeNanoseconds: 7)
  check(
    buffer.samples.map(\.sequence) == [41, 42, 43, 44],
    "the first fresh sample continues the imported sequence")
  check(
    buffer.samples.last?.gapBeforeNanoseconds == 37,
    "the first fresh sample records the handoff gap once")
  check(
    buffer.samples.last?.power.state == .stale,
    "the restored registry cursor is retained")
}

private func testInvalidPageFailsClosed() throws {
  let directory = try scratchDirectory("handoff-invalid")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socket = directory.appendingPathComponent(".ed-handoff.sock")
  let server = SyntheticHandoffServer(
    path: socket.path,
    responses: [
      TelemetryPageResponse(
        generation: 700,
        reset: false,
        samples: [wireSample(sequence: 0, continuous: 200)],
        hasMore: false)
    ])
  try server.start()
  defer { server.stop() }

  let buffer = LiveTelemetryBuffer(capacity: 4, windowNanoseconds: 1_000, generation: 17)
  buffer.append(
    continuousNanoseconds: 10,
    registryTimestamp: 1,
    inputPowerWatts: 2)
  var refused = false
  do {
    try buffer.restoreFromHandoff(in: directory, now: 150)
  } catch {
    refused = true
  }
  try server.wait()
  check(refused, "invalid handoff metadata is refused")
  check(
    buffer.generation == 17 && buffer.samples.map(\.continuousNanoseconds) == [10],
    "an invalid handoff leaves the existing buffer untouched")
}

private func testValidationMatrix() throws {
  func reject(
    _ label: String,
    responses: [TelemetryPageResponse],
    capacity: Int = 4,
    windowNanoseconds: UInt64 = 1_000,
    now: UInt64 = 150,
    mode: mode_t = 0o600
  ) throws {
    let directory = try scratchDirectory("handoff-matrix")
    defer { try? FileManager.default.removeItem(at: directory) }
    let socket = directory.appendingPathComponent(".ed-handoff.sock")
    let server = SyntheticHandoffServer(path: socket.path, responses: responses)
    try server.start(mode: mode)
    let buffer = LiveTelemetryBuffer(
      capacity: capacity,
      windowNanoseconds: windowNanoseconds,
      generation: 17)
    buffer.append(
      continuousNanoseconds: 10,
      registryTimestamp: 1,
      inputPowerWatts: 2)
    var refused = false
    do {
      try buffer.restoreFromHandoff(in: directory, now: now)
    } catch {
      refused = true
    }
    server.stop()
    try? server.wait()
    check(
      refused && buffer.generation == 17
        && buffer.samples.map(\.continuousNanoseconds) == [10],
      label)
  }

  try reject(
    "non-contiguous sequences fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100),
          wireSample(sequence: 43, continuous: 110),
        ],
        hasMore: false)
    ])
  try reject(
    "generation changes fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [wireSample(sequence: 41, continuous: 100)],
        hasMore: true),
      TelemetryPageResponse(
        generation: 2,
        reset: false,
        samples: [wireSample(sequence: 42, continuous: 110)],
        hasMore: false),
    ])
  try reject(
    "future continuous timestamps fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [wireSample(sequence: 41, continuous: 151)],
        hasMore: false)
    ])
  try reject(
    "history wider than the local window fails closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100),
          wireSample(sequence: 42, continuous: 110),
        ],
        hasMore: false)
    ],
    windowNanoseconds: 5)
  try reject(
    "history above local capacity fails closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100),
          wireSample(sequence: 42, continuous: 110),
        ],
        hasMore: false)
    ],
    capacity: 1)
  try reject(
    "TOP data above 60 processes fails closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [wireSample(sequence: 41, continuous: 100, processCount: 61)],
        hasMore: false)
    ])
  try reject(
    "oversized process names fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100, name: String(repeating: "x", count: 49))
        ],
        hasMore: false)
    ])
  try reject(
    "unexpected supply values fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [wireSample(sequence: 41, continuous: 100, source: "unknown")],
        hasMore: false)
    ])
  try reject(
    "zero wall timestamps fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [
          wireSample(sequence: 41, continuous: 100, wallTimeUnixMilliseconds: 0)
        ],
        hasMore: false)
    ])
  try reject(
    "empty continuation pages fail closed",
    responses: [
      TelemetryPageResponse(
        generation: 1,
        reset: true,
        samples: [],
        hasMore: true)
    ])
  try reject(
    "handoff socket permissions must be exactly 0600",
    responses: [],
    mode: 0o640)
}

private func testStalledRelayTimesOut() throws {
  let directory = try scratchDirectory("handoff-timeout")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socket = directory.appendingPathComponent(".ed-handoff.sock")
  let server = SyntheticHandoffServer(
    path: socket.path,
    responses: [
      TelemetryPageResponse(
        generation: 700,
        reset: true,
        samples: [wireSample(sequence: 41, continuous: 100)],
        hasMore: false)
    ],
    responseDelay: 2.2)
  try server.start()
  defer { server.stop() }

  let buffer = LiveTelemetryBuffer(capacity: 4, windowNanoseconds: 1_000, generation: 17)
  let started = Date()
  var refused = false
  do {
    try buffer.restoreFromHandoff(in: directory, now: 150)
  } catch {
    refused = true
  }
  let elapsed = Date().timeIntervalSince(started)
  try? server.wait()
  check(refused && elapsed < 1.8, "a stalled handoff relay is bounded by an I/O timeout")
  check(
    buffer.generation == 17 && buffer.samples.isEmpty,
    "a timed-out handoff leaves the buffer untouched")
}

@main
private struct HandoffRestoreTests {
  static func main() throws {
    switch CommandLine.arguments.dropFirst().first {
    case "absent": try testAbsentSocketIsNoop()
    case "happy": try testHappyPathPreservesHistoryAndResetsContinuity()
    case "invalid": try testInvalidPageFailsClosed()
    case "matrix": try testValidationMatrix()
    case "timeout": try testStalledRelayTimesOut()
    default: fail("expected absent, happy, invalid, matrix, or timeout test selector")
    }
  }
}
