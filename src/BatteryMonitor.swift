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
#if TESTING
  static var beforeSessionPublish: ((URL) throws -> Void)?
  static var afterSessionStage: ((URL) throws -> Void)?
  static var afterSessionCommit: ((URL) throws -> Void)?
#endif
  private static let minimumSessionNanoseconds: UInt64 = 60_000_000_000
  private static let maximumBufferedBytes = 1_048_576
  private var energy = Energy()
  let directory: URL
  private let sensors: () -> Temperatures
  init(_ dir: URL, sensors: @escaping () -> Temperatures = { Temperatures() }) {
    directory = dir
    self.sensors = sensors
  }
  private var file: FileHandle?
  private var pendingURL: URL?
  private var buffered = Data()
  private var startedAt: Date?
  private var startedContinuous: UInt64?
  private var charging = false
  private var paused = false
  private var lastRegistry: Double?
  private(set) var retryNeeded = false
  private var sleeping = false
  private var active: Bool { startedAt != nil }
  var measuring: Bool { active && !sleeping && !paused }
  var publicationDueContinuous: UInt64? {
    guard file == nil, let start = startedContinuous else { return nil }
    let (due, overflow) = start.addingReportingOverflow(Self.minimumSessionNanoseconds)
    return overflow ? UInt64.max : due
  }
  private let stamp: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  static func reconcileOpenSessions(_ directory: URL, at date: Date = Date()) throws {
    let pattern = try NSRegularExpression(
      pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}\.[0-9]{3}Z_[0-9A-F]{8}\.csv\z"#)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
    where name.hasPrefix(".committed-session-") {
      let publicName = String(name.dropFirst(".committed-session-".count))
      guard pattern.firstMatch(in: publicName, range: NSRange(publicName.startIndex..., in: publicName)) != nil else {
        continue
      }
      let stage = directory.appendingPathComponent(name)
      let target = directory.appendingPathComponent(publicName)
      guard renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 else { continue }
      try synchronizeDirectory(directory)
    }
    for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
      guard pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { continue }
      let url = directory.appendingPathComponent(name)
      var fd = open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
      if fd < 0, errno == EACCES {
        fd = open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { continue }
        var stagedInfo = stat()
        var stagedName = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &stagedInfo) == 0,
          lstat(url.path, &stagedName) == 0, stagedInfo.st_dev == stagedName.st_dev,
          stagedInfo.st_ino == stagedName.st_ino, stagedInfo.st_mode & S_IFMT == S_IFREG,
          stagedInfo.st_uid == getuid(), stagedInfo.st_nlink == 1,
          stagedInfo.st_size > 0, stagedInfo.st_size <= 16_777_216,
          fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { close(fd); continue }
        close(fd)
        fd = open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { continue }
        var reopened = stat()
        guard fstat(fd, &reopened) == 0, reopened.st_dev == stagedInfo.st_dev,
          reopened.st_ino == stagedInfo.st_ino else { close(fd); continue }
      }
      guard fd >= 0 else { continue }
      defer { close(fd) }
      var opened = stat()
      guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &opened) == 0,
        opened.st_mode & S_IFMT == S_IFREG, opened.st_uid == getuid(), opened.st_nlink == 1,
        opened.st_size > 0, opened.st_size <= 16_777_216 else { continue }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
      try handle.seek(toOffset: 0)
      guard let data = try handle.read(upToCount: Int(opened.st_size)), data.count == opened.st_size,
        data.last == 10, let text = String(data: data, encoding: .utf8) else { continue }
      let rows = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
      guard rows.count >= 2 else { continue }
      let header = rows[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
      let first = rows[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
      let last = rows.last!.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
      guard header.count == first.count, header.count == last.count, header.count >= 4,
        ["start", "charge"].contains(first[1]),
        !["ac", "battery", "full", "stop", "ups"].contains(last[1]) else { continue }
      var named = stat()
      guard lstat(url.path, &named) == 0, named.st_dev == opened.st_dev,
        named.st_ino == opened.st_ino else { continue }
      guard let firstTime = formatter.date(from: first[0]), let lastTime = formatter.date(from: last[0]) else { continue }
      let terminalTime = min(firstTime.addingTimeInterval(45 * 86_400), max(date, firstTime, lastTime))
      var terminal = Array(repeating: "", count: header.count)
      terminal[0] = formatter.string(from: terminalTime)
      terminal[1] = "stop"
      terminal[2] = first[2]
      terminal[3] = "unknown"
      try handle.seekToEnd()
      try handle.write(contentsOf: Data((terminal.joined(separator: ",") + "\n").utf8))
      try handle.synchronize()
    }
    try synchronizeDirectory(directory)
  }
  private func start(
    _ date: Date, continuous: UInt64, source: Supply, screen: String, point: Reading
  ) throws {
    let prefix = stamp.string(from: date).replacingOccurrences(of: ":", with: "-")
    pendingURL = directory.appendingPathComponent(prefix + "_" + UUID().uuidString.prefix(8) + ".csv")
    buffered.removeAll(keepingCapacity: true)
    startedAt = date
    startedContinuous = continuous
    energy = Energy()
    try write(
      ["timestamp_utc", "event", "source", "display"] + Reading.columns + [
        "energy_wh", "covered_s",
      ] + (charging ? Reading.extra : []) + Temperatures.names)
    try emit(charging ? "charge" : "start", source, date, continuous, screen, point)
  }
  private func write(_ cells: [String]) throws {
    let row = Data((cells.joined(separator: ",") + "\n").utf8)
    if let file {
      try file.write(contentsOf: row)
    } else {
      guard active, row.count <= Self.maximumBufferedBytes,
        buffered.count <= Self.maximumBufferedBytes - row.count else {
        throw POSIXError(.ENOBUFS)
      }
      buffered.append(row)
    }
  }
  private func publishIfDue(_ continuous: UInt64) throws {
    guard file == nil, let start = startedContinuous, continuous >= start,
      continuous - start >= Self.minimumSessionNanoseconds, let url = pendingURL else { return }
#if TESTING
    try Self.beforeSessionPublish?(url)
#endif
    let incomplete = directory.appendingPathComponent(".incomplete-session-" + url.lastPathComponent)
    let committed = directory.appendingPathComponent(".committed-session-" + url.lastPathComponent)
    let fd = open(incomplete.path, O_RDWR | O_APPEND | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var bytesWritten = 0
    while bytesWritten < buffered.count {
      let result = buffered.withUnsafeBytes { bytes in
        Darwin.write(fd, bytes.baseAddress!.advanced(by: bytesWritten), bytes.count - bytesWritten)
      }
      guard result > 0 else { close(fd); throw POSIXError(.EIO) }
      bytesWritten += result
    }
#if TESTING
    let injected = Self.afterSessionStage
#else
    let injected: ((URL) throws -> Void)? = nil
#endif
    guard bytesWritten == buffered.count, fsync(fd) == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }
    if let injected { do { try injected(incomplete) } catch { close(fd); throw error } }
    guard renamex_np(incomplete.path, committed.path, UInt32(RENAME_EXCL)) == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }
