import Darwin
import Foundation

extension TelemetryWireSample {
  init(liveSample: LiveTelemetrySample) {
    let powerState: TelemetryWirePowerState
    switch liveSample.power.state {
    case .missing: powerState = .missing
    case .fresh: powerState = .fresh
    case .stale: powerState = .stale
    case .reset: powerState = .reset
    }
    self.init(
      wallTimeUnixMilliseconds: liveSample.wallTimeUnixMilliseconds,
      continuousNanoseconds: liveSample.continuousNanoseconds,
      source: liveSample.source.rawValue,
      power: TelemetryWirePower(
        registryTimestamp: liveSample.power.registryTimestamp,
        watts: liveSample.power.watts,
        state: powerState),
      batteryPowerWatts: liveSample.batteryPowerWatts,
      batteryCurrentMilliamps: liveSample.batteryCurrentMilliamps,
      gapBeforeNanoseconds: liveSample.gapBeforeNanoseconds,
      temperatures: TelemetryWireTemperatures(
        batteryC: liveSample.temperatures.batteryC,
        batteryMaxC: liveSample.temperatures.batteryMaxC,
        cpuC: liveSample.temperatures.cpuC,
        cpuMaxC: liveSample.temperatures.cpuMaxC),
      processes: liveSample.processes.map {
        TelemetryWireProcess(
          pid: $0.pid,
          startIdentity: $0.startIdentity,
          displayName: $0.displayName,
          cpuPercent: $0.cpuPercent,
          residentBytes: $0.residentBytes)
      })
  }
}

extension TelemetryWireSnapshot {
  init(
    generation: UInt64,
    firstSequence: UInt64,
    liveSamples: [LiveTelemetrySample]
  ) throws {
    if liveSamples.count > 1,
      firstSequence > UInt64.max - UInt64(liveSamples.count - 1)
    {
      throw LiveSocketError.sequenceOverflow
    }
    self.init(
      generation: generation,
      samples: liveSamples.enumerated().map { index, sample in
        TelemetryWireSequencedSample(
          sequence: firstSequence + UInt64(index),
          sample: TelemetryWireSample(liveSample: sample))
      })
  }
}

enum LiveSocketError: Error, Equatable {
  case alreadyStarted
  case invalidParent
  case invalidSocketPath
  case pathTooLong
  case socketFailure(Int32)
  case bindFailure(Int32)
  case listenFailure(Int32)
  case connectFailure(Int32)
  case peerUIDMismatch
  case truncatedFrame
  case invalidFrameLength
  case sequenceOverflow
}

private struct LiveSocketFileIdentity: Equatable {
  let device: dev_t
  let inode: ino_t
  let owner: uid_t
}

enum LiveSocketPathPolicy {
  static func isOwnedSocket(
    _ info: stat,
    currentUID: uid_t,
    requireMode0600: Bool
  ) -> Bool {
    let socket = (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK)
    let modeAccepted = !requireMode0600 || (info.st_mode & 0o777) == 0o600
    return socket && info.st_uid == currentUID && modeAccepted
  }
}

