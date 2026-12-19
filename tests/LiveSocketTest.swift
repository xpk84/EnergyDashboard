import Darwin
import Foundation

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
  exit(1)
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else { fail(message) }
  print("PASS: \(message)")
}

private func sample(_ tick: UInt64) -> TelemetryWireSample {
  TelemetryWireSample(
    continuousNanoseconds: tick,
    power: TelemetryWirePower(registryTimestamp: tick, watts: Double(tick), state: .fresh),
    temperatures: TelemetryWireTemperatures(batteryC: 30, cpuC: 60),
    processes: [
      TelemetryWireProcess(
        pid: Int32(tick),
        startIdentity: tick,
        displayName: "p\(tick)",
        cpuPercent: Double(tick),
        residentBytes: tick * 1_024)
    ])
}

private func snapshot() -> TelemetryWireSnapshot {
  TelemetryWireSnapshot(
    generation: 7,
    samples: (10...12).map {
      TelemetryWireSequencedSample(sequence: $0, sample: sample($0))
    })
}

private func testValidPage() throws {
  let response = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: 7, afterSequence: 10, limit: 2))
  check(response.generation == 7, "valid page retains generation")
  check(!response.reset, "valid continuation does not reset")
  check(response.samples.map(\.sequence) == [11, 12], "valid page starts after the cursor")
  check(!response.hasMore, "valid page reports completion")
}

private func testResetAndEviction() throws {
  let changed = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: 6, afterSequence: 11, limit: 2))
  check(changed.reset, "generation change requests a client reset")
  check(changed.samples.map(\.sequence) == [10, 11], "generation reset starts at oldest sample")
  check(changed.hasMore, "generation reset preserves bounded paging")

  let evicted = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: 7, afterSequence: 5, limit: 2))
  check(evicted.reset, "evicted sequence requests a client reset")
  check(evicted.samples.map(\.sequence) == [10, 11], "eviction reset starts at oldest sample")

  let boundary = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: 7, afterSequence: 9, limit: 2))
  check(!boundary.reset, "cursor immediately before oldest sample is not evicted")
  check(boundary.samples.map(\.sequence) == [10, 11], "oldest boundary remains pageable")

  let initial = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: nil, afterSequence: nil, limit: 1))
  check(initial.reset && initial.samples.map(\.sequence) == [10], "initial page establishes state")
}

private func testPageLimit() {
  for limit: UInt16 in [0, 257] {
    do {
      _ = try TelemetryPageAssembler.makePage(
        snapshot: snapshot(),
        request: TelemetryPageRequest(generation: 7, afterSequence: nil, limit: limit))
      fail("page limit \(limit) should be refused")
    } catch {
      print("PASS: page limit \(limit) is refused")
    }
  }

  let tooMany = TelemetryPageResponse(
    generation: 1,
    reset: true,
    samples: (0...TelemetryWire.maximumPageLimit).map {
      TelemetryWireSequencedSample(sequence: UInt64($0), sample: sample(UInt64($0)))
    },
    hasMore: false)
  do {
    _ = try TelemetryWireCodec.encodeResponse(tooMany)
    fail("response page above 256 should be refused")
  } catch {
    print("PASS: response page above 256 is refused")
  }
}

