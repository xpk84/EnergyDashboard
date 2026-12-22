import AppKit

MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(Dashboard.activationPolicy)
  guard let defaults = UserDefaults(suiteName: Startup.identifier) else { exit(78) }
  L10n.configure(defaults: defaults)
  let dashboard = Dashboard(preferences: DashboardPreferences(defaults: defaults))
  app.delegate = dashboard
  withExtendedLifetime(dashboard) { app.run() }
}