private enum LiveSocketPOSIX {
  static func makeSocket() throws -> Int32 {
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LiveSocketError.socketFailure(errno) }
    var enabled: Int32 = 1
    _ = setsockopt(
      descriptor,
      SOL_SOCKET,
      SO_NOSIGPIPE,
      &enabled,
      socklen_t(MemoryLayout.size(ofValue: enabled)))
    return descriptor
  }

  static func address(_ path: String) throws -> (sockaddr_un, socklen_t) {
    let bytes = path.utf8CString
    var address = sockaddr_un()
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw LiveSocketError.pathTooLong
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sa_family_t>.size + bytes.count)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      bytes.withUnsafeBytes { source in
        destination.copyBytes(from: source)
      }
    }
    return (address, socklen_t(address.sun_len))
  }

  static func withAddress<T>(
    _ path: String,
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T
  ) throws -> T {
    var (address, length) = try address(path)
    return try withUnsafePointer(to: &address) { pointer in
      try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        try body($0, length)
      }
    }
  }

  static func readExactly(_ count: Int, from descriptor: Int32) throws -> Data {
    guard count >= 0 else { throw LiveSocketError.invalidFrameLength }
    var data = Data(count: count)
    var offset = 0
    while offset < count {
      let result = data.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return Darwin.read(descriptor, base.advanced(by: offset), count - offset)
      }
      if result == 0 { throw LiveSocketError.truncatedFrame }
      if result < 0 {
        if errno == EINTR { continue }
        throw LiveSocketError.socketFailure(errno)
      }
      offset += result
    }
    return data
  }

  static func writeAll(_ data: Data, to descriptor: Int32) throws {
    var offset = 0
    while offset < data.count {
      let result = data.withUnsafeBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
      }
      if result < 0 {
        if errno == EINTR { continue }
        throw LiveSocketError.socketFailure(errno)
      }
      if result == 0 { throw LiveSocketError.truncatedFrame }
      offset += result
    }
  }

  static func setAcceptedIOTimeouts(_ descriptor: Int32) throws {
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
      guard
        setsockopt(
          descriptor,
          SOL_SOCKET,
          option,
          &timeout,
          socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
      else {
        throw LiveSocketError.socketFailure(errno)
      }
    }
  }

  static func frame(_ payload: Data) throws -> Data {
    guard payload.count <= Int(UInt32.max) else { throw LiveSocketError.invalidFrameLength }
    var length = UInt32(payload.count).bigEndian
    var framed = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
    framed.append(payload)
    return framed
  }

  static func readFrame(from descriptor: Int32, maximum: Int) throws -> Data {
    let header = try readExactly(MemoryLayout<UInt32>.size, from: descriptor)
    let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard length > 0, Int(length) <= maximum else {
      throw LiveSocketError.invalidFrameLength
    }
    return try readExactly(Int(length), from: descriptor)
  }

  static func lstatPath(_ path: String) throws -> stat? {
    var info = stat()
    if lstat(path, &info) == 0 { return info }
    if errno == ENOENT { return nil }
    throw LiveSocketError.socketFailure(errno)
  }

  static func isSocket(_ info: stat) -> Bool {
    (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK)
  }

  static func fileIdentity(_ info: stat) -> LiveSocketFileIdentity {
    LiveSocketFileIdentity(device: info.st_dev, inode: info.st_ino, owner: info.st_uid)
  }

  static func validateParent(of path: String, currentUID: uid_t) throws {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    guard let info = try lstatPath(parent),
      (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
      info.st_uid == currentUID
    else {
      throw LiveSocketError.invalidParent
    }
  }

  static func validateSocketPath(_ path: String, currentUID: uid_t) throws -> stat {
    guard let info = try lstatPath(path),
      LiveSocketPathPolicy.isOwnedSocket(
        info,
        currentUID: currentUID,
        requireMode0600: true)
    else {
      throw LiveSocketError.invalidSocketPath
    }
    return info
  }

  static func peerUID(_ descriptor: Int32) throws -> uid_t {
    var effectiveUID: uid_t = 0
    var effectiveGID: gid_t = 0
    guard getpeereid(descriptor, &effectiveUID, &effectiveGID) == 0 else {
      throw LiveSocketError.socketFailure(errno)
    }
    return effectiveUID
  }
}

final class LiveTelemetrySocketServer: @unchecked Sendable {
  typealias PeerUIDProvider = (Int32) throws -> uid_t
  typealias PageProvider = (TelemetryPageRequest) throws -> TelemetryPageResponse

  private let socketPath: String
  private let pageProvider: PageProvider
  private let peerUIDProvider: PeerUIDProvider
  private let currentUID: uid_t
  private let queue = DispatchQueue(label: "LiveTelemetrySocketServer")
  private let group = DispatchGroup()
  private let lock = NSLock()
  private var listener: Int32 = -1
  private var activeClient: Int32 = -1
  private var ownedIdentity: LiveSocketFileIdentity?

  init(
    socketPath: String,
    snapshotProvider: @escaping () -> TelemetryWireSnapshot,
    peerUIDProvider: @escaping PeerUIDProvider = LiveSocketPOSIX.peerUID
  ) {
    self.socketPath = socketPath
    self.pageProvider = { request in
      try TelemetryPageAssembler.makePage(snapshot: snapshotProvider(), request: request)
    }
    self.peerUIDProvider = peerUIDProvider
    self.currentUID = getuid()
  }

  init(
    socketPath: String,
    pageProvider: @escaping PageProvider,
    peerUIDProvider: @escaping PeerUIDProvider = LiveSocketPOSIX.peerUID
  ) {
    self.socketPath = socketPath
    self.pageProvider = pageProvider
    self.peerUIDProvider = peerUIDProvider
    self.currentUID = getuid()
  }

  deinit {
    stop()
  }

  func start() throws {
    lock.lock()
    defer { lock.unlock() }
    guard listener < 0 else { throw LiveSocketError.alreadyStarted }

    try LiveSocketPOSIX.validateParent(of: socketPath, currentUID: currentUID)
    if let existing = try LiveSocketPOSIX.lstatPath(socketPath) {
      guard
        LiveSocketPathPolicy.isOwnedSocket(
          existing,
          currentUID: currentUID,
          requireMode0600: false)
      else {
        throw LiveSocketError.invalidSocketPath
      }
      guard unlink(socketPath) == 0 else { throw LiveSocketError.socketFailure(errno) }
    }

    let descriptor = try LiveSocketPOSIX.makeSocket()
    var boundIdentity: LiveSocketFileIdentity?
    do {
      let result = try LiveSocketPOSIX.withAddress(socketPath) { address, length in
        Darwin.bind(descriptor, address, length)
      }
      guard result == 0 else { throw LiveSocketError.bindFailure(errno) }
      guard let boundInfo = try LiveSocketPOSIX.lstatPath(socketPath),
        LiveSocketPathPolicy.isOwnedSocket(
          boundInfo,
          currentUID: currentUID,
          requireMode0600: false)
      else {
        throw LiveSocketError.invalidSocketPath
      }
      boundIdentity = LiveSocketPOSIX.fileIdentity(boundInfo)
      guard chmod(socketPath, 0o600) == 0 else { throw LiveSocketError.socketFailure(errno) }
      let info = try LiveSocketPOSIX.validateSocketPath(socketPath, currentUID: currentUID)
      guard Darwin.listen(descriptor, 8) == 0 else { throw LiveSocketError.listenFailure(errno) }
      listener = descriptor
      ownedIdentity = LiveSocketPOSIX.fileIdentity(info)
      group.enter()
      queue.async { [self] in
        acceptLoop(descriptor)
        group.leave()
      }
    } catch {
      Darwin.close(descriptor)
      if let boundIdentity,
        let current = try? LiveSocketPOSIX.lstatPath(socketPath),
        LiveSocketPathPolicy.isOwnedSocket(
          current,
          currentUID: currentUID,
          requireMode0600: false),
        LiveSocketPOSIX.fileIdentity(current) == boundIdentity
      {
        _ = unlink(socketPath)
      }
      throw error
    }
  }

