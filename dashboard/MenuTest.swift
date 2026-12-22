import AppKit
import ServiceManagement

private final class FakeLoginService: LoginService {
  var status: SMAppService.Status? = .notRegistered
  var error: Error?
  var starts = 0
  func startCollector() { starts += 1 }
  func register() throws -> SMAppService.Status { if let error { throw error }; status = .enabled; return .enabled }
  func unregister() throws { if let error { throw error }; status = .notRegistered }
}

@main struct MenuTest {
  @MainActor static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    guard Dashboard.activationPolicy == .regular else {
      print("FAIL: Dashboard must use native regular application lifecycle")
      exit(1)
    }
    let suite = "ru.devxops.energy-dashboard.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { exit(1) }
    defer { defaults.removePersistentDomain(forName: suite) }
    L10n.configure(defaults: defaults)
    guard L10n.language == "en", L10n.text("nav.discharge") == "Discharge" else {
      print("FAIL: English must be the fresh-install default")
      exit(1)
    }
    L10n.language = "ru"
    let preferences = DashboardPreferences(defaults: defaults)
    guard !preferences.launchHidden, !preferences.rememberZoom, preferences.zoomDegree == 1,
      preferences.retentionDays == 30
    else {
      print("FAIL: preference defaults")
      exit(1)
    }
    preferences.launchHidden = true
    preferences.rememberZoom = true
    preferences.zoomDegree = 150
    preferences.retentionDays = 0
    guard preferences.launchHidden, preferences.rememberZoom, preferences.zoomDegree == 100,
      preferences.retentionDays == 1
    else {
      print("FAIL: preference persistence and zoom bound")
      exit(1)
    }
    print("PASS: preference defaults, persistence and bounds")
    let dashboardExecutable = URL(fileURLWithPath: "/Applications/Energy Dashboard.app/Contents/Helpers/Dashboard.app/Contents/MacOS/EnergyDashboard")
    guard ApplicationMemorySampler.agentExecutableURL(forDashboardExecutable: dashboardExecutable).path
      == "/Applications/Energy Dashboard.app/Contents/MacOS/EnergyDashboardAgent"
    else {
      print("FAIL: exact dashboard agent peer path")
      exit(1)
    }
    guard ApplicationMemorySampler.physicalFootprint() > 0 else { exit(1) }
    preferences.retentionDays = 5000
    guard preferences.retentionDays == 3650 else { print("FAIL: retention upper bound"); exit(1) }
    guard !PreferencesController.shouldShowDashboard(loginLaunch: true, launchHidden: true),
      PreferencesController.shouldShowDashboard(loginLaunch: false, launchHidden: true),
      PreferencesController.shouldShowDashboard(loginLaunch: true, launchHidden: false)
    else {
      print("FAIL: hidden login-only launch semantics")
      exit(1)
    }
    print("PASS: hidden launch applies only to login launch")
    let unavailable = OuterLoginService(intent: .viewer)
    guard unavailable.status != .requiresApproval else {
      print("FAIL: missing outer application is not pending consent"); exit(1)
    }
    guard unavailable.status == nil else { exit(1) }
    print("PASS: unavailable startup service is not pending consent")
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let archiveDirectory = here.appendingPathComponent("fixtures")
    let archiveFixture = archiveDirectory.appendingPathComponent(
      "2026-01-01T00-00-00.000Z_12345678.csv")
    try Data("timestamp_utc,event,source,display,macos_pct,raw_pct,delta_pp,remaining_mah,raw_max_mah,design_mah,voltage_v,current_ma,instant_ma,power_w,temperature_c,external,charging,cycles,registry_unix,energy_wh,covered_s\n2026-01-01T00:00:00.000Z,start,battery,on,,,,,,,,,,,,,,,,,\n2026-01-01T00:01:00.000Z,stop,battery,on,,,,,,,,,,,,,,,,,\n".utf8).write(to: archiveFixture)
    let fakeLogin = FakeLoginService()
    let preferenceController = PreferencesController(
      preferences: preferences, loginService: fakeLogin,
      archiveDirectory: archiveDirectory)
    var changedLanguage: String?
    preferenceController.onLanguageChanged = { changedLanguage = $0 }
    preferenceController.show()
    guard L10n.languages.map(\.identifier) == ["en", "ru"] else {
      print("FAIL: language selector must discover every packaged language")
      exit(1)
    }
    preferenceController.setLanguage("en")
    guard changedLanguage == "en", L10n.language == "en",
      preferenceController.window?.title == "Energy Dashboard Settings" else {
      print("FAIL: language selector must apply English immediately")
      exit(1)
    }
    preferenceController.setLanguage("ru")
    guard changedLanguage == "ru", L10n.language == "ru",
      preferenceController.window?.title == "Настройки Energy Dashboard" else {
      print("FAIL: language selector must apply Russian immediately")
      exit(1)
    }
    print("PASS: dynamic language selector applies English and Russian immediately")
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-172800)], ofItemAtPath: archiveFixture.path)
    var warned = false
    guard !preferenceController.setRetentionDays(1, confirmDeletion: { warned = $0.count == 1 && $0.bytes > 0; return false }),
      warned, preferences.retentionDays == 3650,
      preferenceController.setRetentionDays(1, confirmDeletion: { _ in true }),
      try HistoryRetention.policy(archiveDirectory)?.days == 1,
      FileManager.default.fileExists(atPath: archiveFixture.path) else { exit(1) }
    print("PASS: cancellation and exact approved policy")
    fakeLogin.status = nil
    preferenceController.refresh()
    guard preferenceController.errorMessage.contains("Не удалось проверить") else { exit(1) }
    fakeLogin.status = .notFound
    preferenceController.refresh()
    guard preferenceController.errorMessage.isEmpty else {
      print("FAIL: unregistered main-app login item must remain available")
      exit(1)
    }
    fakeLogin.status = .requiresApproval
    preferenceController.refresh()
    guard preferenceController.errorMessage.contains("требует подтверждения") else {
      print("FAIL: login approval status")
      exit(1)
    }
    fakeLogin.status = .enabled
    preferences.launchHidden = true
    preferenceController.setAutoStart(false)
    guard !preferences.launchHidden else {
      print("FAIL: disabling login must clear hidden preference")
      exit(1)
    }
    preferences.launchHidden = true
    fakeLogin.status = .notRegistered
    fakeLogin.error = NSError(domain: "LoginTest", code: 7,
      userInfo: [NSLocalizedDescriptionKey: "synthetic login failure"])
    preferenceController.setAutoStart(true)
    guard preferenceController.errorMessage == "synthetic login failure" else {
      print("FAIL: login operation error preservation")
      exit(1)
    }
    preferenceController.window?.close()
    print("PASS: login service status and error presentation")
    let enabledAgent = FakeLoginService()
    enabledAgent.status = .enabled
    var hiddenLoginTermination = 0
    let hiddenLogin = Dashboard(
      preferences: preferences, agentService: enabledAgent,
      launchArguments: ["MenuTest"], loginLaunchProvider: { true },
      terminationHandler: { hiddenLoginTermination += 1 })
    hiddenLogin.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))
    guard hiddenLoginTermination == 1, hiddenLogin.window == nil, preferences.launchHidden else {
      print("FAIL: hidden login launch must exit without changing preference")
      exit(1)
    }
    print("PASS: hidden login launch exits without orphaning or preference loss")
    var settingsLaunchTermination = 0
    let settingsLaunch = Dashboard(
      preferences: preferences, agentService: enabledAgent,
      launchArguments: ["MenuTest", "--settings"], loginLaunchProvider: { true },
      terminationHandler: { settingsLaunchTermination += 1 })
    settingsLaunch.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))
    guard settingsLaunchTermination == 0, settingsLaunch.window?.isVisible == true,
      settingsLaunch.settingsWindow?.isVisible == true
    else {
      print("FAIL: --settings must override hidden login and show both windows")
      exit(1)
    }
    settingsLaunch.settingsWindow?.close()
    settingsLaunch.window?.close()
    guard settingsLaunchTermination == 1 else { exit(1) }
    print("PASS: --settings startup opens settings with Dashboard")
    guard Dashboard.openSettingsNotification.rawValue
      == "ru.devxops.energy-dashboard.openSettings"
    else { print("FAIL: distributed settings notification name"); exit(1) }
    var notificationTermination = 0
    let notified = Dashboard(
      preferences: preferences, agentService: enabledAgent,
      launchArguments: ["MenuTest"], loginLaunchProvider: { false },
      terminationHandler: { notificationTermination += 1 })
    notified.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))
    guard notified.window?.isVisible == true, notified.settingsWindow == nil else { exit(1) }
    notified.window?.orderOut(nil)
    for (name, visible) in [(Dashboard.loginNotification, false), (Dashboard.openDashboardNotification, true)] {
      DistributedNotificationCenter.default().postNotificationName(
        name, object: nil, userInfo: nil, deliverImmediately: true)
      try await Task.sleep(nanoseconds: 150_000_000)
      guard notified.window?.isVisible == visible else { print("FAIL: running viewer login visibility"); exit(1) }
    }
    print("PASS: running viewer respects hidden login and manual reopen")
    DistributedNotificationCenter.default().postNotificationName(
      Dashboard.openSettingsNotification, object: nil, userInfo: nil, deliverImmediately: true)
    try await Task.sleep(nanoseconds: 100_000_000)
    guard notified.window?.isVisible == true, notified.settingsWindow?.isVisible == true else {
      print("FAIL: distributed notification must open settings with Dashboard")
      exit(1)
    }
    notified.settingsWindow?.close()
    notified.window?.close()
    guard notificationTermination == 1 else { exit(1) }
    print("PASS: distributed notification opens settings with Dashboard")
    let pending = FakeLoginService()
    pending.status = .requiresApproval
    let resumed = Dashboard(preferences: preferences, agentService: pending,
      launchArguments: ["MenuTest"], loginLaunchProvider: { false }, terminationHandler: {})
    let delegate: NSApplicationDelegate = resumed
    let active = Notification(name: NSApplication.didBecomeActiveNotification)
    delegate.applicationDidBecomeActive?(active)
    guard pending.starts == 0 else { exit(1) }
    pending.status = .enabled
    delegate.applicationDidBecomeActive?(active)
    delegate.applicationDidBecomeActive?(active)
    guard pending.starts == 1 else { print("FAIL: start once after approval on return"); exit(1) }
    pending.status = .requiresApproval
    delegate.applicationDidBecomeActive?(active)
    pending.status = .notRegistered
    delegate.applicationDidBecomeActive?(active)
    pending.status = .enabled
    delegate.applicationDidBecomeActive?(active)
    guard pending.starts == 1 else { exit(1) }
    print("PASS: start once after approval, never after cancellation")
    let absentAgent = FakeLoginService()
    absentAgent.status = .notFound
    var terminationRequests = 0
    let controller = Dashboard(
      preferences: preferences, agentService: absentAgent,
      terminationHandler: { terminationRequests += 1 })
    guard controller.directory.path == here.appendingPathComponent("fixtures").path else {
      print("FAIL: menu must use isolated fixtures"); exit(1)
    }
    controller.install()
    guard let menu = NSApp.mainMenu?.items.first?.submenu,
      let settingsItem = menu.items.first(where: { $0.title == "Настройки…" }),
      let serviceItem = menu.items.first(where: { $0.title == "Фоновый мониторинг…" }),
      let revealItem = menu.items.first(where: { $0.title == "Показать CSV в Finder" }),
      menu.items.map(\.title) == ["Настройки…", "Фоновый мониторинг…", "Показать CSV в Finder", "", "Закрыть окно", "Завершить"],
      serviceItem.isEnabled, revealItem.isEnabled
    else {
      print("FAIL: native menu without dashboard tray")
      exit(1)
    }
    print("PASS: native app menu without dashboard tray", menu.items.map { $0.title })
    menu.performActionForItem(at: menu.index(of: settingsItem))
    guard controller.settingsWindow?.isVisible == true else {
      print("FAIL: settings window")
      exit(1)
    }
    print("PASS: settings window")
    guard controller.settings.retentionSummary.contains("сесс"),
      !controller.settings.retentionSummary.contains("Сейчас: 0")
    else {
      print("FAIL: settings archive summary")
      exit(1)
    }
    controller.show()
    guard let view = controller.page, let win = controller.window, win.isVisible else {
      print("FAIL: dashboard window")
      exit(1)
    }
    guard win.minSize.width == 900, win.minSize.height == 600 else {
      print("FAIL: compact layout minimum window")
      exit(1)
    }
    guard win.contentView?.subviews.contains(where: { $0 is NSSegmentedControl }) == true else {
      print("FAIL: no native dashboard mode selector");exit(1)
    }
    print("PASS: compact layout minimum window")
    func visibleControls(_ root: NSView) -> [NSView] {
      guard !root.isHidden else { return [] }
      return [root] + root.subviews.flatMap { visibleControls($0) }
    }
    view.receive(LiveFeedBatch(generation: 0, reset: false, samples: [], connected: false))
    let controls = visibleControls(view)
    guard controls.compactMap({ $0 as? NSTextField }).contains(where: {
      $0.stringValue == "Фоновый агент отключён. Запись данных не ведётся."
    }), let enable = controls.compactMap({ $0 as? NSButton }).first(where: {
      $0.title == "Включить мониторинг"
    }), enable.target === controller, enable.action == serviceItem.action else {
      print("FAIL: disabled agent needs visible recording warning and enable action"); exit(1)
    }
    print("PASS: recording warning and monitoring action")
    guard let general = controller.settingsWindow?.contentView else { exit(1) }
    func hasStatus(_ value: String) -> Bool {
      visibleControls(general).compactMap { $0 as? NSTextField }.contains { $0.stringValue == value }
    }
    guard let monitor = visibleControls(general).compactMap({ $0 as? NSSwitch }).first(where: {
      $0.toolTip == "Фоновый мониторинг"
    }), monitor.state == .off, monitor.isEnabled, hasStatus("Агент остановлен") else {
      print("FAIL: missing monitoring switch or agent status in General"); exit(1)
    }
    absentAgent.status = .enabled
    controller.applicationDidBecomeActive(active)
    guard monitor.state == .on, hasStatus("Нет связи с агентом"), enable.isHidden else {
      print("FAIL: login registration alone must not indicate recording"); exit(1)
    }
    view.receive(LiveFeedBatch(generation: 1, reset: true, samples: [], connected: true))
    guard hasStatus("Агент работает"), enable.isHidden else { exit(1) }
    view.receive(LiveFeedBatch(generation: 0, reset: false, samples: [], connected: false))
    guard hasStatus("Нет связи с агентом") else { exit(1) }
    absentAgent.status = nil
    controller.applicationDidBecomeActive(active)
    guard !monitor.isEnabled, hasStatus("Статус мониторинга недоступен") else { exit(1) }
    absentAgent.status = .requiresApproval
    controller.applicationDidBecomeActive(active)
    guard monitor.isEnabled, hasStatus("Требуется разрешение macOS"), !enable.isHidden else { exit(1) }
    absentAgent.status = .notRegistered
    controller.applicationDidBecomeActive(active)
    guard absentAgent.starts == 0, monitor.state == .off, hasStatus("Агент остановлен") else { exit(1) }
    print("PASS: monitoring setting, approval, unavailable and actual live connection")
    view.tabs.selectedSegment = 2
    view.switchTab()
    guard visibleControls(view.live).contains(where: {
      ($0 as? NSTextField)?.stringValue == "Нет данных в реальном времени"
    }) else { print("FAIL: no indefinite waiting while monitoring is disabled"); exit(1) }

    view.tabs.selectedSegment = 0
    view.switchTab()
    let input = try FileManager.default.contentsOfDirectory(at: archiveDirectory, includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasSuffix("_00000001.csv") }!
    view.history([["name": input.lastPathComponent, "csv": try String(contentsOf: input, encoding: .utf8)]], [], 0, true)
    let rows = visibleControls(view.archive).compactMap { ($0 as? NSButton)?.title }
    guard rows.contains(where: { $0.contains("не закрыта") }), !rows.contains(where: { $0.contains("идёт запись") }) else {
      print("FAIL: an unfinished CSV is not evidence of recording while offline"); exit(1)
    }
    print("PASS: unfinished archive row does not claim active recording")
    // Exercise the real alert and its target/action wiring, without touching Service Management.
    func choose(_ response: NSApplication.ModalResponse, perform: () -> Void) {
      let timer = Timer(timeInterval: 0.1, repeats: false) { _ in
        MainActor.assumeIsolated { NSApp.stopModal(withCode: response) }
      }
      RunLoop.main.add(timer, forMode: .modalPanel)
      perform()
      guard !timer.isValid else { print("FAIL: no consent dialog"); exit(1) }
    }
    let viewerLogin = visibleControls(general).compactMap { $0 as? NSSwitch }.first {
      $0.toolTip == "Запускать Dashboard при входе"
    }!
    let loginBefore = viewerLogin.state
    let hiddenBefore = preferences.launchHidden
    choose(.alertSecondButtonReturn) { enable.performClick(nil) }
    guard absentAgent.starts == 0, monitor.state == .off, !enable.isHidden else { exit(1) }
    choose(.alertFirstButtonReturn) { monitor.performClick(nil) }
    guard absentAgent.starts == 1, monitor.state == .on, enable.isHidden,
          hasStatus("Нет связи с агентом") else { print("FAIL: consent did not update monitoring"); exit(1) }
    choose(.alertSecondButtonReturn) { monitor.performClick(nil) }
    guard monitor.state == .on, absentAgent.status == .enabled else { exit(1) }
    choose(.alertFirstButtonReturn) { monitor.performClick(nil) }
    guard monitor.state == .off, !enable.isHidden, absentAgent.starts == 1,
          viewerLogin.state == loginBefore, preferences.launchHidden == hiddenBefore else { exit(1) }
    print("PASS: native consent, cancel, stop and independent login controls")
    absentAgent.status = .enabled
    view.receive(LiveFeedBatch(generation: 2, reset: true, samples: [], connected: true))
    guard monitor.state == .on, hasStatus("Агент работает") else {
      print("FAIL: reconnect did not refresh the monitoring switch"); exit(1)
    }
    absentAgent.status = .notRegistered
    view.receive(LiveFeedBatch(generation: 0, reset: false, samples: [], connected: false))
    guard monitor.state == .off, hasStatus("Агент остановлен") else { exit(1) }

    guard controller.feed != nil, controller.liveFeed != nil, controller.memoryTimer?.isValid == true,
      view.memory.stringValue.contains("МиБ") else { print("FAIL: active feeds and footprint"); exit(1) }
    guard view.memory.stringValue.hasPrefix("Размер программы в RAM: ") else { print("FAIL: RAM label"); exit(1) }
    guard controller.memoryTimer?.timeInterval == 10,
          view.memory.toolTip?.contains("Agent: —\nВсего: —") == true,
          view.memory.stringValue.contains("только Dashboard") else { print("FAIL: missing agent footprint"); exit(1) }
    guard ApplicationMemorySampler.agentFootprint(getpid()) == 0,
          ApplicationMemorySampler.agentFootprint(getppid()) == 0 else { print("FAIL: unrelated PID"); exit(1) }
    view.showMemory(dashboard: 56_067_358, agent: 10_244_587)
    guard view.memory.stringValue == "Размер программы в RAM: 63 МиБ",
          view.memory.toolTip == "Dashboard: 53,47 МиБ\nAgent: 9,77 МиБ\nВсего: 63,24 МиБ"
    else { print("FAIL: combined RAM tooltip"); exit(1) }
    view.sampleMemory()
    guard view.memory.toolTip?.contains("Agent: —\nВсего: —") == true else { exit(1) }
    print("PASS: combined physical footprint, tooltip, missing and unrelated peers")
    controller.settingsWindow?.close()
    view.settings.performClick(nil)
    guard controller.settingsWindow?.isVisible == true else {print("FAIL: toolbar settings");exit(1)}
    controller.settingsWindow?.close()
    for (wire, connected, expected) in [("2.3", true, "0.2.3"), ("0.2.3", true, "0.2.3"),
      ("1.0.0", true, "1.0.0"), (nil, true, "—"), ("2.3", false, "нет связи")] {
      view.receive(LiveFeedBatch(generation: 8, reset: false, samples: [], agentVersion: wire, connected: connected))
      guard view.versions.stringValue.hasSuffix("Агент " + expected) else {print("FAIL: agent version");exit(1)}
    }
    print("PASS: independent prerelease versions, mixed builds and disconnect")
    for size in [NSSize(width:900,height:568), NSSize(width:1090,height:820), NSSize(width:1140,height:872)] {
      win.setContentSize(size)
      for tab in [0,1,2,3] {
        view.tabs.selectedSegment = min(2,tab)
        view.switchTab()
        if tab>=2 {view.balance.selectedSegment = tab-2;view.switchBalance()}
        view.layoutSubtreeIfNeeded()
        guard win.title == "Energy Dashboard", view.tabs.frame.minX <= 14,
          !view.subviews.compactMap({$0 as? NSTextField}).contains(where: {$0.stringValue.hasPrefix("Energy")}),
          view.balance.frame.minX - view.tabs.frame.maxX >= 20,
          view.balance.subviews.compactMap({ $0 as? NSButton }).map(\.title) == ["Сейчас", "История"]
        else {print("FAIL: distinct contextual tabs without duplicated app title");exit(1)}
        guard view.live.isHidden == (tab != 2), view.archive.isHidden == (tab == 2),
          view.balance.isHidden == (tab < 2), view.settings.frame.maxX <= size.width,
          view.settings.frame.minX > view.reset.frame.maxX,
          view.versions.frame.minX >= view.memory.frame.maxX,
          view.hitTest(view.convert(NSPoint(x:view.settings.frame.midX,y:view.settings.frame.midY),to:view.superview)) === view.settings
        else {print("FAIL: toolbar",size,tab);exit(1)}
        print("PASS: native screen",tab,size)
      }
    }
    view.tabs.selectedSegment = 0
    view.switchTab()
    view.tabs.selectedSegment = 2
    view.switchTab()
    guard !view.live.isHidden else { print("FAIL: balance tab must reopen Now");exit(1) }
    for language in ["ru", "en"] {
      controller.showSettings()
      controller.settings.setLanguage(language)
      guard let shell = controller.page, let window = controller.window,
            let pane = controller.settingsWindow?.contentView else { exit(1) }
      pane.layoutSubtreeIfNeeded()
      let action = shell.monitorAction
      let localized = visibleControls(pane)
      guard let toggle = localized.compactMap({ $0 as? NSSwitch }).first(where: {
        $0.toolTip == L10n.text("dashboard.monitoring.title")
      }), toggle.isEnabled, toggle.state == .off,
        localized.contains(where: { ($0 as? NSTextField)?.stringValue == L10n.text("monitor.stopped") }),
        pane.bounds.contains(toggle.convert(toggle.bounds, to: pane)),
        action.title == L10n.text("monitor.enable"), !action.isHidden else {
        print("FAIL: localized General controls", language); exit(1)
      }
      for width in [900, 1090, 1140, 900] {
        window.setContentSize(NSSize(width: width, height: 568))
        for tab in 0...3 {
          shell.tabs.selectedSegment = min(2, tab)
          shell.switchTab()
          if tab >= 2 { shell.balance.selectedSegment = tab - 2; shell.switchBalance() }
          shell.layoutSubtreeIfNeeded()
          guard let notice = shell.subviews.compactMap({ $0 as? NSTextField }).first(where: {
            $0.stringValue == L10n.text("monitor.offNotice") && !$0.isHidden
          }), notice.intrinsicContentSize.width <= notice.bounds.width,
            notice.frame.maxX < action.frame.minX, action.frame.maxX <= shell.bounds.width,
            action.frame.maxY <= shell.live.frame.minY, action.frame.maxY <= shell.archive.frame.minY,
            shell.hitTest(action.convert(NSPoint(x: action.bounds.midX, y: action.bounds.midY), to: shell.superview)) === action
          else { print("FAIL: unreachable warning", language, width, tab); exit(1) }
        }
      }
      if CommandLine.arguments.contains("--visual") {
        for (name, root) in [("general", pane), ("dashboard", shell as NSView)] {
          let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
          root.cacheDisplay(in: root.bounds, to: rep)
          try rep.representation(using: .png, properties: [:])!.write(to:
            here.appendingPathComponent("\(name)-\(language).png"))
        }
      }
      print("PASS: monitoring controls and warning hit tests in all modes", language)
    }
    controller.window?.close()
    guard controller.page == nil, controller.feed == nil, controller.liveFeed == nil,
      controller.memoryTimer == nil, controller.window == nil, terminationRequests == 1
    else { print("FAIL: main close must release and terminate"); exit(1) }
    print("PASS: main close releases dashboard and requests application termination")
    exit(0)
  }
}