private func testWireCodec() throws {
  let request = TelemetryPageRequest(generation: 7, afterSequence: 11, limit: 32)
  let encodedRequest = try TelemetryWireCodec.encodeRequest(request)
  let decodedRequest = try TelemetryWireCodec.decodeRequest(encodedRequest)
  check(encodedRequest.starts(with: Data("bplist00".utf8)), "request uses binary property list")
  check(decodedRequest == request, "request round trips")

  do {
    _ = try TelemetryWireCodec.decodeRequest(Data("not a plist".utf8))
    fail("malformed request should be refused")
  } catch {
    print("PASS: malformed request is refused")
  }

  do {
    _ = try TelemetryWireCodec.decodeRequest(Data(repeating: 0, count: 1_025))
    fail("oversized request should be refused")
  } catch {
    print("PASS: oversized request is refused")
  }

  let commandPayload = try PropertyListSerialization.data(
    fromPropertyList: [
      "generation": 7,
      "afterSequence": 11,
      "limit": 32,
      "command": "mutate",
    ],
    format: .binary,
    options: 0)
  do {
    _ = try TelemetryWireCodec.decodeRequest(commandPayload)
    fail("request with generic command should be refused")
  } catch {
    print("PASS: generic command field is refused")
  }

  let response = try TelemetryPageAssembler.makePage(
    snapshot: snapshot(),
    request: TelemetryPageRequest(generation: 7, afterSequence: 9, limit: 2))
  let encodedResponse = try TelemetryWireCodec.encodeResponse(response)
  let decodedResponse = try TelemetryWireCodec.decodeResponse(encodedResponse)
  check(encodedResponse.starts(with: Data("bplist00".utf8)), "response uses binary property list")
  check(decodedResponse == response, "response round trips")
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

private func testValidSocketPage() throws {
  let directory = try scratchDirectory("live-socket-valid")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketURL = directory.appendingPathComponent("telemetry.sock")
  let server = LiveTelemetrySocketServer(socketPath: socketURL.path) { snapshot() }
  try server.start()

  var info = stat()
  check(lstat(socketURL.path, &info) == 0, "server creates the supplied socket path")
  check((info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK), "server path is a socket")
  check((info.st_mode & 0o777) == 0o600, "server socket mode is 0600")

  let response = try LiveTelemetrySocketClient(socketPath: socketURL.path).request(
    TelemetryPageRequest(generation: 7, afterSequence: 10, limit: 2))
  check(response.samples.map(\.sequence) == [11, 12], "socket returns a valid bounded page")
  let empty = try LiveTelemetrySocketClient(socketPath: socketURL.path).request(
    TelemetryPageRequest(generation: 7, afterSequence: 999, limit: 2))
  let fields = try PropertyListSerialization.propertyList(
    from: TelemetryWireCodec.encodeResponse(empty), format: nil) as? [String: Any]
  check(empty.samples.isEmpty && fields?["agentVersion"] as? String == "0.2.3",
        "running agent identifies itself on empty pages")

  server.stop()
  check(lstat(socketURL.path, &info) != 0 && errno == ENOENT, "teardown removes its socket")
  let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
  check(leftovers.isEmpty, "live transport creates no telemetry file")
}

private final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }

  func get() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private func rawSocket(_ path: String) throws -> Int32 {
  let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else { throw POSIXError(.ENOTSOCK) }
  var address = sockaddr_un()
  let bytes = path.utf8CString
  guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
    Darwin.close(descriptor)
    throw POSIXError(.ENAMETOOLONG)
  }
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
  withUnsafeMutableBytes(of: &address.sun_path) { destination in
    bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
  }
  let length = socklen_t(address.sun_len)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.connect(descriptor, $0, length)
    }
  }
  guard result == 0 else {
    let saved = errno
    Darwin.close(descriptor)
    throw POSIXError(POSIXErrorCode(rawValue: saved) ?? .ECONNREFUSED)
  }
  var timeout = timeval(tv_sec: 1, tv_usec: 0)
  _ = setsockopt(
    descriptor,
    SOL_SOCKET,
    SO_RCVTIMEO,
    &timeout,
    socklen_t(MemoryLayout.size(ofValue: timeout)))
  return descriptor
}

private func rawWrite(_ data: Data, to descriptor: Int32) throws {
  var offset = 0
  while offset < data.count {
    let written = data.withUnsafeBytes { buffer in
      Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), data.count - offset)
    }
    guard written > 0 else { throw POSIXError(.EIO) }
    offset += written
  }
}

