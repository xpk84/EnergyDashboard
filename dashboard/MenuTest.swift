import AppKit
import ServiceManagement

private final class FakeLoginService: LoginService {
  var status: SMAppService.Status = .notRegistered
  var error: Error?
  func register() throws { if let error { throw error }; status = .enabled }
  func unregister() throws { if let error { throw error }; status = .notRegistered }
}

@main struct MenuTest {
  @MainActor static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let suite = "ru.devxops.energy-dashboard.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { exit(1) }
    defer { defaults.removePersistentDomain(forName: suite) }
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
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let archiveDirectory = here.appendingPathComponent("fixtures")
    let archiveFixture = archiveDirectory.appendingPathComponent(
      "2026-01-01T00-00-00.000Z_12345678.csv")
    try Data("timestamp_utc,event,source,display,macos_pct,raw_pct,delta_pp,remaining_mah,raw_max_mah,design_mah,voltage_v,current_ma,instant_ma,power_w,temperature_c,external,charging,cycles,registry_unix,energy_wh,covered_s\n2026-01-01T00:00:00.000Z,start,battery,on,,,,,,,,,,,,,,,,,\n2026-01-01T00:01:00.000Z,stop,battery,on,,,,,,,,,,,,,,,,,\n".utf8).write(to: archiveFixture)
    let fakeLogin = FakeLoginService()
    let preferenceController = PreferencesController(
      preferences: preferences, loginService: fakeLogin,
      archiveDirectory: archiveDirectory)
    preferenceController.show()
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-172800)], ofItemAtPath: archiveFixture.path)
    var warned = false
    guard !preferenceController.setRetentionDays(1, confirmDeletion: { warned = $0.count == 1 && $0.bytes > 0; return false }),
      warned, preferences.retentionDays == 3650,
      preferenceController.setRetentionDays(1, confirmDeletion: { _ in true }),
      try HistoryRetention.policy(archiveDirectory)?.days == 1,
      FileManager.default.fileExists(atPath: archiveFixture.path) else { exit(1) }
    print("PASS: cancellation and exact approved policy")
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
    let controller = Dashboard(preferences: preferences)
    guard controller.directory.path == here.appendingPathComponent("fixtures").path else {
      print("FAIL: menu must use isolated fixtures"); exit(1)
    }
    controller.install()
    guard let item = controller.item, let menu = item.menu, item.isVisible,
      menu.item(at: 0)?.title == "Открыть дашборд",
      menu.items.contains(where: { $0.title == "Настройки…" }),
      NSApp.mainMenu?.items.first?.submenu?.items.contains(where: { $0.title == "Настройки…" }) == true
    else {
      print("FAIL: menu action")
      exit(1)
    }
    print("PASS: status item", menu.items.map { $0.title })
    guard let settingsItem = menu.items.first(where: { $0.title == "Настройки…" }) else { exit(1) }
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
    menu.performActionForItem(at: 0)
    guard let view = controller.page, let win = controller.window, win.isVisible else {
      print("FAIL: menu window")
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
    guard controller.feed != nil, controller.liveFeed != nil, controller.memoryTimer?.isValid == true,
      view.memory.stringValue.contains("МиБ") else { print("FAIL: active feeds and footprint"); exit(1) }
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
    win.close()
    guard controller.page == nil, controller.feed == nil, controller.liveFeed == nil,
      controller.memoryTimer == nil, controller.window == nil else {print("FAIL: release on close");exit(1)}
    controller.show()
    guard controller.page !== view, controller.feed != nil else { print("FAIL: reopen");exit(1) }
    controller.window?.close()
    print("PASS: close, fresh native view and feed on reopen")
    NSStatusBar.system.removeStatusItem(item)
    exit(0)
  }
}
