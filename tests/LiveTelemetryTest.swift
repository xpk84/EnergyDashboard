import Foundation

func check(_ value: Bool, _ why: String) {
  if !value {
    print("FAIL: \(why)")
    exit(1)
  }
  print("PASS: \(why)")
}

@main
struct LiveTelemetryTests {
  static func main() {
    check(LiveTelemetryBuffer.defaultCapacity == 8_640, "live telemetry core is linked")

    let window = LiveTelemetryBuffer(capacity: 10, windowNanoseconds: 100)
    window.append(continuousNanoseconds: 0, registryTimestamp: nil, inputPowerWatts: nil)
    window.append(continuousNanoseconds: 1, registryTimestamp: nil, inputPowerWatts: nil)
    window.append(continuousNanoseconds: 101, registryTimestamp: nil, inputPowerWatts: nil)
    check(
      window.samples.map(\.continuousNanoseconds) == [1, 101],
      "24h eviction retains the exact continuous-time boundary")

    let bounded = LiveTelemetryBuffer(capacity: 2, windowNanoseconds: 1_000)
    bounded.append(continuousNanoseconds: 10, registryTimestamp: nil, inputPowerWatts: nil)
    bounded.append(continuousNanoseconds: 11, registryTimestamp: nil, inputPowerWatts: nil)
    bounded.append(continuousNanoseconds: 12, registryTimestamp: nil, inputPowerWatts: nil)
    check(
      bounded.samples.map(\.continuousNanoseconds) == [11, 12],
      "caller controls cadence while the buffer enforces capacity")

    var generations: [UInt64] = [8]
    let restarting = LiveTelemetryBuffer(generation: 7) { generations.removeFirst() }
    restarting.append(continuousNanoseconds: 1, registryTimestamp: nil, inputPowerWatts: nil)
    restarting.restart()
    check(
      restarting.samples.isEmpty && restarting.generation == 8,
      "restart starts empty with a new injected generation")

    let defaultRestart = LiveTelemetryBuffer(generation: 41)
    defaultRestart.restart()
    check(defaultRestart.generation == 42, "restart creates a new default generation")

    let duplicatePower = LiveTelemetryBuffer()
    duplicatePower.append(
      continuousNanoseconds: 1, registryTimestamp: 100, inputPowerWatts: 50)
    duplicatePower.append(
      continuousNanoseconds: 2, registryTimestamp: 100, inputPowerWatts: 51)
    check(
      duplicatePower.samples.map(\.power.state) == [.fresh, .stale]
        && duplicatePower.samples.last?.power.registryTimestamp == 100,
      "duplicate registry timestamp retains the cursor and marks input power stale")
    duplicatePower.append(
      continuousNanoseconds: 3, registryTimestamp: 99, inputPowerWatts: 49)
    check(
      duplicatePower.samples.last?.power.state == .reset
        && duplicatePower.samples.last?.power.registryTimestamp == 99,
      "lower registry timestamp marks a controller reset")

    let temperatures = LiveTelemetryBuffer()
    temperatures.append(
      continuousNanoseconds: 1,
      registryTimestamp: nil,
      inputPowerWatts: nil,
      temperatures: LiveTemperatures(batteryC: nil, cpuC: 72))
    temperatures.append(
      continuousNanoseconds: 2,
      registryTimestamp: nil,
      inputPowerWatts: nil,
      temperatures: LiveTemperatures(batteryC: 31, cpuC: nil))
    check(
      temperatures.samples.map(\.temperatures)
        == [
          LiveTemperatures(batteryC: nil, cpuC: 72),
          LiveTemperatures(batteryC: 31, cpuC: nil),
        ],
      "missing temperature channels remain independent")

    let cursor = LiveTelemetryBuffer()
    cursor.append(
      continuousNanoseconds: 10,
      wallTimeUnixMilliseconds: 1_798_000_000_123,
      source: .ac,
      registryTimestamp: 77,
      inputPowerWatts: 42.5,
      batteryPowerWatts: -0.25,
      batteryCurrentMilliamps: 0,
      gapBeforeNanoseconds: 12,
      temperatures: LiveTemperatures(
        batteryC: 31, batteryMaxC: 32, cpuC: 65, cpuMaxC: 72))
    check(
      cursor.samples.first?.sequence == 0
        && cursor.firstSequence == 0
        && cursor.samples.first?.wallTimeUnixMilliseconds == 1_798_000_000_123
        && cursor.samples.first?.source == .ac
        && cursor.samples.first?.batteryPowerWatts == -0.25
        && cursor.samples.first?.batteryCurrentMilliamps == 0
        && cursor.samples.first?.gapBeforeNanoseconds == 12
        && cursor.samples.first?.temperatures.batteryMaxC == 32
        && cursor.samples.first?.temperatures.cpuMaxC == 72,
      "live cursor carries display time, source, battery flow, gaps, maxima, and sequence")
    cursor.append(
      continuousNanoseconds: 20, registryTimestamp: 78, inputPowerWatts: 43)
    check(
      cursor.samples.map(\.sequence) == [0, 1] && cursor.firstSequence == 0,
      "live cursor sequence is monotonic")
    cursor.restart()
    cursor.append(
      continuousNanoseconds: 30, registryTimestamp: 79, inputPowerWatts: 44)
    check(
      cursor.samples.map(\.sequence) == [0] && cursor.firstSequence == 0,
      "restart resets the cursor sequence with the new generation")

    let candidates = (0..<70).map { index in
      LiveProcess(
        pid: Int32(index),
        startIdentity: 1,
        displayName: "p\(index)",
        cpuPercent: Double(index),
        residentBytes: UInt64(70 - index) * 1_024)
    }
    let selected = LiveProcessSelector.select(candidates)
    let reversed = LiveProcessSelector.select(Array(candidates.reversed()))
    let expectedIDs = Set((0..<30).map(Int32.init) + (40..<70).map(Int32.init))
    check(
      selected.count == 60 && Set(selected.map(\.pid)) == expectedIDs && selected == reversed,
      "process selection is the deterministic union of TOP-30 CPU and TOP-30 RAM")

    let processBuffer = LiveTelemetryBuffer()
    processBuffer.append(
      continuousNanoseconds: 1,
      registryTimestamp: nil,
      inputPowerWatts: nil,
      processes: candidates)
    check(
      processBuffer.samples.first?.processes == selected,
      "buffer stores only the selected process union")

    let reused = LiveProcessSelector.select([
      LiveProcess(
        pid: 42, startIdentity: 1, displayName: "old", cpuPercent: 1, residentBytes: 1),
      LiveProcess(
        pid: 42, startIdentity: 2, displayName: "new", cpuPercent: 2, residentBytes: 2),
    ])
    let processFields = Set(Mirror(reflecting: reused[0]).children.compactMap(\.label))
    check(
      Set(reused.map(\.identity)).count == 2
        && processFields
          == ["pid", "startIdentity", "displayName", "cpuPercent", "residentBytes"],
      "process model distinguishes PID reuse and contains no command, args, or path")

    let full = LiveTelemetryBuffer()
    let fullProcesses = (0..<70).map { (index: Int) -> LiveProcess in
      let bytes: UInt64 = UInt64(70 - index) * 1_024
      let name = "process-\(index)-" + String(repeating: "x", count: 24)
      return LiveProcess(
        pid: Int32(index),
        startIdentity: 1,
        displayName: name,
        cpuPercent: Double(index),
        residentBytes: bytes)
    }
    for tick in 0..<LiveTelemetryBuffer.defaultCapacity {
      full.append(
        continuousNanoseconds: UInt64(tick) * 10_000_000_000,
        registryTimestamp: UInt64(tick),
        inputPowerWatts: 50,
        processes: fullProcesses)
    }
    print("INFO: full live buffer estimated bytes \(full.estimatedMemoryBytes)")
    check(
      full.capacity == 8_640
        && full.windowNanoseconds == 86_400_000_000_000
        && full.samples.count == 8_640
        && full.samples.first?.processes.count == 60
        && full.estimatedMemoryBytes < 32 * 1_024 * 1_024,
      "full 24h process buffer accounts for less than 32 MiB")

    let history = LiveTelemetryBuffer(capacity: 4, windowNanoseconds: UInt64.max)
    func record(_ tick: UInt64, _ name: String, _ start: UInt64) -> LiveProcess {
      let row = LiveProcess(pid: 7, startIdentity: start, displayName: name,
                            cpuPercent: Double(tick).nextUp, residentBytes: UInt64.max - tick)
      history.append(continuousNanoseconds: tick, registryTimestamp: nil,
                     inputPowerWatts: nil, processes: [row])
      return row
    }
    let original = [record(1, "old", 1), record(2, "renamed", 1), record(3, "new", 2)]
    let held = history.page(requestedGeneration: nil, afterSequence: nil, limit: 3)
    for tick in 4...4_200 { _ = record(UInt64(tick), "p\(tick)", UInt64(tick)) }
    history.restart()
    check(held.samples.flatMap(\.processes) == original && history.count == 0,
          "immutable page survives name change, PID reuse, cache turnover and reset")
    check(full.estimatedMemoryBytes < 16 * 1_024 * 1_024,
          "compact full-day recurring process payload stays below 16 MiB including cache")

    let churn = LiveTelemetryBuffer(capacity: 1, windowNanoseconds: UInt64.max)
    func appendUniqueNames(_ tick: Int) {
      let processes = (0..<60).map { index in
        LiveProcess(
          pid: Int32(index),
          startIdentity: UInt64(tick),
          displayName: String(format: "process-%05d-%02d", tick, index),
          cpuPercent: Double(index),
          residentBytes: UInt64(60 - index))
      }
      churn.append(
        continuousNanoseconds: UInt64(tick),
        registryTimestamp: UInt64(tick),
        inputPowerWatts: 50,
        processes: processes)
    }
    for tick in 0..<70 { appendUniqueNames(tick) }
    let memoryAfterPoolTurnover = churn.estimatedMemoryBytes
    for tick in 70..<140 { appendUniqueNames(tick) }
    check(
      churn.samples.count == 1
        && churn.estimatedMemoryBytes == memoryAfterPoolTurnover
        && churn.estimatedMemoryBytes < 32 * 1_024 * 1_024,
      "process-name churn is reclaimed after the bounded intern pool turns over")

    let boundedNames = LiveTelemetryBuffer(capacity: 1, windowNanoseconds: UInt64.max)
    boundedNames.append(
      continuousNanoseconds: 1,
      registryTimestamp: 1,
      inputPowerWatts: 1,
      processes: [
        LiveProcess(
          pid: 77,
          startIdentity: 1,
          displayName: String(repeating: "é", count: 25),
          cpuPercent: 1,
          residentBytes: 1),
        LiveProcess(
          pid: 78,
          startIdentity: 1,
          displayName: "short-name",
          cpuPercent: 2,
          residentBytes: 2),
      ])
    let boundedDisplayNames = boundedNames.samples[0].processes.map(\.displayName)
    check(
      boundedDisplayNames.contains("pid-77")
        && boundedDisplayNames.contains("short-name")
        && boundedDisplayNames.allSatisfy { $0.utf8.count <= 48 },
      "process names above 48 UTF-8 bytes use a bounded fallback")
  }
}