private func expectServerClose(_ descriptor: Int32, _ message: String) {
  var byte: UInt8 = 0
  let result = Darwin.read(descriptor, &byte, 1)
  check(result == 0, message)
}

private func testPeerUIDSeam() throws {
  let directory = try scratchDirectory("peer-uid")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("telemetry.sock").path
  let checked = LockedFlag()
  let server = LiveTelemetrySocketServer(
    socketPath: socketPath,
    snapshotProvider: { snapshot() },
    peerUIDProvider: { _ in
      checked.set()
      return getuid() &+ 1
    })
  try server.start()
  defer { server.stop() }
  do {
    _ = try LiveTelemetrySocketClient(socketPath: socketPath).request(
      TelemetryPageRequest(generation: 7, afterSequence: 10, limit: 2))
    fail("foreign peer UID should be refused")
  } catch {
    check(checked.get(), "peer UID seam is exercised")
    print("PASS: foreign peer UID is refused")
  }
}

private func testMalformedAndOversizedFrames() throws {
  let directory = try scratchDirectory("bad-frame")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("telemetry.sock").path
  let server = LiveTelemetrySocketServer(socketPath: socketPath) { snapshot() }
  try server.start()
  defer { server.stop() }

  let malformed = try rawSocket(socketPath)
  var malformedLength = UInt32(11).bigEndian
  var malformedFrame = Data(bytes: &malformedLength, count: 4)
  malformedFrame.append(Data("not a plist".utf8))
  try rawWrite(malformedFrame, to: malformed)
  expectServerClose(malformed, "malformed request frame is refused")
  Darwin.close(malformed)

  let oversized = try rawSocket(socketPath)
  var oversizedLength = UInt32(TelemetryWire.maximumRequestBytes + 1).bigEndian
  try rawWrite(Data(bytes: &oversizedLength, count: 4), to: oversized)
  expectServerClose(oversized, "oversized request frame is refused before payload")
  Darwin.close(oversized)
}

private func bindReplacementSocket(_ path: String) throws -> (Int32, ino_t) {
  let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else { throw POSIXError(.ENOTSOCK) }
  var address = sockaddr_un()
  let bytes = path.utf8CString
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
  withUnsafeMutableBytes(of: &address.sun_path) { destination in
    bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
  }
  let length = socklen_t(address.sun_len)
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(descriptor, $0, length)
    }
  }
  guard result == 0, chmod(path, 0o600) == 0 else {
    let saved = errno
    Darwin.close(descriptor)
    throw POSIXError(POSIXErrorCode(rawValue: saved) ?? .EIO)
  }
  var info = stat()
  guard lstat(path, &info) == 0 else { throw POSIXError(.ENOENT) }
  return (descriptor, info.st_ino)
}

private func testTeardownKeepsReplacementSocket() throws {
  let directory = try scratchDirectory("teardown")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("telemetry.sock").path
  let server = LiveTelemetrySocketServer(socketPath: socketPath) { snapshot() }
  try server.start()
  check(unlink(socketPath) == 0, "test replaces the server pathname")
  let (replacement, inode) = try bindReplacementSocket(socketPath)
  defer {
    Darwin.close(replacement)
    _ = unlink(socketPath)
  }
  server.stop()
  var info = stat()
  check(
    lstat(socketPath, &info) == 0 && info.st_ino == inode,
    "teardown removes only the socket inode it created")
}

private func testTeardownInterruptsIdlePeer() throws {
  let directory = try scratchDirectory("idle-peer")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("telemetry.sock").path
  let accepted = DispatchSemaphore(value: 0)
  let stopped = DispatchSemaphore(value: 0)
  let server = LiveTelemetrySocketServer(
    socketPath: socketPath,
    snapshotProvider: { snapshot() },
    peerUIDProvider: { descriptor in
      accepted.signal()
      var uid: uid_t = 0
      var gid: gid_t = 0
      guard getpeereid(descriptor, &uid, &gid) == 0 else { throw POSIXError(.EIO) }
      return uid
    })
  try server.start()
  let idle = try rawSocket(socketPath)
  guard accepted.wait(timeout: .now() + 1) == .success else {
    Darwin.close(idle)
    fail("server did not accept idle peer")
  }
  DispatchQueue.global().async {
    server.stop()
    stopped.signal()
  }
  let result = stopped.wait(timeout: .now() + 1)
  Darwin.close(idle)
  check(result == .success, "teardown interrupts an idle accepted peer")
}

