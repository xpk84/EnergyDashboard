import AppKit
import Darwin
import Foundation
import IOKit.ps
import ServiceManagement

#if TRAY_TESTING
L10n.configure(
  defaults: UserDefaults(),
  resourcesURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("localization", isDirectory: true))
#elseif DISTRIBUTION
L10n.configure(defaults: UserDefaults(suiteName: Startup.identifier) ?? .standard)
#else
L10n.configure(defaults: .standard)
#endif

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
#if TRAY_TESTING
if CommandLine.arguments == [CommandLine.arguments[0], "--tray-test"] {
  runTrayTests()
  exit(0)
}
#endif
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

let dashboardBundleIdentifier = "ru.devxops.energy-dashboard.viewer"
let openSettingsNotification = Notification.Name("ru.devxops.energy-dashboard.openSettings")

func containingApplicationURL(for executableURL: URL) -> URL? {
  var candidate = executableURL.standardizedFileURL
  while candidate.path != "/" {
    if candidate.pathExtension == "app" { return candidate }
    candidate.deleteLastPathComponent()
  }
  return nil
}

struct DashboardActions {
  let applicationURL: URL
  let dashboardIsRunning: () -> Bool
  let openApplication: (URL, [String]) -> Void
  let notifySettings: () -> Void

  var notifyDashboard: () -> Void = {}
  var notifyLogin: () -> Void = {}

  func openDashboard(atLogin: Bool = false) {
    if dashboardIsRunning() {
      if atLogin { notifyLogin() } else { notifyDashboard() }
    } else { openApplication(applicationURL, atLogin ? ["--login-viewer"] : []) }
  }

  func openSettings() {
    if dashboardIsRunning() { notifySettings() } else { openApplication(applicationURL, ["--settings"]) }
  }

  static func live(applicationURL: URL) -> DashboardActions {
    let applicationURL = applicationURL.appendingPathComponent("Contents/Helpers/Dashboard.app", isDirectory: true)
    let expectedExecutable = applicationURL.appendingPathComponent("Contents/MacOS/EnergyDashboard")
      .resolvingSymlinksInPath()
    var launching = false
    var pendingSettings = false
    func notify(_ name: Notification.Name) {
      DistributedNotificationCenter.default().postNotificationName(
        name, object: nil, userInfo: nil, deliverImmediately: true)
    }
    return DashboardActions(
      applicationURL: applicationURL,
      dashboardIsRunning: {
        !launching && NSRunningApplication.runningApplications(withBundleIdentifier: dashboardBundleIdentifier)
          .contains { application in
            guard !application.isTerminated, let executable = application.executableURL else {
              return false
            }
            return executable.resolvingSymlinksInPath() == expectedExecutable
          }
      },
      openApplication: { url, arguments in
        if launching {
          pendingSettings = pendingSettings || arguments.contains("--settings")
          return
        }
        launching = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        configuration.arguments = arguments
        configuration.activates = !arguments.contains("--login-viewer")
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { viewer, error in
          DispatchQueue.main.async {
            launching = false
            defer { pendingSettings = false }
            if let error { note("Dashboard open error: \(error.localizedDescription)") }
            if pendingSettings && viewer?.executableURL?.resolvingSymlinksInPath() == expectedExecutable {
              notify(openSettingsNotification)
            }
          }
        }
      },
      notifySettings: { notify(openSettingsNotification) },
      notifyDashboard: { notify(Notification.Name("ru.devxops.energy-dashboard.openDashboard")) },
      notifyLogin: { notify(Notification.Name("ru.devxops.energy-dashboard.loginViewer")) })
  }
}

#if DISTRIBUTION
// No collector consent: route the request to the viewer and leave no agent behind.
final class ViewerLauncher: NSObject, NSApplicationDelegate {
  let startup: Startup
  init(_ startup: Startup) { self.startup = startup }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let login = isLoginLaunch()
    guard startup.showViewer(atLogin: login, status: SMAppService.mainApp.status) else { exit(0) }
    let actions = DashboardActions.live(applicationURL: Bundle.main.bundleURL)
    if actions.dashboardIsRunning() { actions.openDashboard(atLogin: login); exit(0) }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = !login
    configuration.arguments = login ? ["--login-viewer"] : []
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Dashboard.app")
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
      if let error { note(error.localizedDescription) }
      exit(error == nil ? 0 : 69)
    }
  }
}
func isLoginLaunch() -> Bool {
  let event = NSAppleEventManager.shared().currentAppleEvent
  return event?.eventID == kAEOpenApplication
    && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
}
#endif