#if TESTING
    do { try Self.afterSessionCommit?(committed) } catch { close(fd); throw error }
#endif
    do { try Self.synchronizeDirectory(directory) } catch { close(fd); throw error }
    guard renamex_np(committed.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }
    do { try Self.synchronizeDirectory(directory) } catch { close(fd); throw error }
    file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    buffered.removeAll(keepingCapacity: true)
  }
  func update(
    _ input: Input, _ source: Supply, at date: Date, continuousNanoseconds: UInt64? = nil,
    screen: String, read: () -> [String: Any]
  ) throws {
    let continuous = continuousNanoseconds ?? UInt64(max(0, date.timeIntervalSince1970) * 1_000_000_000)
    retryNeeded = false
    if input == .stop {
      if active { try finish("stop", source, date, continuous, screen) }
      return
    }
    if input == .wake {
      sleeping = false
      energy.previous = nil
      if active && (charging || source != .battery) {
        try emit("wake", source, date, continuous, screen, nil)
      }
    }
    if sleeping { return }
    if input == .sleep {
      sleeping = true
      if active {
        let point = !charging && source == .battery ? Reading(read()) : nil
        try emit("sleep", source, date, continuous, screen, point)
        energy.previous = nil
      }
      return
    }
    if source == .unknown {
      energy.previous = nil
      return
    }
    if active && source != (charging ? .ac : .battery) {
      try finish(source.rawValue, source, date, continuous, screen)
    }
    if source == .battery {
      if !active {
        try start(date, continuous: continuous, source: source, screen: screen, point: Reading(read()))
      } else if input != .change {
        let event = input == .wake ? "wake" : input == .screen ? "screen" : "sample"
        try emit(event, source, date, continuous, screen, Reading(read()))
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
        try finish("full", source, date, continuous, screen, point)
      } else if !paused {
        paused = true
        try emit("pause", source, date, continuous, screen, nil)
      }
      return
    }
    if !charging {
      charging = true
      try start(date, continuous: continuous, source: source, screen: screen, point: point)
    } else if paused {
      paused = false
      try emit("resume", source, date, continuous, screen, point)
    } else if input == .tick || input == .wake || input == .screen {
      if input == .screen, let stamp = point.registry, stamp == lastRegistry {
        return
      }
      try emit(input == .screen ? "screen" : "sample", source, date, continuous, screen, point)
    }
  }
  func publish(at continuous: UInt64) throws {
    try publishIfDue(continuous)
  }
  private func finish(
    _ event: String, _ source: Supply, _ date: Date, _ continuous: UInt64, _ screen: String,
    _ point: Reading? = nil
  ) throws {
    try emit(event, source, date, continuous, screen, point)
    try file?.synchronize()
    try file?.close()
    file = nil
    pendingURL = nil
    buffered.removeAll(keepingCapacity: true)
    startedAt = nil
    startedContinuous = nil
    charging = false
    paused = false
    lastRegistry = nil
  }
  private static func synchronizeDirectory(_ directory: URL) throws {
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
  }
  private func emit(
    _ event: String, _ source: Supply, _ date: Date, _ continuous: UInt64, _ screen: String,
    _ point: Reading?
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
    try publishIfDue(continuous)
  }
}