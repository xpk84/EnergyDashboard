import Foundation

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
  exit(1)
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else { fail(message) }
  print("PASS: \(message)")
}

private struct RuntimeHarness {
  let start: (UInt64) -> Void
  let sleep: (UInt64) -> Void
  let wake: (UInt64) -> Void
  let tick: (UInt64, Int64, LiveRuntimeReading) -> Void
  let snapshot: () -> TelemetryWireSnapshot
}

private protocol InstrumentedRuntimePageProvider {
  func page(
    _ request: TelemetryPageRequest,
    onMaterialize: (UInt64) -> Void
  ) throws -> TelemetryPageResponse
}

private extension InstrumentedRuntimePageProvider {
  func page(
    _ request: TelemetryPageRequest,
    onMaterialize: (UInt64) -> Void
  ) throws -> TelemetryPageResponse {
    TelemetryPageResponse(
      generation: request.generation ?? 0,
      reset: true,
      samples: [],
      hasMore: false)
  }
}

#if LIVE_RUNTIME_IMPLEMENTED
extension LiveRuntime: InstrumentedRuntimePageProvider {}
#endif

#if LIVE_RUNTIME_IMPLEMENTED
private func makeRuntime(
  buffer: LiveTelemetryBuffer,
  processSample: @escaping (UInt64?) -> [LiveProcess]
) -> RuntimeHarness {
  let runtime = LiveRuntime(buffer: buffer, processSample: processSample)
  return RuntimeHarness(
    start: runtime.start,
    sleep: runtime.sleep,
    wake: runtime.wake,
    tick: { continuous, wall, reading in
      runtime.tick(
        continuousNanoseconds: continuous,
        wallTimeUnixMilliseconds: wall,
        reading: reading)
    },
    snapshot: runtime.snapshot)
}
#else
private struct LiveRuntimeReading {
  let source: LiveSupply
  let registryTimestamp: UInt64?
  let inputPowerWatts: Double?
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  let temperatures: LiveTemperatures
}

private extension Reading {
  func liveReading(source: LiveSupply, temperatures: Temperatures) -> LiveRuntimeReading {
    LiveRuntimeReading(
      source: source,
      registryTimestamp: nil,
      inputPowerWatts: nil,
      batteryPowerWatts: nil,
      batteryCurrentMilliamps: nil,
      temperatures: LiveTemperatures())
  }
}

private func makeRuntime(
  buffer: LiveTelemetryBuffer,
  processSample: @escaping (UInt64?) -> [LiveProcess]
) -> RuntimeHarness {
  RuntimeHarness(
    start: { _ in },
    sleep: { _ in },
    wake: { _ in },
    tick: { _, _, _ in },
    snapshot: { TelemetryWireSnapshot(generation: buffer.generation, samples: []) })
}
#endif

private func reading(
  source: LiveSupply = .ac,
  registry: UInt64? = 10,
  inputWatts: Double? = 42,
  batteryWatts: Double? = -1.5,
  batteryCurrent: Double? = -125,
  temperatures: LiveTemperatures = LiveTemperatures(
    batteryC: 31, batteryMaxC: 33, cpuC: 61, cpuMaxC: 70)
) -> LiveRuntimeReading {
  LiveRuntimeReading(
    source: source,
    registryTimestamp: registry,
    inputPowerWatts: inputWatts,
    batteryPowerWatts: batteryWatts,
    batteryCurrentMilliamps: batteryCurrent,
    temperatures: temperatures)
}

