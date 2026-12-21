import Darwin
import Foundation

enum LiveTelemetryHandoffError: Error, Equatable {
  case invalidSocket
  case transport(Int32)
  case invalidPayload
}

private enum HandoffWirePowerState: String, Codable {
  case missing
  case fresh
  case stale
  case reset
}

private struct HandoffWirePower: Codable {
  let registryTimestamp: UInt64?
  let watts: Double?
  let state: HandoffWirePowerState
}

private struct HandoffWireTemperatures: Codable {
  let batteryC: Double?
  let batteryMaxC: Double?
  let cpuC: Double?
  let cpuMaxC: Double?
}

private struct HandoffWireProcess: Codable {
  let pid: Int32
  let startIdentity: UInt64
  let displayName: String
  let cpuPercent: Double
  let residentBytes: UInt64
}

private struct HandoffWireSample: Codable {
  let wallTimeUnixMilliseconds: Int64
  let continuousNanoseconds: UInt64
  let source: String
  let power: HandoffWirePower
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  let gapBeforeNanoseconds: UInt64
  let temperatures: HandoffWireTemperatures
  let processes: [HandoffWireProcess]
}

private struct HandoffWireSequencedSample: Codable {
  let sequence: UInt64
  let sample: HandoffWireSample
}

private struct HandoffPageRequest: Codable {
  let generation: UInt64?
  let afterSequence: UInt64?
  let limit: UInt16
}

private struct HandoffPageResponse: Codable {
  let generation: UInt64
  let reset: Bool
  let samples: [HandoffWireSequencedSample]
  let hasMore: Bool
  let agentVersion: String?
}

private struct HandoffSocketIdentity: Equatable {
  let device: dev_t
  let inode: ino_t
  let owner: uid_t
}

enum LiveInputPowerState: Equatable {
  case missing
  case fresh
  case stale
  case reset
}

struct LiveInputPower: Equatable {
  let registryTimestamp: UInt64?
  let watts: Double?
  let state: LiveInputPowerState
}

struct LiveTemperatures: Equatable {
  let batteryC: Double?
  let batteryMaxC: Double?
  let cpuC: Double?
  let cpuMaxC: Double?

  init(
    batteryC: Double? = nil,
    batteryMaxC: Double? = nil,
    cpuC: Double? = nil,
    cpuMaxC: Double? = nil
  ) {
    self.batteryC = batteryC
    self.batteryMaxC = batteryMaxC
    self.cpuC = cpuC
    self.cpuMaxC = cpuMaxC
  }
}

enum LiveSupply: String, Equatable {
  case ac
  case battery
  case ups
  case unknown
}

struct LiveProcessIdentity: Hashable {
  let pid: Int32
  let startIdentity: UInt64
}

struct LiveProcess: Equatable {
  let pid: Int32
  let startIdentity: UInt64
  let displayName: String
  let cpuPercent: Double
  let residentBytes: UInt64

  var identity: LiveProcessIdentity {
    LiveProcessIdentity(pid: pid, startIdentity: startIdentity)
  }
}

enum LiveProcessSelector {
  static let limitPerMetric = 30

  static func select(_ candidates: [LiveProcess]) -> [LiveProcess] {
    var unique: [LiveProcessIdentity: LiveProcess] = [:]
    for candidate in candidates {
      if let current = unique[candidate.identity] {
        if cpuBefore(candidate, current) {
          unique[candidate.identity] = candidate
        }
      } else {
        unique[candidate.identity] = candidate
      }
    }
    let values = Array(unique.values)
    let cpu = values.sorted(by: cpuBefore).prefix(limitPerMetric)
    let ram = values.sorted(by: ramBefore).prefix(limitPerMetric)
    let selected = Set((cpu + ram).map(\.identity))
    return values.filter { selected.contains($0.identity) }.sorted(by: stableBefore)
  }

  private static func cpuBefore(_ lhs: LiveProcess, _ rhs: LiveProcess) -> Bool {
    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
    if lhs.residentBytes != rhs.residentBytes { return lhs.residentBytes > rhs.residentBytes }
    return stableBefore(lhs, rhs)
  }

