import AppKit
import Darwin
import Foundation
import IOKit.ps

func temperatures() -> Temperatures {
  var battery = [Double](repeating: 0, count: 32)
  var cpu = [Double](repeating: 0, count: 18)
  let nb = battery.withUnsafeMutableBufferPointer { readBatteryChannels($0.baseAddress, $0.count) }
  let nc = cpu.withUnsafeMutableBufferPointer { readCPUChannels($0.baseAddress, $0.count) }
  return Temperatures(battery: Array(battery.prefix(nb)), cpu: Array(cpu.prefix(nc)))
}
func sourceNow() -> Supply {
  guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
    let kind = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue()
  else { return .unknown }
  switch kind as String {
  case "AC Power": return .ac
  case "Battery Power": return .battery
  case "UPS Power": return .ups
  default: return .unknown
  }
}
func properties() -> [String: Any] {
  let service = IOServiceGetMatchingService(
    kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
  guard service != 0 else { return [:] }
  defer { IOObjectRelease(service) }
  var result: Unmanaged<CFMutableDictionary>?
  guard IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0) == KERN_SUCCESS
  else { return [:] }
  return result?.takeRetainedValue() as? [String: Any] ?? [:]
}
func displayNow() -> String {
  var ids = [CGDirectDisplayID](repeating: 0, count: 16)
  var n: UInt32 = 0
  guard CGGetOnlineDisplayList(16, &ids, &n) == .success, n > 0 else { return "unknown" }
  return ids.prefix(Int(n)).contains { CGDisplayIsAsleep($0) == 0 } ? "on" : "off"
}
func liveSupply(_ supply: Supply) -> LiveSupply {
  switch supply {
  case .ac: return .ac
  case .battery: return .battery
  case .ups: return .ups
  case .unknown: return .unknown
  }
}
private let continuousTimebase: mach_timebase_info_data_t = {
  var info = mach_timebase_info_data_t()
  mach_timebase_info(&info)
  return info
}()
func continuousNanosecondsNow() -> UInt64 {
  let ticks = mach_continuous_time()
  let denominator = UInt64(continuousTimebase.denom)
  let numerator = UInt64(continuousTimebase.numer)
  return (ticks / denominator) * numerator + (ticks % denominator) * numerator / denominator
}
if CommandLine.arguments == [CommandLine.arguments[0], "--probe"] {
  let reading = Reading(properties())
  print(
    (["source", "display"] + Reading.columns + Reading.extra + Temperatures.names).joined(
      separator: ","))
  print(
    ([sourceNow().rawValue, displayNow()] + reading.fields + reading.details + temperatures().fields)
      .joined(separator: ",")
  )
  exit(0)
}

func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
var args = CommandLine.arguments
#if DISTRIBUTION
if args.count == 2 && args[1] == "--service" {
  do { try Storage.prepare() } catch { note("Storage unavailable or legacy service detected"); exit(0) }
  args = [args[0], "--watch", Storage.directory.path]
}
#endif
guard args.count == 3, args[1] == "--watch" else {
  note("Use --probe or --watch DIRECTORY")
  exit(64)
}
umask(0o077)
let directory = URL(fileURLWithPath: args[2], isDirectory: true)
let lockFD = open(
  directory.appendingPathComponent(".monitor.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
  0o600)
guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
  note("Directory unavailable or already monitored")
  exit(73)
}
let monitor = Monitor(directory, sensors: temperatures)
// No launchctl restart on policy change: preserve the RAM generation and open CSV.
var appliedPolicy: UUID?
var nextSweep = Date.distantPast
@Sendable func maintainHistory() {
  do {
    let current = try HistoryRetention.policy(directory)
    guard current?.id != appliedPolicy || Date() >= nextSweep else { return }
    try HistoryRetention.locked(directory) {
      guard try HistoryRetention.policy(directory) == current else { return }
      let changed = current?.id != appliedPolicy
      let days = current?.days ?? 30
      let eligible = try HistoryRetention.preview(directory: directory, days: days)
      let selected: HistoryRetentionResult
      if changed, let current {
        let approved = Set(current.approved.items.map(\.name))
        selected = HistoryRetentionResult(items: eligible.items.filter { approved.contains($0.name) && current.approved.items.contains($0) })
      } else {
        selected = eligible
      }
      let removed = try HistoryRetention.cleanup(directory: directory, approved: selected)
      if removed.count > 0 { note("retention removed=\(removed.count) bytes=\(removed.bytes)") }
      appliedPolicy = current?.id
      nextSweep = Date().addingTimeInterval(86400)
    }
  } catch { note("History maintenance deferred: \(error.localizedDescription)") }
}
maintainHistory()
var timer: DispatchSourceTimer?
let liveSampler = ProcessSampler.live()
let liveBuffer = LiveTelemetryBuffer(generation: UInt64.random(in: .min ... .max))
let liveRuntime = LiveRuntime(buffer: liveBuffer, processSample: liveSampler.sample)
let liveSocket = LiveTelemetrySocketServer(
  socketPath: directory.appendingPathComponent(".energy-live.sock").path,
  pageProvider: liveRuntime.page)