private func testStartupAndTick() {
  check(LiveRuntime.cadenceNanoseconds == 10_000_000_000, "live cadence is exactly 10 seconds")
  var intervals: [UInt64?] = []
  let process = LiveProcess(
    pid: 7,
    startIdentity: 8,
    displayName: "worker",
    cpuPercent: 12.5,
    residentBytes: 4_096)
  let runtime = makeRuntime(buffer: LiveTelemetryBuffer(generation: 91)) { interval in
    intervals.append(interval)
    return interval == nil ? [] : [process]
  }

  runtime.start(1_000_000_000)
  check(intervals.count == 1 && intervals[0] == nil, "startup establishes a process baseline")
  check(runtime.snapshot().samples.isEmpty, "startup does not create an early live sample")

  runtime.tick(11_000_000_000, 1_798_000_000_123, reading())
  let snapshot = runtime.snapshot()
  check(intervals.count == 2 && intervals[1] == 10_000_000_000, "first tick uses one awake cadence interval")
  check(snapshot.generation == 91, "snapshot preserves the live generation")
  check(snapshot.samples.map(\.sequence) == [0], "snapshot exposes the buffer's native sequence")
  guard let sample = snapshot.samples.first?.sample else { fail("first live sample is missing") }
  check(
    sample.wallTimeUnixMilliseconds == 1_798_000_000_123
      && sample.continuousNanoseconds == 11_000_000_000
      && sample.source == "ac",
    "tick records wall clock, continuous time, and source")
  check(
    sample.power == TelemetryWirePower(registryTimestamp: 10, watts: 42, state: .fresh)
      && sample.batteryPowerWatts == -1.5
      && sample.batteryCurrentMilliamps == -125,
    "tick records registry-fresh input power and battery flow")
  check(
    sample.temperatures
      == TelemetryWireTemperatures(batteryC: 31, batteryMaxC: 33, cpuC: 61, cpuMaxC: 70),
    "tick records independent temperature mean and max values")
  check(sample.processes.map(\.pid) == [7], "tick records process deltas")
}

private func testSleepWakeGapAndNoCatchup() {
  var intervals: [UInt64?] = []
  let runtime = makeRuntime(buffer: LiveTelemetryBuffer(generation: 5)) { interval in
    intervals.append(interval)
    return []
  }
  runtime.start(0)
  runtime.tick(10_000_000_000, 10_000, reading(registry: 1))
  runtime.sleep(20_000_000_000)
  runtime.tick(30_000_000_000, 30_000, reading(registry: 2))
  runtime.wake(50_000_000_000)

  check(runtime.snapshot().samples.count == 1, "sleep suppresses live ticks")
  check(intervals == [nil, 10_000_000_000, nil], "wake establishes a fresh process baseline")

  runtime.tick(60_000_000_000, 60_000, reading(registry: 2))
  let samples = runtime.snapshot().samples
  check(samples.count == 2, "wake does not synthesize catch-up samples")
  check(
    samples.last?.sample.gapBeforeNanoseconds == 30_000_000_000,
    "first post-wake sample carries the sleep gap")
  check(intervals.last == 10_000_000_000, "first post-wake CPU delta covers awake time only")
  check(samples.last?.sample.power.state == .fresh, "sleep does not consume registry freshness")

  runtime.tick(70_000_000_000, 70_000, reading(registry: 2))
  check(
    runtime.snapshot().samples.last?.sample.power.state == .stale,
    "repeated registry timestamp is stale after the first post-wake observation")
  check(
    runtime.snapshot().samples.last?.sample.gapBeforeNanoseconds == 0,
    "sleep gap is attached once")
}

private func testDelayedTickCreatesGapAndResetsCPU() {
  var intervals: [UInt64?] = []
  let process = LiveProcess(
    pid: 9,
    startIdentity: 10,
    displayName: "delayed",
    cpuPercent: 50,
    residentBytes: 1_024)
  let runtime = makeRuntime(buffer: LiveTelemetryBuffer(generation: 6)) { interval in
    intervals.append(interval)
    return interval == nil ? [] : [process]
  }
  runtime.start(0)
  runtime.tick(10_000_000_000, 10_000, reading(registry: 1))
  runtime.tick(40_000_000_000, 40_000, reading(registry: 2))

  let delayed = runtime.snapshot().samples
  check(
    intervals == [nil, 10_000_000_000, nil],
    "a tick delayed beyond the cadence tolerance resets the process CPU baseline")
  check(
    delayed.last?.sample.gapBeforeNanoseconds == 30_000_000_000,
    "a tick delayed beyond the cadence tolerance records the inferred gap")
  check(delayed.last?.sample.processes.isEmpty == true, "delayed CPU is not bridged into the sample")

  runtime.tick(50_000_000_000, 50_000, reading(registry: 3))
  let resumed = runtime.snapshot().samples.last?.sample
  check(intervals.last == 10_000_000_000, "CPU resumes from the delayed-tick baseline")
  check(
    resumed?.gapBeforeNanoseconds == 0 && resumed?.processes.map(\.pid) == [9],
    "the inferred delayed gap is attached once")
}