  private static func ramBefore(_ lhs: LiveProcess, _ rhs: LiveProcess) -> Bool {
    if lhs.residentBytes != rhs.residentBytes { return lhs.residentBytes > rhs.residentBytes }
    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
    return stableBefore(lhs, rhs)
  }

  private static func stableBefore(_ lhs: LiveProcess, _ rhs: LiveProcess) -> Bool {
    if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
    if lhs.startIdentity != rhs.startIdentity { return lhs.startIdentity < rhs.startIdentity }
    if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
    return lhs.residentBytes > rhs.residentBytes
  }
}

// Pages outlive the buffer lock and can outlive a restart. Each row strongly owns
// its immutable descriptor; replacing a cached PID cannot relabel older samples.
final class ProcessDescriptor: Equatable {
  let pid: Int32
  let startIdentity: UInt64
  let displayName: String

  init(_ process: LiveProcess) {
    pid = process.pid
    startIdentity = process.startIdentity
    displayName = process.displayName
  }

  static func == (lhs: ProcessDescriptor, rhs: ProcessDescriptor) -> Bool {
    lhs === rhs || (lhs.pid == rhs.pid && lhs.startIdentity == rhs.startIdentity
      && lhs.displayName == rhs.displayName)
  }
}

fileprivate struct ProcessDescriptors {
  private var recent: [Int32: ProcessDescriptor] = [:]
  private var order: [Int32] = []
  private var cursor = 0

  mutating func descriptor(for process: LiveProcess) -> ProcessDescriptor {
    if let current = recent[process.pid] {
      if current.startIdentity == process.startIdentity,
         current.displayName.utf8.elementsEqual(process.displayName.utf8) { return current }
    } else if order.count < LiveTelemetryBuffer.maximumInternedProcessNames {
      order.append(process.pid)
    } else {
      recent.removeValue(forKey: order[cursor])
      order[cursor] = process.pid
      cursor = (cursor + 1) % order.count
    }
    let next = ProcessDescriptor(process)
    recent[process.pid] = next
    return next
  }

  var cached: Dictionary<Int32, ProcessDescriptor>.Values { recent.values }
}

fileprivate struct ProcessReading: Equatable {
  let descriptor: ProcessDescriptor
  let cpuPercent: Double
  let residentBytes: UInt64

  var expanded: LiveProcess {
    LiveProcess(pid: descriptor.pid, startIdentity: descriptor.startIdentity,
                displayName: descriptor.displayName, cpuPercent: cpuPercent,
                residentBytes: residentBytes)
  }
}

struct LiveTelemetrySample: Equatable {
  let sequence: UInt64
  let continuousNanoseconds: UInt64
  let wallTimeUnixMilliseconds: Int64
  let source: LiveSupply
  let power: LiveInputPower
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  let gapBeforeNanoseconds: UInt64
  let temperatures: LiveTemperatures
  fileprivate let readings: [ProcessReading]
  var processes: [LiveProcess] { readings.map(\.expanded) }

  init(
    sequence: UInt64 = 0,
    continuousNanoseconds: UInt64,
    wallTimeUnixMilliseconds: Int64 = 0,
    source: LiveSupply = .unknown,
    power: LiveInputPower,
    batteryPowerWatts: Double? = nil,
    batteryCurrentMilliamps: Double? = nil,
    gapBeforeNanoseconds: UInt64 = 0,
    temperatures: LiveTemperatures,
    processes: [LiveProcess],
    descriptor: (LiveProcess) -> ProcessDescriptor = ProcessDescriptor.init
  ) {
    self.sequence = sequence
    self.continuousNanoseconds = continuousNanoseconds
    self.wallTimeUnixMilliseconds = wallTimeUnixMilliseconds
    self.source = source
    self.power = power
    self.batteryPowerWatts = batteryPowerWatts
    self.batteryCurrentMilliamps = batteryCurrentMilliamps
    self.gapBeforeNanoseconds = gapBeforeNanoseconds
    self.temperatures = temperatures
    self.readings = processes.map {
      ProcessReading(descriptor: descriptor($0), cpuPercent: $0.cpuPercent, residentBytes: $0.residentBytes)
    }
  }
}