  func stop() {
    lock.lock()
    let descriptor = listener
    listener = -1
    let client = activeClient
    activeClient = -1
    let identity = ownedIdentity
    ownedIdentity = nil
    lock.unlock()

    if descriptor >= 0 {
      _ = Darwin.shutdown(descriptor, SHUT_RDWR)
      _ = Darwin.close(descriptor)
      if client >= 0 { _ = Darwin.shutdown(client, SHUT_RDWR) }
      group.wait()
    }
    guard let identity,
      let info = try? LiveSocketPOSIX.lstatPath(socketPath),
      LiveSocketPathPolicy.isOwnedSocket(
        info,
        currentUID: currentUID,
        requireMode0600: true),
      LiveSocketPOSIX.fileIdentity(info) == identity
    else {
      return
    }
    _ = unlink(socketPath)
  }

  private func acceptLoop(_ descriptor: Int32) {
    while true {
      lock.lock()
      let running = listener == descriptor
      lock.unlock()
      if !running { return }

      let client = Darwin.accept(descriptor, nil, nil)
      if client < 0 {
        if errno == EINTR { continue }
        return
      }
      lock.lock()
      guard listener == descriptor else {
        lock.unlock()
        Darwin.close(client)
        return
      }
      activeClient = client
      lock.unlock()

      var enabled: Int32 = 1
      _ = setsockopt(
        client,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &enabled,
        socklen_t(MemoryLayout.size(ofValue: enabled)))
      do {
        try LiveSocketPOSIX.setAcceptedIOTimeouts(client)
      } catch {
        Darwin.close(client)
        lock.lock()
        if activeClient == client { activeClient = -1 }
        lock.unlock()
        continue
      }
      handle(client)

      lock.lock()
      if activeClient == client { activeClient = -1 }
      lock.unlock()
    }
  }

  private func handle(_ descriptor: Int32) {
    defer { Darwin.close(descriptor) }
    do {
      guard try peerUIDProvider(descriptor) == currentUID else {
        throw LiveSocketError.peerUIDMismatch
      }
      let requestPayload = try LiveSocketPOSIX.readFrame(
        from: descriptor,
        maximum: TelemetryWire.maximumRequestBytes)
      let request = try TelemetryWireCodec.decodeRequest(requestPayload)
      var response = try pageProvider(request)
      response.agentVersion = "0.2.3"
      let responsePayload = try TelemetryWireCodec.encodeResponse(response)
      try LiveSocketPOSIX.writeAll(try LiveSocketPOSIX.frame(responsePayload), to: descriptor)
    } catch {
      return
    }
  }
}

struct LiveTelemetrySocketClient {
  let socketPath: String

  func request(_ request: TelemetryPageRequest) throws -> TelemetryPageResponse {
    let currentUID = getuid()
    try LiveSocketPOSIX.validateParent(of: socketPath, currentUID: currentUID)
    _ = try LiveSocketPOSIX.validateSocketPath(socketPath, currentUID: currentUID)
    let descriptor = try LiveSocketPOSIX.makeSocket()
    defer { Darwin.close(descriptor) }
    let result = try LiveSocketPOSIX.withAddress(socketPath) { address, length in
      Darwin.connect(descriptor, address, length)
    }
    guard result == 0 else { throw LiveSocketError.connectFailure(errno) }
    guard try LiveSocketPOSIX.peerUID(descriptor) == currentUID else {
      throw LiveSocketError.peerUIDMismatch
    }
    let requestPayload = try TelemetryWireCodec.encodeRequest(request)
    try LiveSocketPOSIX.writeAll(try LiveSocketPOSIX.frame(requestPayload), to: descriptor)
    let responsePayload = try LiveSocketPOSIX.readFrame(
      from: descriptor,
      maximum: TelemetryWire.maximumResponseBytes)
    return try TelemetryWireCodec.decodeResponse(responsePayload)
  }
}
