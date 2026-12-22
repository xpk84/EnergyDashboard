import AppKit
import Foundation

#if TRAY_TESTING
enum Storage {
  static let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
  static func prepare() throws {}
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
  }
  print("PASS: \(message)")
}

func runTrayTests() {
  L10n.language = "en"
  let appURL = URL(fileURLWithPath: "/Fixture/Applications/Energy Dashboard.app", isDirectory: true)
  let executable = appURL.appendingPathComponent("Contents/MacOS/EnergyAgent")
  expect(
    containingApplicationURL(for: executable) == appURL,
    "finds the exact application containing the agent executable")
  expect(
    containingApplicationURL(for: URL(fileURLWithPath: "/Fixture/EnergyAgent")) == nil,
    "rejects an executable outside an application bundle")

  expect(DashboardActions.live(applicationURL: appURL).applicationURL.path ==
    "/Fixture/Applications/Energy Dashboard.app/Contents/Helpers/Dashboard.app",
    "tray opens only the nested viewer")
  var opens: [(URL, [String])] = []
  var notifications = 0
  let dashboard = DashboardActions(
    applicationURL: appURL, dashboardIsRunning: { false },
    openApplication: { opens.append(($0, $1)) },
    notifySettings: { notifications += 1 })
  dashboard.openDashboard()
  expect(
    opens.count == 1 && opens[0].0 == appURL && opens[0].1.isEmpty,
    "dashboard action opens the exact containing application URL")

  opens.removeAll()
  dashboard.openSettings()
  expect(
    opens.count == 1 && opens[0].0 == appURL && opens[0].1 == ["--settings"]
      && notifications == 0,
    "settings starts a new dashboard with --settings when the GUI is absent")

  opens.removeAll()
  var activations = 0
  var logins = 0
  let running = DashboardActions(
    applicationURL: appURL, dashboardIsRunning: { true },
    openApplication: { opens.append(($0, $1)) },
    notifySettings: { notifications += 1 }, notifyDashboard: { activations += 1 },
    notifyLogin: { logins += 1 })
  running.openSettings()
  expect(
    opens.isEmpty && notifications == 1,
    "settings notifies an existing GUI without launching another application")
  running.openDashboard()
  expect(opens.isEmpty, "reopen routes to the existing viewer, never the agent or a duplicate")
  expect(activations == 1, "exactly one activation")
  running.openDashboard(atLogin: true)
  expect(activations == 1 && opens.isEmpty, "login does not force a manual activation of a running viewer")
  expect(logins == 1, "login has a dedicated viewer notification")

  let reading = Reading([
    "CurrentCapacity": 87, "Voltage": 12000, "InstantAmperage": -1250,
  ])
  let titles = AgentTray.readingTitles(
    reading: reading, temperatures: Temperatures(cpu: [50, 54]))
  expect(titles[0] == "Charge: 87 %", "formats charge in default English")
  expect(titles[1] == "Power: 15.0 W", "formats power in default English")
  let mains = Reading(["Voltage": 12000, "InstantAmperage": 0,
                       "PowerTelemetryData": ["SystemPowerIn": 18500]])
  expect(AgentTray.readingTitles(reading: mains, temperatures: Temperatures(), source: .ac)[1] == "Power: 18.5 W",
         "AC input is not the idle battery's zero flow")
  expect(titles[2] == "CPU: 52.0 °C", "formats CPU temperature in English")

  let missing = AgentTray.readingTitles(reading: Reading([:]), temperatures: Temperatures())
  expect(
    missing == ["Charge: —", "Power: —", "CPU: —"],
    "uses an em dash for unavailable readings")

  let app = NSApplication.shared
  _ = app.setActivationPolicy(.accessory)
  var dashboardClicks = 0
  var settingsClicks = 0
  let tray = AgentTray(
    actions: DashboardActions(
      applicationURL: appURL, dashboardIsRunning: { false },
      openApplication: { _, arguments in
        if arguments == ["--settings"] { settingsClicks += 1 } else { dashboardClicks += 1 }
      }, notifySettings: { settingsClicks += 10 }))
  expect(tray.statusItem.button?.image != nil, "installs a native energy status item image")
  expect(
    tray.menu.items.map(\.title) == [
      "Charge: —", "Power: —", "CPU: —", "", "Open Dashboard", "Settings…",
    ],
    "installs the default English tray menu")
  L10n.language = "ru"
  expect(
    tray.menu.items.map(\.title) == [
      "Заряд: —", "Мощность: —", "CPU: —", "", "Открыть Dashboard", "Настройки…",
    ],
    "switches the running tray to Russian")
  tray.menu.performActionForItem(at: 4)
  tray.menu.performActionForItem(at: 5)
  expect(dashboardClicks == 1 && settingsClicks == 1, "routes native menu actions")
  _ = tray.applicationShouldHandleReopen(app, hasVisibleWindows: false)
  expect(dashboardClicks == 2, "Finder reopen forwards to the viewer")
  NSStatusBar.system.removeStatusItem(tray.statusItem)
}
#endif