final class AgentTray: NSObject, NSApplicationDelegate {
  #if DISTRIBUTION && !TRAY_TESTING
  func applicationDidFinishLaunching(_ notification: Notification) {
    let login = isLoginLaunch()
    if !argsAtLaunch.contains("--background"),
      initialStartup.showViewer(atLogin: login, status: SMAppService.mainApp.status)
    { actions.openDashboard(atLogin: login) }
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(recheck),
      name: Startup.changed, object: nil, suspensionBehavior: .deliverImmediately)
    recheck()
  }
  @objc func recheck() {
    guard let policy = try? Startup.read(Storage.directory), policy.collect(SMAppService.mainApp.status)
    else { NSApp.terminate(nil); return }
  }
  func applicationWillTerminate(_ notification: Notification) { shutdownCollector() }
  #endif
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    actions.openDashboard()
    return false
  }
  let statusItem: NSStatusItem
  let menu = NSMenu()
  private let actions: DashboardActions
  private let chargeItem = NSMenuItem()
  private let powerItem = NSMenuItem()
  private let cpuItem = NSMenuItem()
  private var latestReading: Reading?
  private var latestTemperatures = Temperatures()
  private var latestSource = Supply.unknown

  init(actions: DashboardActions) {
    self.actions = actions
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    super.init()
    for item in [chargeItem, powerItem, cpuItem] {
      item.isEnabled = false
    }
    rebuildLocalizedUI()
    NotificationCenter.default.addObserver(
      self, selector: #selector(localizationChanged), name: Localization.changed, object: nil)
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(localizationChanged), name: Localization.changed, object: nil,
      suspensionBehavior: .deliverImmediately)
  }

  deinit {
    NotificationCenter.default.removeObserver(self, name: Localization.changed, object: nil)
    DistributedNotificationCenter.default().removeObserver(
      self, name: Localization.changed, object: nil)
  }

  private func rebuildLocalizedUI() {
    let accessibility = L10n.text("tray.accessibilityDescription")
    let image = NSImage(
      systemSymbolName: "bolt.circle", accessibilityDescription: accessibility)
    image?.isTemplate = true
    statusItem.button?.image = image
    statusItem.button?.title = image == nil ? "⚡︎" : ""
    statusItem.button?.toolTip = L10n.text("tray.tooltip")
    statusItem.button?.setAccessibilityLabel(accessibility)

    let titles: [String]
    if let latestReading {
      titles = Self.readingTitles(
        reading: latestReading, temperatures: latestTemperatures, source: latestSource)
    } else {
      let unavailable = L10n.text("common.unavailable") as NSString
      titles = [
        L10n.format("tray.charge", unavailable),
        L10n.format("tray.power", unavailable),
        L10n.format("tray.cpu", unavailable),
      ]
    }
    chargeItem.title = titles[0]
    powerItem.title = titles[1]
    cpuItem.title = titles[2]

    menu.removeAllItems()
    for item in [chargeItem, powerItem, cpuItem] { menu.addItem(item) }
    menu.addItem(.separator())
    let dashboard = menu.addItem(
      withTitle: L10n.text("tray.openDashboard"), action: #selector(openDashboard), keyEquivalent: "")
    dashboard.target = self
    let settings = menu.addItem(
      withTitle: L10n.text("common.settings"), action: #selector(openSettings), keyEquivalent: "")
    settings.target = self
    statusItem.menu = menu
  }

  static func readingTitles(reading: Reading, temperatures: Temperatures, source: Supply = .battery) -> [String] {
    func decimal(_ value: Double?) -> NSString? {
      guard let value else { return nil }
      return String(format: "%.1f", locale: L10n.locale, value) as NSString
    }
    let charge = reading.fields.first.flatMap(Double.init).map {
      L10n.format("common.percent", Int($0.rounded()))
    } ?? L10n.text("common.unavailable")
    let power = decimal(
      source == .ac ? reading.inputWatts : (source == .battery ? reading.watts : nil)
    ).map { L10n.format("common.watts", $0) } ?? L10n.text("common.unavailable")
    let cpu = decimal(temperatures.live.cpuC).map { L10n.format("common.celsius", $0) } ?? L10n.text("common.unavailable")
    return [
      L10n.format("tray.charge", charge as NSString),
      L10n.format("tray.power", power as NSString),
      L10n.format("tray.cpu", cpu as NSString),
    ]
  }

  func update(reading: Reading, temperatures: Temperatures, source: Supply) {
    latestReading = reading
    latestTemperatures = temperatures
    latestSource = source
    let titles = Self.readingTitles(reading: reading, temperatures: temperatures, source: source)
    chargeItem.title = titles[0]
    powerItem.title = titles[1]
    cpuItem.title = titles[2]
  }

  @objc private func localizationChanged(_ notification: Notification) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in self?.applyLocalizationChange() }
      return
    }
    applyLocalizationChange()
  }

  private func applyLocalizationChange() {
    L10n.current.reloadBundles()
    rebuildLocalizedUI()
  }

  @objc private func openDashboard() { actions.openDashboard() }
  @objc private func openSettings() { actions.openSettings() }
}