private func testIdlePeerTimesOutSoNextClientSucceeds() throws {
  let directory = try scratchDirectory("idle-timeout")
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("telemetry.sock").path
  let accepted = DispatchSemaphore(value: 0)
  let completed = DispatchSemaphore(value: 0)
  let succeeded = LockedFlag()
  let server = LiveTelemetrySocketServer(
    socketPath: socketPath,
    snapshotProvider: { snapshot() },
    peerUIDProvider: { descriptor in
      accepted.signal()
      var uid: uid_t = 0
      var gid: gid_t = 0
      guard getpeereid(descriptor, &uid, &gid) == 0 else { throw POSIXError(.EIO) }
      return uid
    })
  try server.start()
  let idle = try rawSocket(socketPath)
  guard accepted.wait(timeout: .now() + 1) == .success else {
    Darwin.close(idle)
    server.stop()
    fail("server did not accept the idle same-UID peer")
  }

  DispatchQueue.global().async {
    defer { completed.signal() }
    guard
      let response = try? LiveTelemetrySocketClient(socketPath: socketPath).request(
        TelemetryPageRequest(generation: 7, afterSequence: 10, limit: 2)),
      response.samples.map(\.sequence) == [11, 12]
    else { return }
    succeeded.set()
  }
  let result = completed.wait(timeout: .now() + 3)
  Darwin.close(idle)
  server.stop()
  check(
    result == .success && succeeded.get(),
    "an idle same-UID client times out and a second client succeeds")
}

private func testCoreMapping() throws {
  let live = LiveTelemetrySample(
    continuousNanoseconds: 123,
    power: LiveInputPower(registryTimestamp: 99, watts: 42.5, state: .stale),
    temperatures: LiveTemperatures(batteryC: 31, cpuC: 67),
    processes: [
      LiveProcess(
        pid: 44,
        startIdentity: 55,
        displayName: "mapped",
        cpuPercent: 6.5,
        residentBytes: 7_000)
    ])
  let mapped = TelemetryWireSample(liveSample: live)
  check(mapped.continuousNanoseconds == 123, "core sample maps continuous time")
  check(
    mapped.power
      == TelemetryWirePower(registryTimestamp: 99, watts: 42.5, state: .stale),
    "core power maps without loss")
  check(
    mapped.temperatures == TelemetryWireTemperatures(batteryC: 31, cpuC: 67),
    "core temperatures map without loss")
  check(
    mapped.processes == [
      TelemetryWireProcess(
        pid: 44,
        startIdentity: 55,
        displayName: "mapped",
        cpuPercent: 6.5,
        residentBytes: 7_000)
    ],
    "core process fields map without identifiers or commands")
  let snapshot = try TelemetryWireSnapshot(
    generation: 9,
    firstSequence: 40,
    liveSamples: [live, live])
  check(snapshot.samples.map(\.sequence) == [40, 41], "core snapshot receives explicit sequences")
}