struct LiveTelemetryPage {
  let generation: UInt64
  let reset: Bool
  let samples: [LiveTelemetrySample]
  let hasMore: Bool
}

final class LiveTelemetryBuffer {
  static let defaultCapacity = 8_640
  static let defaultWindowNanoseconds: UInt64 = 86_400_000_000_000
  static let maximumInternedProcessNames = 4_096
  static let maximumProcessNameUTF8Bytes = 48

  let capacity: Int
  let windowNanoseconds: UInt64
  private(set) var generation: UInt64
  private let nextGeneration: (() -> UInt64)?
  private var storage: [LiveTelemetrySample?]
  private var head = 0
  private(set) var count = 0
  private var nextSequence: UInt64 = 0
  private var registryCursor: UInt64?
  private var descriptors = ProcessDescriptors()
  private var internedNames: [String: String] = [:]
  private var internedNameOrder: [String] = []
  private var internedNameCursor = 0
  private var pendingHandoffGapNanoseconds: UInt64 = 0

  init(
    capacity: Int = LiveTelemetryBuffer.defaultCapacity,
    windowNanoseconds: UInt64 = LiveTelemetryBuffer.defaultWindowNanoseconds,
    generation: UInt64 = 0,
    nextGeneration: (() -> UInt64)? = nil
  ) {
    self.capacity = capacity
    self.windowNanoseconds = windowNanoseconds
    self.generation = generation
    self.nextGeneration = nextGeneration
    self.storage = Array(repeating: nil, count: capacity)
  }

  var samples: [LiveTelemetrySample] {
    guard count > 0 else { return [] }
    return (0..<count).compactMap { storage[(head + $0) % capacity] }
  }

  var firstSequence: UInt64? {
    guard count > 0 else { return nil }
    return storage[head]?.sequence
  }

