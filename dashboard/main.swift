import AppKit

MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let dashboard = Dashboard()
  app.delegate = dashboard
  withExtendedLifetime(dashboard) { app.run() }
}
