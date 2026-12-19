import Foundation

enum LiveFixture {
  private static let names = (0..<60).map { index in
    index == 0 ? "WindowServer" : index == 1 ? "kernel_task" : "Процесс \(index)"
  }

  static func batch(start: Int, count: Int) -> LiveFeedBatch {
    let lower = max(0, start)
    let amount = max(0, count)
    let baseMilliseconds: Int64 = 1_800_000_000_000
    let samples = (0..<amount).map { offset -> TelemetryWireSequencedSample in
      let index = lower + offset
      let sequence = UInt64(index + 1)
      let phase = Double(index) * 0.017
      let processes = names.enumerated().map { processIndex, name in
        TelemetryWireProcess(
          pid: Int32(200 + processIndex),
          startIdentity: UInt64(processIndex + 1),
          displayName: name,
          cpuPercent: max(0, 30 + 24 * sin(phase + Double(processIndex) * 0.31)),
          residentBytes: UInt64(48 + processIndex * 17) * 1_048_576)
      }
      let state: TelemetryWirePowerState = index > 0 && index % 997 == 0 ? .reset : .fresh
      let sample = TelemetryWireSample(
        wallTimeUnixMilliseconds: baseMilliseconds + Int64(index) * 10_000,
        continuousNanoseconds: UInt64(index) * 10_000_000_000,
        source: "synthetic-24h",
        power: TelemetryWirePower(
          registryTimestamp: sequence,
          watts: 58 + 19 * sin(phase * 0.7),
          state: state),
        batteryPowerWatts: -14 + 8 * sin(phase),
        batteryCurrentMilliamps: nil,
        gapBeforeNanoseconds: index > 0 && index % 1_543 == 0 ? 20_000_000_000 : 0,
        temperatures: TelemetryWireTemperatures(
          batteryC: 31 + 3 * sin(phase * 0.4),
          batteryMaxC: 36,
          cpuC: 54 + 16 * sin(phase * 1.3),
          cpuMaxC: 92),
        processes: processes)
      return TelemetryWireSequencedSample(sequence: sequence, sample: sample)
    }
    return LiveFeedBatch(generation: 77, reset: lower == 0, samples: samples)
  }
}
