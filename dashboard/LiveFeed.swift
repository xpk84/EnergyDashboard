import Darwin
import Foundation

enum LiveFeedError: Error {
  case unavailable
  case invalidSocket
  case invalidFrame
}

struct LiveFeedBatch {
  let generation: UInt64
  let reset: Bool
  let samples: [TelemetryWireSequencedSample]
  var agentVersion: String? = nil
  var connected = true
  var agentPID: pid_t? = nil
  var hasMore = false
}

private final class LiveSocketPageClient {
  let path: String
  // Accessed only by the feed's serial polling queue.
  private(set) var peerPID: pid_t?
  init(path: String) { self.path = path }

  func request(_ request: TelemetryPageRequest) throws -> TelemetryPageResponse {
    try validatePath()
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LiveFeedError.unavailable }
    defer { Darwin.close(descriptor) }
    var noSignal: Int32 = 1
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
      socklen_t(MemoryLayout.size(ofValue: noSignal)))
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
      socklen_t(MemoryLayout.size(ofValue: timeout)))
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout,
      socklen_t(MemoryLayout.size(ofValue: timeout)))
    var address = try socketAddress()
    let length = socklen_t(address.sun_len)
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, length)
      }
    }
    guard connected == 0 else { throw LiveFeedError.unavailable }
    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(descriptor, &peerUID, &peerGID) == 0, peerUID == getuid() else {
      throw LiveFeedError.invalidSocket
    }
    var pid: pid_t = 0
    var size = socklen_t(MemoryLayout<pid_t>.size)
    let result = getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size)
    peerPID = result == 0 && size == MemoryLayout<pid_t>.size && pid > 0 ? pid : nil
    let payload = try TelemetryWireCodec.encodeRequest(request)
    try writeFrame(payload, descriptor)
    return try TelemetryWireCodec.decodeResponse(readFrame(descriptor))
  }

  private func validatePath() throws {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    var parentInfo = stat()
    guard lstat(parent, &parentInfo) == 0,
      parentInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), parentInfo.st_uid == getuid()
    else { throw LiveFeedError.invalidSocket }
    var info = stat()
    guard lstat(path, &info) == 0,
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), info.st_uid == getuid(),
      info.st_mode & 0o777 == 0o600
    else { throw LiveFeedError.invalidSocket }
  }

  private func socketAddress() throws -> sockaddr_un {
    let bytes = path.utf8CString
    var address = sockaddr_un()
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw LiveFeedError.invalidSocket
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
    }
    return address
  }

  private func writeFrame(_ payload: Data, _ descriptor: Int32) throws {
    guard payload.count <= Int(UInt32.max) else { throw LiveFeedError.invalidFrame }
    var size = UInt32(payload.count).bigEndian
    var frame = Data(bytes: &size, count: MemoryLayout<UInt32>.size)
    frame.append(payload)
    try writeAll(frame, descriptor)
  }

  private func writeAll(_ data: Data, _ descriptor: Int32) throws {
    var offset = 0
    while offset < data.count {
      let count = data.withUnsafeBytes { bytes in
        Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), data.count - offset)
      }
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { throw LiveFeedError.unavailable }
      offset += count
    }
  }

  private func readFrame(_ descriptor: Int32) throws -> Data {
    let header = try readExactly(4, descriptor)
    let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard size > 0, size <= TelemetryWire.maximumResponseBytes else {
      throw LiveFeedError.invalidFrame
    }
    return try readExactly(Int(size), descriptor)
  }

  private func readExactly(_ count: Int, _ descriptor: Int32) throws -> Data {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
      let result = data.withUnsafeMutableBytes { bytes in
        Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), count - offset)
      }
      if result < 0 && errno == EINTR { continue }
      guard result > 0 else { throw LiveFeedError.unavailable }
      offset += result
    }
    return data
  }
}

final class LiveFeed {
  typealias Request = (TelemetryPageRequest) throws -> TelemetryPageResponse
  typealias Delivery = (LiveFeedBatch) -> Void

  // Smaller pages bound agent-side plist allocation without changing the wire or handoff.
  private static let viewerPageLimit: UInt16 = 64
  private let request: Request
  private let pollDelay: TimeInterval
  private let retryDelay: TimeInterval
  private let maximumPagesPerPoll: Int
  private let deliver: Delivery
  private let queue = DispatchQueue(label: "EnergyDashboard.LiveFeed")
  private let lock = NSLock()
  private var running = false
  private var token: UInt64 = 0
  private var pending: DispatchWorkItem?
  private var generation: UInt64?
  private var afterSequence: UInt64?
  private var failures = 0
  private var lastVersion: String?
  private var lastPID: pid_t?
  private var peerPID: () -> pid_t? = { nil }