private func testSingleMissedCadenceCreatesGap() {
  var intervals: [UInt64?] = []
  let runtime = makeRuntime(buffer: LiveTelemetryBuffer(generation: 7)) { interval in
    intervals.append(interval)
    return []
  }
  runtime.start(0)
  runtime.tick(10_000_000_000, 10_000, reading(registry: 1))
  runtime.tick(30_000_000_000, 30_000, reading(registry: 2))
  check(
    runtime.snapshot().samples.last?.sample.gapBeforeNanoseconds == 20_000_000_000,
    "one missed 10-second cadence creates an inferred gap")
  check(
    intervals == [nil, 10_000_000_000, nil],
    "one missed cadence resets the process CPU baseline")
}

private func testSkippedSupplyCreatesGapAndResetsCPU() {
  var intervals: [UInt64?] = []
  let process = LiveProcess(
    pid: 11,
    startIdentity: 12,
    displayName: "supply-gap",
    cpuPercent: 25,
    residentBytes: 2_048)
  let runtime = makeRuntime(buffer: LiveTelemetryBuffer(generation: 8)) { interval in
    intervals.append(interval)
    return interval == nil ? [] : [process]
  }
  runtime.start(0)
  runtime.tick(10_000_000_000, 10_000, reading(source: .ac, registry: 1))
  runtime.tick(20_000_000_000, 20_000, reading(source: .unknown, registry: 2))
  runtime.tick(30_000_000_000, 30_000, reading(source: .ups, registry: 3))
  runtime.tick(40_000_000_000, 40_000, reading(source: .battery, registry: 4))

  let samples = runtime.snapshot().samples
  check(samples.count == 2, "unknown and UPS ticks remain absent from live history")
  check(
    intervals == [nil, 10_000_000_000, nil, nil, 10_000_000_000],
    "each skipped unknown or UPS interval resets the process CPU baseline")
  check(
    samples.last?.sample.gapBeforeNanoseconds == 20_000_000_000,
    "skipped unknown and UPS intervals accumulate into the next sample gap")
  check(
    samples.last?.sample.processes.map(\.pid) == [11],
    "CPU resumes only after the most recent skipped-supply baseline")
}

private func testSupplyFilterAndNativeSequences() {
  let buffer = LiveTelemetryBuffer(capacity: 2, windowNanoseconds: 1_000, generation: 12)
  let runtime = makeRuntime(buffer: buffer) { _ in [] }
  runtime.start(0)
  runtime.tick(10, 10, reading(source: .unknown, registry: 1))
  runtime.tick(20, 20, reading(source: .ups, registry: 2))
  check(runtime.snapshot().samples.isEmpty, "unknown and UPS sources do not enter live history")

  runtime.tick(30, 30, reading(source: .ac, registry: 3))
  runtime.tick(40, 40, reading(source: .battery, registry: 4))
  runtime.tick(50, 50, reading(source: .ac, registry: 5))
  let snapshot = runtime.snapshot()
  check(snapshot.samples.map(\.sequence) == [1, 2], "evicted snapshot keeps native sequences")
  check(snapshot.samples.map(\.sample.source) == ["battery", "ac"], "AC and battery share one RAM history")
}

