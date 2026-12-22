import AppKit
import ServiceManagement
import IOKit.ps

@MainActor
final class Dashboard: NSObject, NSApplicationDelegate, NSWindowDelegate {
  static let activationPolicy: NSApplication.ActivationPolicy = .regular
  static let openSettingsNotification = Notification.Name("ru.devxops.energy-dashboard.openSettings")
  static let openDashboardNotification = Notification.Name("ru.devxops.energy-dashboard.openDashboard")
  static let loginNotification = Notification.Name("ru.devxops.energy-dashboard.loginViewer")
  #if DASHBOARD_TEST
  let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("fixtures")
  #else
  let directory = Storage.directory
  #endif
  var window: NSWindow?
  var page: DashboardView?
  var feed: Feed?
  var liveFeed: LiveFeed?
  var memoryTimer: Timer?
  private var observesOpenSettings = false
  let preferences: DashboardPreferences
  private let agentService: LoginService
  private var awaitingMonitorApproval = false
  private var connected: Bool?
  private let launchArguments: [String]
  private let loginLaunchProvider: @MainActor () -> Bool
  private let terminationHandler: @MainActor () -> Void
  lazy var settings = PreferencesController(preferences: preferences, archiveDirectory: directory)
  var settingsWindow: NSWindow? { settings.window }
  init(
    preferences: DashboardPreferences = DashboardPreferences(),
    agentService: LoginService = OuterLoginService(intent: .monitor),
    launchArguments: [String] = CommandLine.arguments,
    loginLaunchProvider: @escaping @MainActor () -> Bool = Dashboard.currentLaunchIsLoginItem,
    terminationHandler: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
  ) {
    self.preferences = preferences
    self.agentService = agentService
    self.launchArguments = launchArguments
    self.loginLaunchProvider = loginLaunchProvider
    self.terminationHandler = terminationHandler
    super.init()
    settings.onMonitoringRequested = { [weak self] in self?.manageAgent() }
    settings.onRememberZoomChanged = { [weak self] _, _ in
      self?.page?.applyPreferences()
    }
    settings.onLanguageChanged = { [weak self] _ in
      self?.applyLanguageChange()
    }
  }
  private static func currentLaunchIsLoginItem() -> Bool {
    let event = NSAppleEventManager.shared().currentAppleEvent
    return event?.eventID == kAEOpenApplication
      && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    let current = agentService.status
    displayMonitoring(current)
    guard let status = current else { return }
    let approved = awaitingMonitorApproval && status == .enabled
    awaitingMonitorApproval = status == .requiresApproval
    if approved { agentService.startCollector() }
  }

  private func displayMonitoring(_ status: SMAppService.Status?) {
    let state = MonitoringState(status: status, connected: connected)
    settings.monitoringState = state
    if connected == true {
      page?.showMonitoringNotice(nil, action: nil)
    } else if state.disabled {
      page?.showMonitoringNotice(L10n.text("monitor.offNotice"), action: L10n.text("monitor.enable"))
    } else if status == .requiresApproval {
      page?.showMonitoringNotice(L10n.text("monitor.approval"), action: L10n.text("dashboard.monitoring.title"))
    } else {
      page?.showMonitoringNotice(connected == false ? L10n.text("monitor.disconnected") : nil, action: nil)
    }
  }