  func restoreFromHandoff(in directory: URL, now: UInt64) throws {
    let path = directory.appendingPathComponent(".ed-handoff.sock", isDirectory: false).path
    guard let initialIdentity = try Self.validateHandoffSocket(path) else { return }

    var sourceGeneration: UInt64?
    var afterSequence: UInt64?
    var incomingDescriptors = ProcessDescriptors()
    var imported: [LiveTelemetrySample] = []
    imported.reserveCapacity(capacity)
    var importedNames: [String: String] = [:]
    var importedNameOrder: [String] = []
    var previousSequence: UInt64?
    var previousContinuousNanoseconds: UInt64?
    var firstContinuousNanoseconds: UInt64?
    var firstPage = true

    while true {
      let response = try Self.requestHandoffPage(
        path: path,
        identity: initialIdentity,
        request: HandoffPageRequest(
          generation: sourceGeneration,
          afterSequence: afterSequence,
          limit: 256))
      if sourceGeneration == nil {
        sourceGeneration = response.generation
      } else if response.generation != sourceGeneration {
        throw LiveTelemetryHandoffError.invalidPayload
      }
      try Self.validateHandoffPage(
        response,
        firstPage: firstPage,
        now: now,
        windowNanoseconds: windowNanoseconds,
        currentCount: imported.count,
        capacity: capacity,
        previousSequence: &previousSequence,
        previousContinuousNanoseconds: &previousContinuousNanoseconds,
        firstContinuousNanoseconds: &firstContinuousNanoseconds,
        importedNames: &importedNames,
        importedNameOrder: &importedNameOrder)
      firstPage = false
      for item in response.samples {
        guard let source = LiveSupply(rawValue: item.sample.source) else {
          throw LiveTelemetryHandoffError.invalidPayload
        }
        let state: LiveInputPowerState
        switch item.sample.power.state {
        case .missing: state = .missing
        case .fresh: state = .fresh
        case .stale: state = .stale
        case .reset: state = .reset
        }
        let processes = item.sample.processes.map { process -> LiveProcess in
          let name = importedNames[process.displayName] ?? process.displayName
          importedNames[process.displayName] = name
          return LiveProcess(
            pid: process.pid,
            startIdentity: process.startIdentity,
            displayName: name,
            cpuPercent: process.cpuPercent,
            residentBytes: process.residentBytes)
        }
        imported.append(
          LiveTelemetrySample(
            sequence: item.sequence,
            continuousNanoseconds: item.sample.continuousNanoseconds,
            wallTimeUnixMilliseconds: item.sample.wallTimeUnixMilliseconds,
            source: source,
            power: LiveInputPower(
              registryTimestamp: item.sample.power.registryTimestamp,
              watts: item.sample.power.watts,
              state: state),
            batteryPowerWatts: item.sample.batteryPowerWatts,
            batteryCurrentMilliamps: item.sample.batteryCurrentMilliamps,
            gapBeforeNanoseconds: item.sample.gapBeforeNanoseconds,
            temperatures: LiveTemperatures(
              batteryC: item.sample.temperatures.batteryC,
              batteryMaxC: item.sample.temperatures.batteryMaxC,
              cpuC: item.sample.temperatures.cpuC,
              cpuMaxC: item.sample.temperatures.cpuMaxC),
            processes: processes, descriptor: { incomingDescriptors.descriptor(for: $0) }))
      }
      afterSequence = response.samples.last?.sequence ?? afterSequence
      if !response.hasMore { break }
      if response.samples.isEmpty { throw LiveTelemetryHandoffError.invalidPayload }
    }

    storage = Array(repeating: nil, count: capacity)
    for (index, sample) in imported.enumerated() { storage[index] = sample }
    head = 0
    count = imported.count
    nextSequence = imported.last.map { $0.sequence + 1 } ?? 0
    registryCursor = imported.last?.power.registryTimestamp
    descriptors = incomingDescriptors
    internedNames = importedNames
    internedNameOrder = importedNameOrder
    internedNameCursor = 0
    pendingHandoffGapNanoseconds = imported.last.map {
      now - $0.continuousNanoseconds
    } ?? 0
    var restoredGeneration = nextGeneration?() ?? generation &+ 1
    while restoredGeneration == generation || restoredGeneration == sourceGeneration {
      restoredGeneration &+= 1
    }
    generation = restoredGeneration
  }

