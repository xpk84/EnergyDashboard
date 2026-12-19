import Foundation

struct LiveRuntimeReading {
  let source: LiveSupply
  let registryTimestamp: UInt64?
  let inputPowerWatts: Double?
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  let temperatures: LiveTemperatures
}

final class LiveRuntime: @unchecked Sendable {
  static let cadenceNanoseconds: UInt64 = 10_000_000_000
  static let inferredGapThresholdNanoseconds: UInt64 = 15_000_000_000

  private let lock = NSLock()
  private let buffer: LiveTelemetryBuffer
  private let processSample: (UInt64?) -> [LiveProcess]
  private var lastProcessBaselineNanoseconds: UInt64?
  private var sleepStartedNanoseconds: UInt64?
  private var pendingGapNanoseconds: UInt64 = 0
  private var sleeping = false
  private var started = false

  init(
    buffer: LiveTelemetryBuffer = LiveTelemetryBuffer(),
    processSample: @escaping (UInt64?) -> [LiveProcess]
  ) {
    self.buffer = buffer
    self.processSample = processSample
  }

  func start(_ continuousNanoseconds: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard !started else { return }
    _ = processSample(nil)
    lastProcessBaselineNanoseconds = continuousNanoseconds
    started = true
  }

  func sleep(_ continuousNanoseconds: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard started, !sleeping else { return }
    sleeping = true
    sleepStartedNanoseconds = continuousNanoseconds
    lastProcessBaselineNanoseconds = nil
  }

  func wake(_ continuousNanoseconds: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard started, sleeping else { return }
    if let sleepStartedNanoseconds, continuousNanoseconds >= sleepStartedNanoseconds {
      let (combinedGap, overflow) = pendingGapNanoseconds.addingReportingOverflow(
        continuousNanoseconds - sleepStartedNanoseconds)
      pendingGapNanoseconds = overflow ? UInt64.max : combinedGap
    }
    _ = processSample(nil)
    lastProcessBaselineNanoseconds = continuousNanoseconds
    sleepStartedNanoseconds = nil
    sleeping = false
  }

  func tick(
    continuousNanoseconds: UInt64,
    wallTimeUnixMilliseconds: Int64,
    reading: LiveRuntimeReading
  ) {
    lock.lock()
    defer { lock.unlock() }
    guard started, !sleeping else { return }

    let interval: UInt64?
    if let baseline = lastProcessBaselineNanoseconds, continuousNanoseconds >= baseline {
      interval = continuousNanoseconds - baseline
    } else {
      interval = nil
    }
    guard reading.source == .ac || reading.source == .battery else {
      if let interval { addPendingGap(interval) }
      _ = processSample(nil)
      lastProcessBaselineNanoseconds = continuousNanoseconds
      return
    }
    let processes: [LiveProcess]
    if let interval, interval > Self.inferredGapThresholdNanoseconds {
      addPendingGap(interval)
      processes = processSample(nil)
    } else {
      processes = processSample(interval)
    }
    lastProcessBaselineNanoseconds = continuousNanoseconds

    buffer.append(
      continuousNanoseconds: continuousNanoseconds,
      wallTimeUnixMilliseconds: wallTimeUnixMilliseconds,
      source: reading.source,
      registryTimestamp: reading.registryTimestamp,
      inputPowerWatts: reading.inputPowerWatts,
      batteryPowerWatts: reading.batteryPowerWatts,
      batteryCurrentMilliamps: reading.batteryCurrentMilliamps,
      gapBeforeNanoseconds: pendingGapNanoseconds,
      temperatures: reading.temperatures,
      processes: processes)
    pendingGapNanoseconds = 0
  }

  private func addPendingGap(_ gap: UInt64) {
    let (combined, overflow) = pendingGapNanoseconds.addingReportingOverflow(gap)
    pendingGapNanoseconds = overflow ? UInt64.max : combined
  }

  func page(_ request: TelemetryPageRequest) throws -> TelemetryPageResponse {
    try page(request, onMaterialize: { _ in })
  }

  func page(
    _ request: TelemetryPageRequest,
    onMaterialize: (UInt64) -> Void
  ) throws -> TelemetryPageResponse {
    guard request.limit > 0, request.limit <= TelemetryWire.maximumPageLimit else {
      throw TelemetryWireError.invalidLimit
    }
    lock.lock()
    let page = buffer.page(
      requestedGeneration: request.generation,
      afterSequence: request.afterSequence,
      limit: Int(request.limit))
    lock.unlock()
    return TelemetryPageResponse(
      generation: page.generation,
      reset: page.reset,
      samples: page.samples.map { sample in
        onMaterialize(sample.sequence)
        return TelemetryWireSequencedSample(
          sequence: sample.sequence,
          sample: wireSample(sample))
      },
      hasMore: page.hasMore)
  }

  func snapshot() -> TelemetryWireSnapshot {
    lock.lock()
    defer { lock.unlock() }
    return TelemetryWireSnapshot(
      generation: buffer.generation,
      samples: buffer.samples.map { sample in
        TelemetryWireSequencedSample(
          sequence: sample.sequence,
          sample: wireSample(sample))
      })
  }

  private func wireSample(_ sample: LiveTelemetrySample) -> TelemetryWireSample {
    let powerState: TelemetryWirePowerState
    switch sample.power.state {
    case .missing: powerState = .missing
    case .fresh: powerState = .fresh
    case .stale: powerState = .stale
    case .reset: powerState = .reset
    }
    return TelemetryWireSample(
      wallTimeUnixMilliseconds: sample.wallTimeUnixMilliseconds,
      continuousNanoseconds: sample.continuousNanoseconds,
      source: sample.source.rawValue,
      power: TelemetryWirePower(
        registryTimestamp: sample.power.registryTimestamp,
        watts: sample.power.watts,
        state: powerState),
      batteryPowerWatts: sample.batteryPowerWatts,
      batteryCurrentMilliamps: sample.batteryCurrentMilliamps,
      gapBeforeNanoseconds: sample.gapBeforeNanoseconds,
      temperatures: TelemetryWireTemperatures(
        batteryC: sample.temperatures.batteryC,
        batteryMaxC: sample.temperatures.batteryMaxC,
        cpuC: sample.temperatures.cpuC,
        cpuMaxC: sample.temperatures.cpuMaxC),
      processes: sample.processes.map {
        TelemetryWireProcess(
          pid: $0.pid,
          startIdentity: $0.startIdentity,
          displayName: $0.displayName,
          cpuPercent: $0.cpuPercent,
          residentBytes: $0.residentBytes)
      })
  }
}