var args = CommandLine.arguments
#if DISTRIBUTION && !TRAY_TESTING
let argsAtLaunch = args
let serviceMode = args.count == 1 || args == [args[0], "--background"]
var initialStartup = Startup()
if serviceMode || args.dropFirst().first == "--startup" {
  umask(0o077)
  guard Startup.installed(Bundle.main.bundleURL) else {
    let alert = NSAlert()
    alert.messageText = L10n.text("startup.installInApplications")
    alert.runModal()
    exit(77)
  }
  do {
    try Storage.prepare()
    if args.count == 3 && args[1] == "--startup" {
      let result = try HistoryRetention.locked(Storage.directory) {
        try Startup.control(args[2], in: Storage.directory)
      }
      print(result)
      exit(0)
    }
    initialStartup = try Startup.read(Storage.directory)
  } catch {
    note("Startup unavailable: \(error.localizedDescription)")
    if serviceMode { NSAlert(error: error).runModal() }
    exit(78)
  }
}
if serviceMode {
  if !initialStartup.collect(SMAppService.mainApp.status) {
    if args.contains("--background") { exit(79) }
    let app = NSApplication.shared
    let launcher = ViewerLauncher(initialStartup)
    app.delegate = launcher
    withExtendedLifetime(launcher) { app.run() }
    exit(0)
  }
  args = [args[0], "--watch", Storage.directory.path]
}
#else
let serviceMode = false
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
do {
  try Monitor.reconcileOpenSessions(directory)
} catch {
  note("Open-session recovery failed: \(error.localizedDescription)")
  exit(74)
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
var timer: DispatchSourceTimer?
var publicationTimer: DispatchSourceTimer?
let liveSampler = ProcessSampler.live()
let liveBuffer = LiveTelemetryBuffer(generation: UInt64.random(in: .min ... .max))
let liveRuntime = LiveRuntime(buffer: liveBuffer, processSample: liveSampler.sample)
let liveSocket = LiveTelemetrySocketServer(
  socketPath: directory.appendingPathComponent(".energy-live.sock").path,
  pageProvider: liveRuntime.page)
let liveSamplingQueue = DispatchQueue(label: "ru.devxops.energy-dashboard.live-sampling", qos: .utility)
var liveTimer: DispatchSourceTimer?
var retry: DispatchWorkItem?
var attempts = 0
var seen = Supply.unknown
var tray: AgentTray?
@Sendable func stopLiveTimer() {
  liveTimer?.cancel()
  liveTimer = nil
}
@Sendable func sampleLiveTelemetry() {
  autoreleasepool {
    maintainHistory()
    let source = sourceNow()
    let point = Reading(properties())
    let temps = temperatures()
    liveRuntime.tick(
      continuousNanoseconds: continuousNanosecondsNow(),
      wallTimeUnixMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000),
      reading: point.liveReading(source: liveSupply(source), temperatures: temps))
    RunLoop.main.perform(inModes: [.common]) {
      tray?.update(reading: point, temperatures: temps, source: source)
    }
  }
}
@Sendable func startLiveTimer() {
  guard liveTimer == nil else { return }
  let cadence = DispatchTimeInterval.nanoseconds(Int(LiveRuntime.cadenceNanoseconds))
  let source = DispatchSource.makeTimerSource(queue: liveSamplingQueue)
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
      try monitor.update(
        input, source, at: Date(), continuousNanoseconds: continuous,
        screen: display, read: properties)
    } catch {
      note("CSV error: \(error)")
      exit(74)
    }
    publicationTimer?.cancel()
    publicationTimer = nil
    if let due = monitor.publicationDueContinuous {
      let now = continuousNanosecondsNow()
      if due <= now {
        do { try monitor.publish(at: now) } catch {
          note("CSV publication error: \(error)")
          exit(74)
        }
      } else {
        let publication = DispatchSource.makeTimerSource(queue: .main)
        publication.schedule(deadline: .now() + .nanoseconds(Int(min(UInt64(Int.max), due - now))))
        publication.setEventHandler {
          publicationTimer = nil
          do { try monitor.publish(at: continuousNanosecondsNow()) } catch {
            note("CSV publication error: \(error)")
            exit(74)
          }
        }
        publicationTimer = publication
        publication.resume()
      }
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
func shutdownCollector() {
  handle(.stop)
  stopLiveTimer()
  liveSocket.stop()
}
quit.setEventHandler {
  shutdownCollector()
  exit(0)
}
quit.resume()
let migrationNow = continuousNanosecondsNow()
do {
  try liveBuffer.restoreFromHandoff(in: directory, now: migrationNow)
} catch {
  note("Cannot restore live history; startup cancelled")
  exit(78)
}
liveRuntime.start(migrationNow)
maintainHistory()
do {
  try liveSocket.start()
} catch {
  note("Live socket error: \(error)")
  exit(69)
}
handle(.change)
startLiveTimer()
note("\(Date()) ready source=\(seen.rawValue) timer=\(timer == nil ? "off" : "on")")
if serviceMode {
  let app = NSApplication.shared
  _ = app.setActivationPolicy(.accessory)
  if let executableURL = Bundle.main.executableURL,
    let applicationURL = containingApplicationURL(for: executableURL)
  {
    tray = AgentTray(actions: .live(applicationURL: applicationURL))
    app.delegate = tray
  } else {
    note("Cannot locate containing Energy Dashboard application")
  }
  app.run()
} else {
  CFRunLoopRun()
}