var liveTimer: DispatchSourceTimer?
var retry: DispatchWorkItem?
var attempts = 0
var seen = Supply.unknown
@Sendable func stopLiveTimer() {
  liveTimer?.cancel()
  liveTimer = nil
}
@Sendable func sampleLiveTelemetry() {
  autoreleasepool {
    maintainHistory()
    let source = sourceNow()
    let point = Reading(properties())
    liveRuntime.tick(
      continuousNanoseconds: continuousNanosecondsNow(),
      wallTimeUnixMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000),
      reading: point.liveReading(source: liveSupply(source), temperatures: temperatures()))
  }
}
@Sendable func startLiveTimer() {
  guard liveTimer == nil else { return }
  let cadence = DispatchTimeInterval.nanoseconds(Int(LiveRuntime.cadenceNanoseconds))
  let source = DispatchSource.makeTimerSource(queue: .main)
  source.schedule(deadline: .now() + cadence, repeating: cadence, leeway: .milliseconds(500))
  source.setEventHandler(handler: sampleLiveTelemetry)
  liveTimer = source
  source.resume()
}
func handle(_ input: Input) {
  autoreleasepool {
    let source = sourceNow()
    let continuous = continuousNanosecondsNow()
    if input == .sleep {
      liveRuntime.sleep(continuous)
      stopLiveTimer()
    } else if input == .wake {
      liveRuntime.wake(continuous)
      startLiveTimer()
    }
    if input == .change && source == seen && source == .battery { return }
    let wasRunning = timer != nil
    let display = input == .sleep ? "off" : displayNow()
    do {
      try monitor.update(input, source, at: Date(), screen: display, read: properties)
    } catch {
      note("CSV error: \(error)")
      exit(74)
    }
    if (source == .unknown || monitor.retryNeeded) && input != .stop && input != .sleep {
      if retry == nil && attempts < 3 {
        attempts += 1
        let item = DispatchWorkItem {
          retry = nil
          handle(.change)
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
      }
    } else {
      retry?.cancel()
      retry = nil
      attempts = 0
    }
    if !monitor.measuring {
      timer?.cancel()
      timer = nil
    } else if timer == nil {
      let t = DispatchSource.makeTimerSource(queue: .main)
      t.schedule(deadline: .now() + 60, repeating: 60, leeway: .milliseconds(500))
      t.setEventHandler { handle(.tick) }
      timer = t
      t.resume()
    }
    if wasRunning != (timer != nil) || source != seen || input == .sleep || input == .wake
      || input == .stop
    {
      note("\(Date()) \(input) source=\(source.rawValue) timer=\(timer == nil ? "off" : "on")")
    }
    seen = source
  }
}
let center = NSWorkspace.shared.notificationCenter
let observations: [(Notification.Name, Input)] = [
  (NSWorkspace.willSleepNotification, .sleep), (NSWorkspace.didWakeNotification, .wake),
  (NSWorkspace.screensDidSleepNotification, .screen),
  (NSWorkspace.screensDidWakeNotification, .screen),
]
let tokens = observations.map { name, input in
  center.addObserver(forName: name, object: nil, queue: .main) { _ in handle(input) }
}
guard
  let listener = IOPSNotificationCreateRunLoopSource({ _ in handle(.change) }, nil)?
    .takeRetainedValue()
else {
  note("Cannot subscribe to IOKit")
  exit(69)
}
CFRunLoopAddSource(CFRunLoopGetMain(), listener, .commonModes)
signal(SIGTERM, SIG_IGN)
let quit = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
quit.setEventHandler {
  handle(.stop)
  stopLiveTimer()
  liveSocket.stop()
  exit(0)
}
quit.resume()
liveRuntime.start(continuousNanosecondsNow())
do {
  try liveSocket.start()
} catch {
  note("Live socket error: \(error)")
  exit(69)
}
handle(.change)
startLiveTimer()
note("\(Date()) ready source=\(seen.rawValue) timer=\(timer == nil ? "off" : "on")")
CFRunLoopRun()