private func testReadingProjection() {
  let properties: [String: Any] = [
    "Voltage": 12_000,
    "InstantAmperage": -500,
    "UpdateTime": 1_700_000_123,
    "PowerTelemetryData": ["SystemPowerIn": 81_250],
  ]
  let projected = Reading(properties).liveReading(source: .ac, temperatures: Temperatures(
    battery: [30, 34, .nan, 0, 130],
    cpu: [60, 72, .infinity]))
  check(
    projected.registryTimestamp == 1_700_000_123 && projected.inputPowerWatts == 81.25,
    "reading projection preserves controller timestamp and input power")
  check(
    projected.batteryCurrentMilliamps == -500 && projected.batteryPowerWatts == -6,
    "reading projection preserves signed battery current and flow")
  check(
    projected.temperatures
      == LiveTemperatures(batteryC: 32, batteryMaxC: 34, cpuC: 66, cpuMaxC: 72),
    "reading projection filters temperature channels and computes mean and max")
}

#if LIVE_RUNTIME_IMPLEMENTED
private final class SnapshotFailures: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [String] = []

  func record(_ message: String) {
    lock.lock()
    messages.append(message)
    lock.unlock()
  }

  var first: String? {
    lock.lock()
    defer { lock.unlock() }
    return messages.first
  }
}

private func testRequestAwarePageMaterializesOnlyContinuation() throws {
  let runtime = LiveRuntime(
    buffer: LiveTelemetryBuffer(
      capacity: LiveTelemetryBuffer.defaultCapacity,
      windowNanoseconds: UInt64.max,
      generation: 77)
  ) { _ in [] }
  runtime.start(0)
  for index in 0..<LiveTelemetryBuffer.defaultCapacity {
    runtime.tick(
      continuousNanoseconds: UInt64(index + 1),
      wallTimeUnixMilliseconds: Int64(index + 1),
      reading: reading(registry: UInt64(index + 1)))
  }
  let provider: any InstrumentedRuntimePageProvider = runtime
  var materialized: [UInt64] = []
  let response = try provider.page(
    TelemetryPageRequest(generation: 77, afterSequence: 8_637, limit: 256),
    onMaterialize: { materialized.append($0) })
  check(!response.reset && !response.hasMore, "tail continuation preserves page state")
  check(response.samples.map(\.sequence) == [8_638, 8_639], "tail continuation returns only new samples")
  check(
    materialized == [8_638, 8_639],
    "tail continuation materializes no more than the page or new samples")
}

private func testSynchronizedSnapshots() {
  let runtime = LiveRuntime(
    buffer: LiveTelemetryBuffer(capacity: 200, windowNanoseconds: UInt64.max, generation: 33)
  ) { _ in [] }
  runtime.start(0)
  let failures = SnapshotFailures()
  DispatchQueue.concurrentPerform(iterations: 200) { index in
    if index.isMultiple(of: 2) {
      runtime.tick(
        continuousNanoseconds: UInt64(index + 1),
        wallTimeUnixMilliseconds: Int64(index + 1),
        reading: reading(registry: UInt64(index + 1)))
    } else {
      let sequences = runtime.snapshot().samples.map(\.sequence)
      if let first = sequences.first,
        sequences != Array(first..<(first + UInt64(sequences.count)))
      {
        failures.record("snapshot exposed a torn sequence range")
      }
    }
  }
  if let failure = failures.first { fail(failure) }
  check(
    runtime.snapshot().samples.map(\.sequence) == Array(0..<100),
    "snapshot provider is synchronized with native buffer sequences")
}
#endif

@main
private struct LiveRuntimeTests {
  static func main() throws {
    testStartupAndTick()
    testSleepWakeGapAndNoCatchup()
    testDelayedTickCreatesGapAndResetsCPU()
    testSingleMissedCadenceCreatesGap()
    testSkippedSupplyCreatesGapAndResetsCPU()
    testSupplyFilterAndNativeSequences()
    testReadingProjection()
    #if LIVE_RUNTIME_IMPLEMENTED
    try testRequestAwarePageMaterializesOnlyContinuation()
    testSynchronizedSnapshots()
    #endif
  }
}
