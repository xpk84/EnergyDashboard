import Foundation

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
  let processes: [LiveProcess]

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
    processes: [LiveProcess]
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
    self.processes = processes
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
  private var internedNames: [String: String] = [:]
  private var internedNameOrder: [String] = []
  private var internedNameCursor = 0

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
        gapBeforeNanoseconds: gapBeforeNanoseconds,
        temperatures: temperatures,
        processes: selectedProcesses)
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
    internedNames.removeAll()
    internedNameOrder.removeAll()
    internedNameCursor = 0
    generation = nextGeneration?() ?? generation &+ 1
  }

  var estimatedMemoryBytes: Int {
    var bytes = 32 + storage.count * MemoryLayout<LiveTelemetrySample?>.stride
    for sample in samples {
      bytes += 32 + sample.processes.count * MemoryLayout<LiveProcess>.stride
    }
    for name in internedNames.keys {
      bytes += 128 + name.utf8.count
    }
    bytes += internedNameOrder.count * MemoryLayout<String>.stride
    return bytes
  }
}
