import Foundation

enum Input { case change, tick, sleep, wake, screen, stop }
enum Supply: String { case ac, battery, ups, unknown }
func fmt(_ value: Double?, _ digits: Int = 3) -> String {
  guard let value else { return "" }
  return String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), digits, value)
}
struct Temperatures {
  static let names = ["battery_temp_c", "battery_temp_max_c", "cpu_temp_c", "cpu_temp_max_c"]
  var battery: [Double] = []
  var cpu: [Double] = []
  private func summary(_ channels: [Double]) -> (mean: Double?, maximum: Double?) {
    let valid = channels.filter { $0.isFinite && $0 > 0 && $0 < 130 }
    guard let maximum = valid.max() else { return (nil, nil) }
    return (valid.reduce(0, +) / Double(valid.count), maximum)
  }
  var fields: [String] {
    [battery, cpu].flatMap { channels in
      let values = summary(channels)
      return [fmt(values.mean), fmt(values.maximum)]
    }
  }
  var live: LiveTemperatures {
    let battery = summary(battery)
    let cpu = summary(cpu)
    return LiveTemperatures(
      batteryC: battery.mean,
      batteryMaxC: battery.maximum,
      cpuC: cpu.mean,
      cpuMaxC: cpu.maximum)
  }
}
struct Reading {
  static let columns = [
    "macos_pct", "raw_pct", "delta_pp", "remaining_mah", "raw_max_mah", "design_mah", "voltage_v",
    "current_ma", "instant_ma", "power_w", "temperature_c", "external", "charging", "cycles",
    "registry_unix",
  ]
  static let extra = ["input_w", "adapter_w", "eta_min", "full"]
  let details: [String]
  let inward: Bool
  let active: Bool
  let full: Bool
  let known: Bool
  let registry: Double?
  let registryTimestamp: UInt64?
  let fields: [String]
  let watts: Double?
  let inputWatts: Double?
  let batteryPowerWatts: Double?
  let batteryCurrentMilliamps: Double?
  init(_ p: [String: Any]) {
    let nested = p["BatteryData"] as? [String: Any] ?? [:]
    func num(_ k: String) -> Double? {
      ((p[k] ?? nested[k]) as? NSNumber).map { Double($0.int64Value) }
    }
    let ui = num("CurrentCapacity")
    let rem = num("AppleRawCurrentCapacity") ?? num("RemainingCapacity")
    let cap = num("AppleRawMaxCapacity")
    var raw: Double?
    if let rem, let cap, cap > 0 { raw = 100 * rem / cap }
    let delta = ui.flatMap { u in raw.map { u - $0 } }
    let v = num("Voltage").map { $0 / 1000 }
    let avg = num("Amperage")
    let instant = num("InstantAmperage")
    let current = instant ?? avg
    batteryCurrentMilliamps = current
    if let v, v > 0, let current {
      watts = -current * v / 1000
      batteryPowerWatts = current * v / 1000
    } else {
      watts = nil
      batteryPowerWatts = nil
    }
    let temp = num("Temperature").flatMap { (100...9000).contains($0) ? $0 / 100 : nil }
    func nestedNumber(_ section: String, _ key: String) -> Double? {
      ((p[section] as? [String: Any])?[key] as? NSNumber)?.doubleValue
    }
    let input = nestedNumber("PowerTelemetryData", "SystemPowerIn").flatMap {
      (0...500000).contains($0) ? $0 / 1000 : nil
    }
    inputWatts = input
    let adapter = nestedNumber("AdapterDetails", "Watts").flatMap {
      (1...500).contains($0) ? $0 : nil
    }
    let eta = num("AvgTimeToFull").flatMap { (0..<65535).contains($0) ? $0 : nil }
    registry = num("UpdateTime")
    registryTimestamp = registry.flatMap {
      $0 >= 0 && $0 <= Double(Int64.max) ? UInt64($0) : nil
    }
    let flag = num("IsCharging") ?? nestedNumber("ChargerData", "IsCharging")
    known = flag != nil && num("ExternalConnected") == 1
    inward = (instant ?? avg ?? 0) > 0
    active = known && flag == 1
    full = known && !active && num("FullyCharged") == 1
    details = [fmt(input), fmt(adapter, 0), fmt(eta, 0), fmt(num("FullyCharged"), 0)]
    fields = [
      fmt(ui, 0), fmt(raw), fmt(delta), fmt(rem, 0), fmt(cap, 0), fmt(num("DesignCapacity"), 0),
      fmt(v), fmt(avg, 0), fmt(instant, 0), fmt(watts), fmt(temp, 2),
      fmt(num("ExternalConnected"), 0), fmt(num("IsCharging"), 0), fmt(num("CycleCount"), 0),
      fmt(num("UpdateTime"), 0),
    ]
  }
  func liveReading(source: LiveSupply, temperatures: Temperatures) -> LiveRuntimeReading {
    LiveRuntimeReading(
      source: source,
      registryTimestamp: registryTimestamp,
      inputPowerWatts: inputWatts,
      batteryPowerWatts: batteryPowerWatts,
      batteryCurrentMilliamps: batteryCurrentMilliamps,
      temperatures: temperatures.live)
  }
}
struct Energy {
  var wh = 0.0, covered = 0.0
  var previous: (Date, Double)?
  mutating func record(_ date: Date, _ power: Double?) {
    guard let power else {
      previous = nil
      return
    }
    if let (prior, w) = previous {
      let dt = date.timeIntervalSince(prior)
      if dt > 0 && dt <= 90 {
        wh += (max(0, w) + max(0, power)) * dt / 7200
        covered += dt
      }
    }
    previous = (date, power)
  }
}
final class Monitor {
  private var energy = Energy()
  let directory: URL
  private let sensors: () -> Temperatures
  init(_ dir: URL, sensors: @escaping () -> Temperatures = { Temperatures() }) {
    directory = dir
    self.sensors = sensors
  }
  private var file: FileHandle?
  private var charging = false
  private var paused = false
  private var lastRegistry: Double?
  private(set) var retryNeeded = false
  private var sleeping = false
  var measuring: Bool { file != nil && !sleeping && !paused }
  private let stamp: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private func start(_ date: Date) throws {
    let prefix = stamp.string(from: date).replacingOccurrences(of: ":", with: "-")
    let path = directory.appendingPathComponent(prefix + "_" + UUID().uuidString.prefix(8) + ".csv")
      .path
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw POSIXError(.EBUSY) }
    file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    energy = Energy()
    try write(
      ["timestamp_utc", "event", "source", "display"] + Reading.columns + [
        "energy_wh", "covered_s",
      ] + (charging ? Reading.extra : []) + Temperatures.names)
  }
  private func write(_ cells: [String]) throws {
    guard let file else { throw POSIXError(.EBADF) }
    try file.write(contentsOf: Data((cells.joined(separator: ",") + "\n").utf8))
  }
  func update(
    _ input: Input, _ source: Supply, at date: Date, screen: String, read: () -> [String: Any]
  ) throws {
    retryNeeded = false
    if input == .stop {
      if file != nil { try finish("stop", source, date, screen) }
      return
    }
    if input == .wake {
      sleeping = false
      energy.previous = nil
      if file != nil && (charging || source != .battery) {
        try emit("wake", source, date, screen, nil)
      }
    }
    if sleeping { return }
    if input == .sleep {
      sleeping = true
      if file != nil {
        let point = !charging && source == .battery ? Reading(read()) : nil
        try emit("sleep", source, date, screen, point)
        energy.previous = nil
      }
      return
    }
    if source == .unknown {
      energy.previous = nil
      return
    }
    if file != nil && source != (charging ? .ac : .battery) {
      try finish(source.rawValue, source, date, screen)
    }
    if source == .battery {
      if file == nil {
        try start(date)
        try emit("start", source, date, screen, Reading(read()))
      } else if input != .change {
        let event = input == .wake ? "wake" : input == .screen ? "screen" : "sample"
        try emit(event, source, date, screen, Reading(read()))
      }
      return
    }
    guard source == .ac else { return }
    let point = Reading(read())
    if !point.known {
      energy.previous = nil
      retryNeeded = true
      return
    }
    if !point.active && !(charging && !paused && point.inward) {
      guard charging else { return }
      if point.full {
        try finish("full", source, date, screen, point)
      } else if !paused {
        paused = true
        try emit("pause", source, date, screen, nil)
      }
      return
    }
    if !charging {
      charging = true
      try start(date)
      try emit("charge", source, date, screen, point)
    } else if paused {
      paused = false
      try emit("resume", source, date, screen, point)
    } else if input == .tick || input == .wake || input == .screen {
      if input == .screen, let stamp = point.registry, stamp == lastRegistry {
        return
      }
      try emit(input == .screen ? "screen" : "sample", source, date, screen, point)
    }
  }
  private func finish(
    _ event: String, _ source: Supply, _ date: Date, _ screen: String, _ point: Reading? = nil
  ) throws {
    try emit(event, source, date, screen, point)
    try file?.close()
    file = nil
    charging = false
    paused = false
    lastRegistry = nil
  }
  private func emit(
    _ event: String, _ source: Supply, _ date: Date, _ screen: String, _ point: Reading?
  ) throws {
    if charging {
      let duplicate = point?.registry != nil && point?.registry == lastRegistry
      lastRegistry = point?.registry ?? lastRegistry
      let power = point?.watts.flatMap { $0 <= 0 ? -$0 : nil }
      energy.record(date, duplicate || event == "full" ? nil : power)
    } else {
      energy.record(date, point?.watts)
    }
    let temps = point == nil ? Temperatures() : sensors()
    let values = point?.fields ?? Array(repeating: "", count: Reading.columns.count)
    try write(
      [stamp.string(from: date), event, source.rawValue, screen] + values + [
        fmt(energy.wh, 6), fmt(energy.covered, 1),
      ] + (charging ? (point?.details ?? Array(repeating: "", count: Reading.extra.count)) : [])
        + temps.fields)
  }
}
