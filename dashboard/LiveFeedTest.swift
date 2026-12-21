import Foundation

@main struct LiveFeedTest {
  static func main() {
    let lock = NSLock()
    var requests = [TelemetryPageRequest]()
    var attempt = 0
    let first = TelemetryWireSequencedSample(sequence: 4, sample: sample(4))
    let second = TelemetryWireSequencedSample(sequence: 5, sample: sample(5))
    let replacement = TelemetryWireSequencedSample(sequence: 0, sample: sample(6))
    let transport: (TelemetryPageRequest) throws -> TelemetryPageResponse = { request in
      lock.lock()
      defer { lock.unlock() }
      requests.append(request)
      attempt += 1
      switch attempt {
      case 1: throw LiveFeedError.unavailable
      case 2:
        return TelemetryPageResponse(generation: 10, reset: true, samples: [first], hasMore: true)
      case 3:
        return TelemetryPageResponse(generation: 10, reset: false, samples: [second], hasMore: false)
      default:
        return TelemetryPageResponse(
          generation: 11, reset: true, samples: [replacement], hasMore: false)
      }
    }
    var deliveries = [LiveFeedBatch]()
    let feed = LiveFeed(
      request: transport, pollDelay: 0.04, retryDelay: 0.02, maximumPagesPerPoll: 2
    ) { batch in
      if batch.connected { deliveries.append(batch) }
    }
    feed.start()
    check("retry and ordered pages") {
      deliveries.count >= 2 && deliveries[0].samples.map(\.sequence) == [4]
        && deliveries[1].samples.map(\.sequence) == [5]
    }
    check("cursor advances within generation") {
      lock.lock()
      defer { lock.unlock() }
      return requests.count >= 3 && requests[2].generation == 10 && requests[2].afterSequence == 4
    }
    check("generation reset is delivered") {
      deliveries.contains { $0.generation == 11 && $0.reset && $0.samples.map(\.sequence) == [0] }
    }
    feed.stop()
    lock.lock()
    let stoppedAt = requests.count
    lock.unlock()
    RunLoop.main.run(until: Date().addingTimeInterval(0.18))
    lock.lock()
    let stopped = requests.count == stoppedAt
    let limits = requests.map(\.limit)
    lock.unlock()
    require(stopped, "stop cancels polling")
    require(!limits.isEmpty && limits.allSatisfy { $0 == 64 } && TelemetryWire.maximumPageLimit == 256,
            "viewer reads 64 per page without reducing legacy wire capacity")

    // A blocked AppKit run loop must not queue a full day of telemetry.
    let counter = NSLock()
    var issued = 0
    var received = [UInt64]()
    let slow = LiveFeed(request: { _ in
      counter.lock(); defer { counter.unlock() }
      issued += 1
      let row = TelemetryWireSequencedSample(sequence: UInt64(issued), sample: sample(1))
      return TelemetryPageResponse(generation: 1, reset: issued == 1, samples: [row], hasMore: issued < 20)
    }, pollDelay: 1) { received.append(contentsOf: $0.samples.map(\.sequence)) }
    slow.start()
    Thread.sleep(forTimeInterval: 0.15)
    counter.lock(); let ahead = issued; counter.unlock()
    require(ahead == 1, "native delivery backpressure before next page")
    check("native delivery resumes in order") { received == (1...20).map(UInt64.init) }
    slow.stop()

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ed-\(getpid())", isDirectory: true)
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let socket = directory.appendingPathComponent(".energy-live.sock")
    let server = LiveTelemetrySocketServer(socketPath: socket.path) {
      TelemetryWireSnapshot(generation: 42, samples: [first, second])
    }
    try! server.start()
    var socketBatches = [LiveFeedBatch]()
    let socketFeed = LiveFeed(socketURL: socket) { socketBatches.append($0) }
    socketFeed.start()
    check("real UNIX socket page reaches dashboard client") {
      socketBatches.first?.generation == 42
        && socketBatches.flatMap(\.samples).map(\.sequence) == [4, 5]
    }
    socketFeed.stop()
    require(socketBatches.first?.agentVersion == "0.5.0", "native transport version")
    require(socketBatches.first?.agentPID == getpid(), "native transport identifies actual UNIX peer")
    var events = [LiveFeedBatch]()
    var calls = 0
    let monitor = LiveFeed(request: { _ in
      calls += 1
      if calls == 2 { throw LiveFeedError.unavailable }
      return TelemetryPageResponse(generation: 5, reset: false, samples: [], hasMore: false,
                                   agentVersion: calls == 1 ? "7.8" : nil)
    }, pollDelay: 0.02, retryDelay: 0.02) { events.append($0) }
    monitor.start()
    check("empty page version, disconnect and legacy reconnect") {
      events.count >= 3 && events[0].agentVersion == "7.8"
        && !events[1].connected && events[2].connected
        && events[2].agentVersion == nil
    }
    monitor.stop()
    server.stop()
    require(!FileManager.default.fileExists(atPath: socket.path), "socket server teardown")
  }

  static func sample(_ value: UInt64) -> TelemetryWireSample {
    TelemetryWireSample(
      wallTimeUnixMilliseconds: Int64(value), continuousNanoseconds: value,
      power: TelemetryWirePower(registryTimestamp: value, watts: Double(value), state: .fresh),
      temperatures: TelemetryWireTemperatures(), processes: [])
  }

  static func check(_ label: String, _ predicate: () -> Bool) {
    let end = Date().addingTimeInterval(2)
    while !predicate() && Date() < end {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    require(predicate(), label)
  }

  static func require(_ value: Bool, _ label: String) {
    guard value else {
      print("FAIL:", label)
      exit(1)
    }
    print("PASS:", label)
  }
}