  private static func validateHandoffPage(
    _ response: HandoffPageResponse,
    firstPage: Bool,
    now: UInt64,
    windowNanoseconds: UInt64,
    currentCount: Int,
    capacity: Int,
    previousSequence: inout UInt64?,
    previousContinuousNanoseconds: inout UInt64?,
    firstContinuousNanoseconds: inout UInt64?,
    importedNames: inout [String: String],
    importedNameOrder: inout [String]
  ) throws {
    guard response.reset == firstPage,
      response.samples.count <= 256,
      currentCount <= capacity - response.samples.count,
      !(response.hasMore && response.samples.isEmpty),
      !(response.hasMore && currentCount + response.samples.count == capacity)
    else { throw LiveTelemetryHandoffError.invalidPayload }
    if let version = response.agentVersion {
      guard version.utf8.count <= 16,
        version.range(
          of: #"^[0-9]+(?:\.[0-9]+){1,2}\z"#,
          options: .regularExpression) != nil
      else { throw LiveTelemetryHandoffError.invalidPayload }
    }

    for item in response.samples {
      guard item.sequence > 0, item.sequence < UInt64.max else {
        throw LiveTelemetryHandoffError.invalidPayload
      }
      if let previousSequence {
        guard item.sequence == previousSequence + 1 else {
          throw LiveTelemetryHandoffError.invalidPayload
        }
      }
      let sample = item.sample
      guard sample.continuousNanoseconds > 0,
        sample.continuousNanoseconds <= now,
        sample.wallTimeUnixMilliseconds > 0,
        sample.source == LiveSupply.ac.rawValue || sample.source == LiveSupply.battery.rawValue
      else { throw LiveTelemetryHandoffError.invalidPayload }
      if let previousContinuousNanoseconds {
        guard sample.continuousNanoseconds > previousContinuousNanoseconds else {
          throw LiveTelemetryHandoffError.invalidPayload
        }
      } else {
        firstContinuousNanoseconds = sample.continuousNanoseconds
      }
      if let firstContinuousNanoseconds {
        guard sample.continuousNanoseconds - firstContinuousNanoseconds <= windowNanoseconds else {
          throw LiveTelemetryHandoffError.invalidPayload
        }
      }
      guard finite(sample.power.watts),
        finite(sample.batteryPowerWatts),
        finite(sample.batteryCurrentMilliamps),
        finite(sample.temperatures.batteryC),
        finite(sample.temperatures.batteryMaxC),
        finite(sample.temperatures.cpuC),
        finite(sample.temperatures.cpuMaxC)
      else { throw LiveTelemetryHandoffError.invalidPayload }
      if sample.power.state != .missing {
        guard sample.power.registryTimestamp != nil, sample.power.watts != nil else {
          throw LiveTelemetryHandoffError.invalidPayload
        }
      }
      guard sample.processes.count <= LiveProcessSelector.limitPerMetric * 2 else {
        throw LiveTelemetryHandoffError.invalidPayload
      }
      var identities = Set<LiveProcessIdentity>()
      for process in sample.processes {
        let identity = LiveProcessIdentity(pid: process.pid, startIdentity: process.startIdentity)
        guard process.pid > 0,
          process.startIdentity > 0,
          !process.displayName.isEmpty,
          process.displayName.utf8.count <= maximumProcessNameUTF8Bytes,
          process.cpuPercent.isFinite,
          process.cpuPercent >= 0,
          identities.insert(identity).inserted
        else { throw LiveTelemetryHandoffError.invalidPayload }
        if importedNames[process.displayName] == nil {
          guard importedNames.count < maximumInternedProcessNames else {
            throw LiveTelemetryHandoffError.invalidPayload
          }
          importedNames[process.displayName] = process.displayName
          importedNameOrder.append(process.displayName)
        }
      }
      previousSequence = item.sequence
      previousContinuousNanoseconds = sample.continuousNanoseconds
    }
  }

  private static func finite(_ value: Double?) -> Bool {
    value?.isFinite ?? true
  }

  private static func validateHandoffSocket(_ path: String) throws -> HandoffSocketIdentity? {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw LiveTelemetryHandoffError.transport(errno)
    }