private func testPathRefusals() throws {
  let directory = try scratchDirectory("path-check")
  defer { try? FileManager.default.removeItem(at: directory) }
  let regular = directory.appendingPathComponent("regular")
  try Data("keep".utf8).write(to: regular)
  let regularServer = LiveTelemetrySocketServer(socketPath: regular.path) { snapshot() }
  do {
    try regularServer.start()
    fail("non-socket path should be refused")
  } catch {
    let retained = try Data(contentsOf: regular)
    check(retained == Data("keep".utf8), "non-socket path is refused without removal")
  }

  let link = directory.appendingPathComponent("link.sock")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
  let linkServer = LiveTelemetrySocketServer(socketPath: link.path) { snapshot() }
  do {
    try linkServer.start()
    fail("symlink socket path should be refused")
  } catch {
    var info = stat()
    check(
      lstat(link.path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK),
      "symlink socket path is refused without removal")
  }

  let realParent = directory.appendingPathComponent("real", isDirectory: true)
  try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: false)
  let parentLink = directory.appendingPathComponent("parent-link")
  try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: realParent)
  let parentServer = LiveTelemetrySocketServer(
    socketPath: parentLink.appendingPathComponent("telemetry.sock").path
  ) { snapshot() }
  do {
    try parentServer.start()
    fail("symlink parent should be refused")
  } catch {
    check(
      !FileManager.default.fileExists(
        atPath: realParent.appendingPathComponent("telemetry.sock").path),
      "symlink parent is refused before socket creation")
  }
}

private func testResponseCap() {
  let hugeProcess = TelemetryWireProcess(
    pid: 1,
    startIdentity: 1,
    displayName: String(repeating: "x", count: TelemetryWire.maximumResponseBytes),
    cpuPercent: 1,
    residentBytes: 1)
  let hugeSample = TelemetryWireSample(
    continuousNanoseconds: 1,
    power: TelemetryWirePower(registryTimestamp: nil, watts: nil, state: .missing),
    temperatures: TelemetryWireTemperatures(batteryC: nil, cpuC: nil),
    processes: [hugeProcess])
  let response = TelemetryPageResponse(
    generation: 1,
    reset: true,
    samples: [TelemetryWireSequencedSample(sequence: 1, sample: hugeSample)],
    hasMore: false)
  do {
    _ = try TelemetryWireCodec.encodeResponse(response)
    fail("oversized response should be refused")
  } catch {
    print("PASS: oversized response is refused")
  }
}

private func testForeignOwnershipPolicy() {
  var info = stat()
  info.st_mode = mode_t(S_IFSOCK) | 0o600
  info.st_uid = getuid() &+ 1
  check(
    !LiveSocketPathPolicy.isOwnedSocket(info, currentUID: getuid(), requireMode0600: true),
    "foreign-owned socket is refused")
}

@main
struct LiveSocketTests {
  static func main() throws {
    let selected = Set(CommandLine.arguments.dropFirst())
    if selected.isEmpty || selected.contains("valid-page") {
      try testValidPage()
    }
    if selected.isEmpty || selected.contains("reset-eviction") {
      try testResetAndEviction()
    }
    if selected.isEmpty || selected.contains("page-limit") {
      testPageLimit()
    }
    if selected.isEmpty || selected.contains("wire-codec") {
      try testWireCodec()
    }
    if selected.isEmpty || selected.contains("socket-valid") {
      try testValidSocketPage()
    }
    if selected.isEmpty || selected.contains("peer-uid") {
      try testPeerUIDSeam()
    }
    if selected.isEmpty || selected.contains("bad-frames") {
      try testMalformedAndOversizedFrames()
    }
    if selected.isEmpty || selected.contains("teardown") {
      try testTeardownKeepsReplacementSocket()
    }
    if selected.isEmpty || selected.contains("idle-peer") {
      try testTeardownInterruptsIdlePeer()
    }
    if selected.isEmpty || selected.contains("idle-timeout") {
      try testIdlePeerTimesOutSoNextClientSucceeds()
    }
    if selected.isEmpty || selected.contains("core-mapping") {
      try testCoreMapping()
    }
    if selected.isEmpty || selected.contains("path-refusals") {
      try testPathRefusals()
    }
    if selected.isEmpty || selected.contains("response-cap") {
      testResponseCap()
    }
    if selected.isEmpty || selected.contains("foreign-owner") {
      testForeignOwnershipPolicy()
    }
  }
}
