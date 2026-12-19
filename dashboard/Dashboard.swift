import AppKit
import ServiceManagement
import IOKit.ps

@MainActor
final class Dashboard: NSObject, NSApplicationDelegate, NSWindowDelegate {
  #if DASHBOARD_TEST
  let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("fixtures")
  #else
  let directory = Storage.directory
  #endif
  var window: NSWindow?
  var page: DashboardView?
  var item: NSStatusItem?
  var feed: Feed?
  var liveFeed: LiveFeed?
  var memoryTimer: Timer?
  let preferences: DashboardPreferences
  lazy var settings = PreferencesController(preferences: preferences, archiveDirectory: directory)
  var settingsWindow: NSWindow? { settings.window }
  init(preferences: DashboardPreferences = DashboardPreferences()) {
    self.preferences = preferences
    super.init()
    settings.onRememberZoomChanged = { [weak self] _, _ in
      self?.page?.applyPreferences()
    }
  }
  #if !DASHBOARD_TEST
  private let service = SMAppService.agent(plistName: "ru.devxops.energy-dashboard.agent.plist")
  @objc private func manageAgent() {
    let dialog = NSAlert()
    dialog.messageText = "Фоновый мониторинг"
    let enabled = service.status == .enabled
    let pending = service.status == .requiresApproval
    dialog.informativeText = enabled ? "Остановка очистит оперативную историю. Архив CSV сохранится." :
      (pending ? "Разрешите фоновую работу в системных настройках или отмените регистрацию." :
      "Агент запускается при входе и работает после выхода из приложения. Имена процессов, CPU и RAM хранятся в памяти до 24 часов. Сессии питания сохраняются локально в CSV.")
    dialog.addButton(withTitle: enabled ? "Остановить" : (pending ? "Системные настройки" : "Включить"))
    dialog.addButton(withTitle: "Отмена")
    if pending { dialog.addButton(withTitle: "Отменить регистрацию") }
    let response = dialog.runModal()
    guard response != .alertSecondButtonReturn else { return }
    do {
      if enabled || response == .alertThirdButtonReturn { try service.unregister() }
      else if pending { SMAppService.openSystemSettingsLoginItems() }
      else {
        try Storage.prepare()
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      }
    } catch { NSAlert(error: error).runModal() }
  }
  #endif
  func applicationDidFinishLaunching(_ note: Notification) {
    #if !DASHBOARD_TEST
    let folder = Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path
    guard folder == "/Applications" || folder == Storage.home.appendingPathComponent("Applications").path,
          !Storage.legacy else {
      let alert = NSAlert()
      alert.messageText = Storage.legacy ? "Обнаружен отдельный агент. Для этой установки нужна миграция." : "Сначала скопируйте приложение в Applications."
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    do { try Storage.prepare() } catch { NSAlert(error: error).runModal(); NSApp.terminate(nil); return }
    #endif
    install()
    let event = NSAppleEventManager.shared().currentAppleEvent
    let loginLaunch = event?.eventID == kAEOpenApplication
      && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    if PreferencesController.shouldShowDashboard(
      loginLaunch: loginLaunch, launchHidden: preferences.launchHidden)
    { show() }
    #if !DASHBOARD_TEST
    if !loginLaunch && service.status != .enabled && !UserDefaults.standard.bool(forKey: "offeredAgent") {
      UserDefaults.standard.set(true, forKey: "offeredAgent")
      manageAgent()
    }
    #endif
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) { stopFeeds() }
  func install() {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item = status
    let image = NSImage(
      systemSymbolName: "chart.xyaxis.line", accessibilityDescription: "Energy Dashboard")
    if let image {
      image.isTemplate = true
      status.button?.image = image
    } else {
      status.button?.title = "Δ"
    }
    status.button?.toolTip = "Energy Dashboard — аккумулятор и питание"
    let menu = NSMenu()
    for (title, action, key) in [
      ("Открыть дашборд", #selector(show), "o"), ("Настройки…", #selector(showSettings), ","),
      ("Показать CSV в Finder", #selector(reveal), ""),
      ("Завершить Energy Dashboard", #selector(quit), "q"),
    ] {
      if key == "q" { menu.addItem(.separator()) }
      menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }
    #if !DASHBOARD_TEST
    menu.insertItem(withTitle: "Фоновый мониторинг…", action: #selector(manageAgent), keyEquivalent: "", at: 1).target = self
    #endif
    status.menu = menu
    let bar = NSMenu()
    let entry = bar.addItem(withTitle: "Energy Dashboard", action: nil, keyEquivalent: "")
    let standard = NSMenu()
    standard.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
    standard.addItem(.separator())
    standard.addItem(
      withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    standard.addItem(withTitle: "Завершить", action: #selector(quit), keyEquivalent: "q").target =
      self
    entry.submenu = standard
    NSApp.mainMenu = bar
  }
  @objc func reveal() {
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory.path)
  }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func showSettings() { settings.show() }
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
    page = view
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
    stopFeeds()
    window?.contentView = nil
    page = nil
    window = nil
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