  convenience init(socketURL: URL, deliver: @escaping Delivery) {
    let client = LiveSocketPageClient(path: socketURL.path)
    self.init(request: client.request, deliver: deliver)
    peerPID = { client.peerPID }
  }

  init(
    request: @escaping Request,
    pollDelay: TimeInterval = 1,
    retryDelay: TimeInterval = 0.25,
    maximumPagesPerPoll: Int = 8,
    deliver: @escaping Delivery
  ) {
    self.request = request
    self.pollDelay = max(0.01, pollDelay)
    self.retryDelay = max(0.01, retryDelay)
    self.maximumPagesPerPoll = max(1, maximumPagesPerPoll)
    self.deliver = deliver
  }

  func start() {
    lock.lock()
    guard !running else {
      lock.unlock()
      return
    }
    running = true
    token &+= 1
    let current = token
    generation = nil
    afterSequence = nil
    failures = 0
    lastVersion = nil
    lastPID = nil
    lock.unlock()
    schedule(after: 0, token: current)
  }

  func stop() {
    lock.lock()
    running = false
    token &+= 1
    pending?.cancel()
    pending = nil
    generation = nil
    afterSequence = nil
    lock.unlock()
  }

  private func schedule(after delay: TimeInterval, token expected: UInt64) {
    let work = DispatchWorkItem { [weak self] in self?.poll(token: expected) }
    lock.lock()
    guard running, token == expected else {
      lock.unlock()
      return
    }
    pending?.cancel()
    pending = work
    lock.unlock()
    queue.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func poll(token expected: UInt64) {
    guard isRunning(expected) else { return }
    var hasMore = false
    do {
      for _ in 0..<maximumPagesPerPoll {
        let cursor = state(expected)
        let response = try request(
          TelemetryPageRequest(
            generation: cursor.generation, afterSequence: cursor.afterSequence,
            limit: Self.viewerPageLimit))
        guard isRunning(expected), valid(response, after: cursor.afterSequence) else {
          throw LiveFeedError.invalidFrame
        }
        let reset = response.reset || cursor.generation != response.generation
        update(response, reset: reset, token: expected)
        lock.lock()
        guard running, token == expected else { lock.unlock(); return }
        let pid = peerPID()
        let changed = failures > 0 || lastVersion != response.agentVersion || lastPID != pid
        lastPID = pid
        failures = 0
        lastVersion = response.agentVersion
        lock.unlock()
        if changed || reset || !response.samples.isEmpty {
          let batch = LiveFeedBatch(
            generation: response.generation, reset: reset, samples: response.samples,
            agentVersion: response.agentVersion, agentPID: pid, hasMore: response.hasMore)
          // Never hold the feed lock across delivery. A slow UI backpressures paging.
          DispatchQueue.main.sync { [weak self] in
            guard let self, self.isRunning(expected) else { return }
            self.deliver(batch)
          }
        }
        hasMore = response.hasMore
        if !hasMore { break }
      }
      schedule(after: hasMore ? 0.01 : pollDelay, token: expected)
    } catch {
      lock.lock()
      guard running, token == expected else { lock.unlock(); return }
      failures = min(failures + 1, 6)
      let count = failures
      lock.unlock()
      if count == 1 {
        DispatchQueue.main.sync { [weak self] in
          guard let self, self.isRunning(expected) else { return }
          self.deliver(LiveFeedBatch(generation: 0, reset: false, samples: [], connected: false))
        }
      }
      let delay = min(5, retryDelay * pow(2, Double(count - 1)))
      schedule(after: delay, token: expected)
    }
  }

  private func valid(_ response: TelemetryPageResponse, after cursor: UInt64?) -> Bool {
    var previous = response.reset ? nil : cursor
    for item in response.samples {
      if let previous, item.sequence <= previous { return false }
      previous = item.sequence
    }
    return true
  }

  private func state(_ expected: UInt64) -> (generation: UInt64?, afterSequence: UInt64?) {
    lock.lock()
    defer { lock.unlock() }
    guard running, token == expected else { return (nil, nil) }
    return (generation, afterSequence)
  }

  private func update(_ response: TelemetryPageResponse, reset: Bool, token expected: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard running, token == expected else { return }
    generation = response.generation
    if reset { afterSequence = nil }
    if let last = response.samples.last { afterSequence = last.sequence }
  }

  private func isRunning(_ expected: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return running && token == expected
  }

  deinit { stop() }
}