    let currentUID = getuid()
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    var parentInfo = stat()
    guard lstat(parent, &parentInfo) == 0,
      parentInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      parentInfo.st_uid == currentUID
    else { throw LiveTelemetryHandoffError.invalidSocket }
    guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
      info.st_uid == currentUID,
      info.st_mode & 0o7777 == 0o600
    else { throw LiveTelemetryHandoffError.invalidSocket }
    return HandoffSocketIdentity(device: info.st_dev, inode: info.st_ino, owner: info.st_uid)
  }

  private static func requestHandoffPage(
    path: String,
    identity: HandoffSocketIdentity,
    request: HandoffPageRequest
  ) throws -> HandoffPageResponse {
    guard try validateHandoffSocket(path) == identity else {
      throw LiveTelemetryHandoffError.invalidSocket
    }
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LiveTelemetryHandoffError.transport(errno) }
    defer { Darwin.close(descriptor) }
    var noSignal: Int32 = 1
    _ = setsockopt(
      descriptor,
      SOL_SOCKET,
      SO_NOSIGPIPE,
      &noSignal,
      socklen_t(MemoryLayout.size(ofValue: noSignal)))
    try setHandoffTimeouts(descriptor)
    var address = try handoffSocketAddress(path)
    try connectHandoff(descriptor, address: &address)
    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(descriptor, &peerUID, &peerGID) == 0, peerUID == getuid() else {
      throw LiveTelemetryHandoffError.invalidSocket
    }
    guard try validateHandoffSocket(path) == identity else {
      throw LiveTelemetryHandoffError.invalidSocket
    }

    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let payload: Data
    do {
      payload = try encoder.encode(request)
    } catch {
      throw LiveTelemetryHandoffError.invalidPayload
    }
    guard payload.count <= 1_024 else { throw LiveTelemetryHandoffError.invalidPayload }
    try writeHandoffFrame(payload, to: descriptor)
    let responsePayload = try readHandoffFrame(from: descriptor, maximum: 2 * 1_024 * 1_024)
    guard responsePayload.starts(with: Data("bplist00".utf8)) else {
      throw LiveTelemetryHandoffError.invalidPayload
    }
    do {
      return try PropertyListDecoder().decode(HandoffPageResponse.self, from: responsePayload)
    } catch {
      throw LiveTelemetryHandoffError.invalidPayload
    }
  }

  private static func connectHandoff(
    _ descriptor: Int32,
    address: inout sockaddr_un
  ) throws {
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
      throw LiveTelemetryHandoffError.transport(errno)
    }
    let addressLength = socklen_t(address.sun_len)
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, addressLength)
      }
    }
    var connectError: Int32 = 0
    if result != 0 {
      if errno == EINPROGRESS {
        var item = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        var pollResult: Int32
        repeat {
          pollResult = Darwin.poll(&item, 1, 1_000)
        } while pollResult < 0 && errno == EINTR
        if pollResult == 0 {
          connectError = ETIMEDOUT
        } else if pollResult < 0 {
          connectError = errno
        } else {
          var socketError: Int32 = 0
          var size = socklen_t(MemoryLayout.size(ofValue: socketError))
          if getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &size) != 0 {
            connectError = errno
          } else {
            connectError = socketError
          }
        }
      } else {
        connectError = errno
      }
    }
    guard connectError == 0 else {
      throw LiveTelemetryHandoffError.transport(connectError)
    }
  }

  private static func setHandoffTimeouts(_ descriptor: Int32) throws {
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
      guard setsockopt(
        descriptor,
        SOL_SOCKET,
        option,
        &timeout,
        socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
      else { throw LiveTelemetryHandoffError.transport(errno) }
    }
  }

  private static func handoffSocketAddress(_ path: String) throws -> sockaddr_un {
    let bytes = path.utf8CString
    var address = sockaddr_un()
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw LiveTelemetryHandoffError.invalidSocket
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
    }
    return address
  }

  private static func writeHandoffFrame(_ payload: Data, to descriptor: Int32) throws {
    guard payload.count <= Int(UInt32.max) else {
      throw LiveTelemetryHandoffError.invalidPayload
    }
    var size = UInt32(payload.count).bigEndian
    var frame = Data(bytes: &size, count: MemoryLayout<UInt32>.size)
    frame.append(payload)
    let deadline = handoffDeadline()
    var offset = 0
    while offset < frame.count {
      guard handoffMonotonicNanoseconds() < deadline else {
        throw LiveTelemetryHandoffError.transport(ETIMEDOUT)
      }
      let result = frame.withUnsafeBytes { bytes in
        Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), frame.count - offset)
      }
      if result > 0 {
        offset += result
      } else if result < 0 && errno == EINTR {
        continue
      } else if result < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        try waitForHandoff(descriptor, events: Int16(POLLOUT), deadline: deadline)
      } else {
        throw LiveTelemetryHandoffError.transport(result == 0 ? EIO : errno)
      }
    }
  }

  private static func readHandoffFrame(from descriptor: Int32, maximum: Int) throws -> Data {
    let deadline = handoffDeadline()
    let header = try readHandoffExactly(4, from: descriptor, deadline: deadline)
    let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard size > 0, Int(size) <= maximum else {
      throw LiveTelemetryHandoffError.invalidPayload
    }
    return try readHandoffExactly(Int(size), from: descriptor, deadline: deadline)
  }

  private static func readHandoffExactly(
    _ count: Int,
    from descriptor: Int32,
    deadline: UInt64
  ) throws -> Data {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
      guard handoffMonotonicNanoseconds() < deadline else {
        throw LiveTelemetryHandoffError.transport(ETIMEDOUT)
      }
      let result = data.withUnsafeMutableBytes { bytes in
        Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), count - offset)
      }
      if result > 0 {
        offset += result
      } else if result < 0 && errno == EINTR {
        continue
      } else if result < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        try waitForHandoff(descriptor, events: Int16(POLLIN), deadline: deadline)
      } else {
        throw LiveTelemetryHandoffError.transport(result == 0 ? ECONNRESET : errno)
      }
    }
    return data
  }

  private static func handoffDeadline() -> UInt64 {
    let (deadline, overflow) = handoffMonotonicNanoseconds().addingReportingOverflow(1_000_000_000)
    return overflow ? UInt64.max : deadline
  }

  private static func handoffMonotonicNanoseconds() -> UInt64 {
    var value = timespec()
    guard clock_gettime(CLOCK_MONOTONIC, &value) == 0 else { return UInt64.max }
    let seconds = UInt64(value.tv_sec)
    let nanoseconds = UInt64(value.tv_nsec)
    let (scaledSeconds, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
    if overflow { return UInt64.max }
    let (result, additionOverflow) = scaledSeconds.addingReportingOverflow(nanoseconds)
    return additionOverflow ? UInt64.max : result
  }

  private static func waitForHandoff(
    _ descriptor: Int32,
    events: Int16,
    deadline: UInt64
  ) throws {
    while true {
      let now = handoffMonotonicNanoseconds()
      guard now < deadline else { throw LiveTelemetryHandoffError.transport(ETIMEDOUT) }
      let remaining = deadline - now
      let roundedMilliseconds = remaining / 1_000_000 + (remaining % 1_000_000 == 0 ? 0 : 1)
      let timeout = Int32(min(roundedMilliseconds, UInt64(Int32.max)))
      var item = pollfd(fd: descriptor, events: events, revents: 0)
      let result = Darwin.poll(&item, 1, timeout)
      if result > 0 { return }
      if result == 0 { throw LiveTelemetryHandoffError.transport(ETIMEDOUT) }
      if errno != EINTR { throw LiveTelemetryHandoffError.transport(errno) }
    }
  }

  func page(
    requestedGeneration: UInt64?,
    afterSequence: UInt64?,
    limit: Int
  ) -> LiveTelemetryPage {
    let oldestSequence = firstSequence
    let generationReset = requestedGeneration == nil || requestedGeneration != generation
    let evictionReset: Bool
    if !generationReset, let afterSequence, let oldestSequence {
      evictionReset = afterSequence < oldestSequence && oldestSequence - afterSequence > 1
    } else {
      evictionReset = false
    }
    let reset = generationReset || evictionReset || afterSequence == nil

    let startOffset: Int
    if reset || count == 0 {
      startOffset = 0
    } else if let afterSequence, let oldestSequence, afterSequence >= oldestSequence {
      let distance = afterSequence - oldestSequence
      startOffset = distance >= UInt64(count) ? count : Int(distance) + 1
    } else {
      startOffset = 0
    }
    let pageCount = min(limit, count - startOffset)
    var pageSamples: [LiveTelemetrySample] = []
    pageSamples.reserveCapacity(pageCount)
    for offset in startOffset..<(startOffset + pageCount) {
      if let sample = storage[(head + offset) % capacity] { pageSamples.append(sample) }
    }
    return LiveTelemetryPage(
      generation: generation,
      reset: reset,
      samples: pageSamples,
      hasMore: startOffset + pageCount < count)
  }

  func append(
    continuousNanoseconds: UInt64,
    wallTimeUnixMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
    source: LiveSupply = .unknown,
    registryTimestamp: UInt64?,
    inputPowerWatts: Double?,
    batteryPowerWatts: Double? = nil,
    batteryCurrentMilliamps: Double? = nil,
    gapBeforeNanoseconds: UInt64 = 0,
    temperatures: LiveTemperatures = LiveTemperatures(),
    processes: [LiveProcess] = []
  ) {
    let powerState: LiveInputPowerState
    if inputPowerWatts == nil || registryTimestamp == nil {
      powerState = .missing
    } else if registryTimestamp == registryCursor {
      powerState = .stale
    } else if let registryCursor, let registryTimestamp, registryTimestamp < registryCursor {
      powerState = .reset
    } else {
      powerState = .fresh
    }
    registryCursor = registryTimestamp ?? registryCursor
    let selectedProcesses = LiveProcessSelector.select(processes).map { process in
      let boundedName =
        process.displayName.utf8.count <= Self.maximumProcessNameUTF8Bytes
        ? process.displayName : "pid-\(process.pid)"
      let name: String
      if let existing = internedNames[boundedName] {
        name = existing
      } else {
        if internedNameOrder.count == Self.maximumInternedProcessNames {
          internedNames.removeValue(forKey: internedNameOrder[internedNameCursor])
          internedNameOrder[internedNameCursor] = boundedName
          internedNameCursor =
            (internedNameCursor + 1) % Self.maximumInternedProcessNames
        } else {
          internedNameOrder.append(boundedName)
        }
        internedNames[boundedName] = boundedName
        name = boundedName
      }
      return LiveProcess(
        pid: process.pid,
        startIdentity: process.startIdentity,
        displayName: name,
        cpuPercent: process.cpuPercent,
        residentBytes: process.residentBytes)
    }
    let (combinedGap, gapOverflow) = gapBeforeNanoseconds.addingReportingOverflow(
      pendingHandoffGapNanoseconds)
    let effectiveGap = gapOverflow ? UInt64.max : combinedGap
    pendingHandoffGapNanoseconds = 0
    let sample = LiveTelemetrySample(
        sequence: nextSequence,
        continuousNanoseconds: continuousNanoseconds,
        wallTimeUnixMilliseconds: wallTimeUnixMilliseconds,
        source: source,
        power: LiveInputPower(
          registryTimestamp: registryCursor,
          watts: inputPowerWatts,
          state: powerState),
        batteryPowerWatts: batteryPowerWatts,
        batteryCurrentMilliamps: batteryCurrentMilliamps,
        gapBeforeNanoseconds: effectiveGap,
        temperatures: temperatures,
        processes: selectedProcesses, descriptor: { descriptors.descriptor(for: $0) })
    nextSequence &+= 1
    if count == capacity {
      storage[head] = sample
      head = (head + 1) % capacity
    } else {
      storage[(head + count) % capacity] = sample
      count += 1
    }
    let cutoff =
      continuousNanoseconds > windowNanoseconds
      ? continuousNanoseconds - windowNanoseconds : 0
    while count > 0, let first = storage[head], first.continuousNanoseconds < cutoff {
      storage[head] = nil
      head = (head + 1) % capacity
      count -= 1
    }
  }

  func restart() {
    storage = Array(repeating: nil, count: capacity)
    head = 0
    count = 0
    nextSequence = 0
    registryCursor = nil
    descriptors = ProcessDescriptors()
    internedNames.removeAll()
    internedNameOrder.removeAll()
    internedNameCursor = 0
    pendingHandoffGapNanoseconds = 0
    generation = nextGeneration?() ?? generation &+ 1
  }

  var estimatedMemoryBytes: Int {
    var bytes = 32 + storage.count * MemoryLayout<LiveTelemetrySample?>.stride
    var seen = Set<ObjectIdentifier>()
    func include(_ descriptor: ProcessDescriptor) {
      if seen.insert(ObjectIdentifier(descriptor)).inserted {
        bytes += 64 + descriptor.displayName.utf8.count
      }
    }
    for descriptor in descriptors.cached { include(descriptor) }
    bytes += descriptors.cached.count * 64
    for case let sample? in storage {
      bytes += 32 + sample.readings.capacity * MemoryLayout<ProcessReading>.stride
      for row in sample.readings { include(row.descriptor) }
    }
    for name in internedNames.keys {
      bytes += 128 + name.utf8.count
    }
    bytes += internedNameOrder.count * MemoryLayout<String>.stride
    return bytes
  }
}