  @objc private func manageAgent() {
    defer { displayMonitoring(agentService.status) }
    let dialog = NSAlert()
    dialog.messageText = L10n.text("dashboard.monitoring.title")
    guard let status = agentService.status else {
      dialog.informativeText = L10n.text("dashboard.monitoring.statusUnavailable")
      dialog.runModal()
      return
    }
    let enabled = status == .enabled
    let pending = status == .requiresApproval
    dialog.informativeText = enabled ? L10n.text("dashboard.monitoring.stopDetail") :
      (pending ? L10n.text("dashboard.monitoring.approvalDetail") :
        L10n.text("dashboard.monitoring.enableDetail"))
    dialog.addButton(withTitle: enabled ? L10n.text("dashboard.monitoring.stop") :
      (pending ? L10n.text("dashboard.monitoring.systemSettings") :
        L10n.text("dashboard.monitoring.enable")))
    dialog.addButton(withTitle: L10n.text("common.cancel"))
    if pending { dialog.addButton(withTitle: L10n.text("dashboard.monitoring.unregister")) }
    let response = dialog.runModal()
    guard response == .alertFirstButtonReturn || (pending && response == .alertThirdButtonReturn) else { return }
    do {
      if enabled || response == .alertThirdButtonReturn {
        try agentService.unregister()
        awaitingMonitorApproval = false
      } else if pending {
        awaitingMonitorApproval = true
        SMAppService.openSystemSettingsLoginItems()
      } else {
        #if !DASHBOARD_TEST
        try Storage.prepare()
        #endif
        let result = try agentService.register()
        awaitingMonitorApproval = result == .requiresApproval
        if awaitingMonitorApproval { SMAppService.openSystemSettingsLoginItems() }
        else if result == .enabled { agentService.startCollector() }
      }
    } catch { NSAlert(error: error).runModal() }
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    #if !DASHBOARD_TEST
    guard Startup.installed(OuterLoginService.outer),
          !Storage.legacy else {
      let alert = NSAlert()
      alert.messageText = Storage.legacy ? L10n.text("dashboard.startup.legacyAgent") :
        L10n.text("dashboard.startup.copyToApplications")
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    do { try Storage.prepare() } catch { NSAlert(error: error).runModal(); NSApp.terminate(nil); return }
    #endif
    install()
    let loginLaunch = launchArguments.dropFirst().contains("--login-viewer") || loginLaunchProvider()
    let openSettings = launchArguments.dropFirst().contains("--settings")
    if openSettings {
      show()
      showSettings()
    } else if PreferencesController.shouldShowDashboard(
      loginLaunch: loginLaunch, launchHidden: preferences.launchHidden)
    { show() }
    else {
      terminationHandler()
      return
    }
    startObservingOpenSettings()
    #if !DASHBOARD_TEST
    if !loginLaunch && !openSettings && !preferences.defaults.bool(forKey: "offeredAgent"),
      let status = agentService.status, status != .enabled
    {
      preferences.defaults.set(true, forKey: "offeredAgent")
      manageAgent()
    }
    #endif
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) {
    stopObservingOpenSettings()
    stopFeeds()
  }
  private func startObservingOpenSettings() {
    guard !observesOpenSettings else { return }
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(openSettingsFromAgent), name: Self.openSettingsNotification,
      object: nil, suspensionBehavior: .deliverImmediately)
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(openDashboardFromAgent), name: Self.openDashboardNotification,
      object: nil, suspensionBehavior: .deliverImmediately)
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(openDashboardFromAgent), name: Self.loginNotification,
      object: nil, suspensionBehavior: .deliverImmediately)
    observesOpenSettings = true
  }
  private func stopObservingOpenSettings() {
    guard observesOpenSettings else { return }
    DistributedNotificationCenter.default().removeObserver(
      self, name: Self.openSettingsNotification, object: nil)
    DistributedNotificationCenter.default().removeObserver(
      self, name: Self.openDashboardNotification, object: nil)
    DistributedNotificationCenter.default().removeObserver(self, name: Self.loginNotification, object: nil)
    observesOpenSettings = false
  }
  @objc private func openDashboardFromAgent(_ notification: Notification) {
    guard PreferencesController.shouldShowDashboard(
      loginLaunch: notification.name == Self.loginNotification, launchHidden: preferences.launchHidden)
    else { return }
    NSApp.activate(ignoringOtherApps: true)
    show()
  }
  @objc private func openSettingsFromAgent(_ notification: Notification) {
    openDashboardFromAgent(notification)
    showSettings()
  }
  func install() {
    let bar = NSMenu()
    let entry = bar.addItem(withTitle: "Energy Dashboard", action: nil, keyEquivalent: "")
    let standard = NSMenu()
    standard.addItem(
      withTitle: L10n.text("dashboard.menu.settings"), action: #selector(showSettings),
      keyEquivalent: ","
    ).target = self
    standard.addItem(
      withTitle: L10n.text("dashboard.menu.monitoring"), action: #selector(manageAgent),
      keyEquivalent: ""
    ).target = self
    standard.addItem(
      withTitle: L10n.text("dashboard.menu.revealCSV"), action: #selector(reveal), keyEquivalent: ""
    ).target = self
    standard.addItem(.separator())
    standard.addItem(
      withTitle: L10n.text("dashboard.menu.closeWindow"),
      action: #selector(closeWindow), keyEquivalent: "w").target = self
    standard.addItem(
      withTitle: L10n.text("dashboard.menu.quit"), action: #selector(quit), keyEquivalent: "q"
    ).target = self
    entry.submenu = standard
    NSApp.mainMenu = bar
  }
  private func applyLanguageChange() {
    let frame = window?.frame
    let visible = window?.isVisible == true
    stopFeeds()
    window?.delegate = nil
    window?.orderOut(nil)
    window?.contentView = nil
    page = nil
    window = nil
    install()
    if visible {
      show()
      if let frame { window?.setFrame(frame, display: true) }
    }
  }
  @objc private func closeWindow() { window?.performClose(nil) }
  @objc func reveal() {
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory.path)
  }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func showSettings() {
    displayMonitoring(agentService.status)
    settings.show()
  }
  @objc func show() {
    if let window {
      window.deminiaturize(nil)
      window.makeKeyAndOrderFront(nil)
      return
    }
    let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1120, height: 920)
    let frame = NSRect(
      x: 0, y: 0, width: min(1140, screen.width - 42), height: min(872, screen.height - 62))
    let win = NSWindow(
      contentRect: frame, styleMask: [.titled, .resizable, .closable, .miniaturizable],
      backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.title = "Energy Dashboard"
    win.minSize = NSSize(width: 900, height: 600)
    win.appearance = NSAppearance(named: .darkAqua)
    win.delegate = self
    window = win
    let view = DashboardView(frame: frame, preferences: preferences)
    view.settings.target = self
    view.settings.action = #selector(showSettings)
    view.monitorAction.target = self
    view.monitorAction.action = #selector(manageAgent)
    view.onConnectionChanged = { [weak self, weak view] value in
      guard let self, self.page === view else { return }
      let transitioned = self.connected != nil
      self.connected = value
      self.displayMonitoring(transitioned ? self.agentService.status : self.settings.monitoringState.status)
    }
    page = view
    connected = nil
    displayMonitoring(agentService.status)
    win.contentView = view
    win.center()
    win.makeKeyAndOrderFront(nil)
    view.sampleMemory()
    memoryTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak view] _ in
      MainActor.assumeIsolated { view?.sampleMemory() }
    }
    feed = Feed(directory) { [weak view] changes, removed, errors in
      let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
      let battery = snapshot.flatMap {
        IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String?
      } == "Battery Power"
      view?.history(changes, removed, errors, battery)
    }
    let socket = directory.appendingPathComponent(".energy-live.sock", isDirectory: false)
    liveFeed = LiveFeed(socketURL: socket) { [weak view] batch in view?.receive(batch) }
    feed?.start()
    liveFeed?.start()
  }
  func windowWillClose(_ note: Notification) {
    stopObservingOpenSettings()
    stopFeeds()
    window?.contentView = nil
    page = nil
    window = nil
    terminationHandler()
  }
  private func stopFeeds() {
    memoryTimer?.invalidate()
    memoryTimer = nil
    feed?.stop()
    feed = nil
    liveFeed?.stop()
    liveFeed = nil
  }
}
