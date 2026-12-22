import AppKit
import Darwin
import ServiceManagement

protocol LoginService {
  var status: SMAppService.Status? { get }
  @discardableResult func register() throws -> SMAppService.Status
  func startCollector()
  func unregister() throws
}

// Invoke only the enclosing main executable. Registering .mainApp from this
// nested process would register the viewer instead of the collector.
struct OuterLoginService: LoginService {
  enum Intent: String { case monitor, viewer }
  let intent: Intent
  static var outer: URL {
    Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }
  private func call(_ action: String) throws -> SMAppService.Status {
    let outer = Self.outer
    guard Startup.installed(outer) else { throw POSIXError(.EINVAL) }
    let child = Process()
    child.executableURL = outer.appendingPathComponent("Contents/MacOS/EnergyDashboardAgent")
    child.arguments = ["--startup", intent.rawValue + "-" + action]
    let pipe = Pipe()
    child.standardOutput = pipe
    let finished = DispatchSemaphore(value: 0)
    child.terminationHandler = { _ in finished.signal() }
    try child.run()
    guard finished.wait(timeout: .now() + 5) == .success else {
      if child.isRunning { child.terminate() }
      throw POSIXError(.ETIMEDOUT)
    }
    guard child.terminationStatus == 0,
      let data = try pipe.fileHandleForReading.readToEnd(),
      let raw = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
      let value = SMAppService.Status(rawValue: raw) else { throw POSIXError(.EIO) }
    return value
  }
  var status: SMAppService.Status? { try? call("status") }
  func register() throws -> SMAppService.Status { try call("on") }
  func startCollector() {
    guard intent == .monitor, Startup.installed(Self.outer) else { return }
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = ["--background"]
    config.activates = false
    NSWorkspace.shared.openApplication(at: Self.outer, configuration: config) { _, error in
      if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
    }
  }
  func unregister() throws {
    _ = try call("off")
    DistributedNotificationCenter.default().postNotificationName(
      Startup.changed, object: nil, userInfo: nil, deliverImmediately: true)
  }
}

final class DashboardPreferences {
  static let hiddenKey = "launchHidden"
  static let rememberZoomKey = "rememberZoom"
  static let zoomDegreeKey = "zoomDegree"
  static let retentionDaysKey = "retentionDays"

  let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    defaults.register(defaults: [
      Self.hiddenKey: false,
      Self.rememberZoomKey: false,
      Self.zoomDegreeKey: 1.0,
      Self.retentionDaysKey: 30,
    ])
  }

  var launchHidden: Bool {
    get { defaults.bool(forKey: Self.hiddenKey) }
    set { defaults.set(newValue, forKey: Self.hiddenKey) }
  }

  var rememberZoom: Bool {
    get { defaults.bool(forKey: Self.rememberZoomKey) }
    set { defaults.set(newValue, forKey: Self.rememberZoomKey) }
  }

  var zoomDegree: Double {
    get { max(1, min(100, defaults.double(forKey: Self.zoomDegreeKey))) }
    set { defaults.set(max(1, min(100, newValue)), forKey: Self.zoomDegreeKey) }
  }

  var retentionDays: Int {
    get { max(1, min(3650, defaults.integer(forKey: Self.retentionDaysKey))) }
    set { defaults.set(max(1, min(3650, newValue)), forKey: Self.retentionDaysKey) }
  }
}

// Registration controls the switch. Only a response from the live feed proves liveness.
struct MonitoringState {
  var status: SMAppService.Status?
  var connected: Bool?

  var requested: Bool { status == .enabled || status == .requiresApproval }
  var disabled: Bool { status == .notFound || status == .notRegistered }
  var label: String {
    if connected == true { return L10n.text("monitor.running") }
    if status == nil { return L10n.text("monitor.unknown") }
    if status == .requiresApproval { return L10n.text("monitor.pending") }
    if disabled { return L10n.text("monitor.stopped") }
    return L10n.text(connected == false ? "monitor.offline" : "monitor.checking")
  }
  var color: NSColor {
    if connected == true { return .systemGreen }
    if disabled { return .systemRed }
    return .systemOrange
  }
}

@MainActor
final class PreferencesController: NSObject {
  private let preferences: DashboardPreferences
  private let loginService: LoginService
  private let archiveDirectory: URL
  private var monitoring: NSSwitch!
  private var agentStatus: NSTextField!
  var onMonitoringRequested: (() -> Void)?
  var monitoringState = MonitoringState() { didSet { renderMonitoring() } }
  private var autoStart: NSSwitch!
  private var lastAutoStart: NSControl.StateValue = .off
  private var hidden: NSSwitch!
  private var remember: NSSwitch!
  private var language: NSPopUpButton!
  private var retention: NSStepper!
  private var retentionValue: NSTextField!
  private var archiveLabel: NSTextField!
  private var errorLabel: NSTextField!
  private var windowLanguage: String?
  var window: NSWindow?
  var onRememberZoomChanged: ((Bool, Double) -> Void)?
  var onLanguageChanged: ((String) -> Void)?
  var errorMessage: String { errorLabel?.stringValue ?? "" }
  var retentionSummary: String { archiveLabel?.stringValue ?? "" }

  func showOperationError(_ message: String) {
    if window == nil { buildWindow() }
    errorLabel.stringValue = message
  }

  func setRetentionDays(_ days: Int, confirmDeletion: (HistoryRetentionResult) -> Bool) -> Bool {
    let proposed = HistoryRetention.boundedDays(days)
    do {
      let previous = try HistoryRetention.policy(archiveDirectory)
      let preview = try HistoryRetention.preview(directory: archiveDirectory, days: proposed)
      if preview.count > 0 && !confirmDeletion(preview) { return false }
      let policy = HistoryRetention.Policy(days: proposed, approved: preview, id: UUID())
      try HistoryRetention.locked(archiveDirectory) {
        guard try HistoryRetention.policy(archiveDirectory) == previous,
          try HistoryRetention.preview(directory: archiveDirectory, days: proposed) == preview
        else { throw POSIXError(.EAGAIN) }
        let data = try JSONEncoder().encode(policy)
        guard data.count <= 4194304 else { throw POSIXError(.EFBIG) }
        try data.write(to: archiveDirectory.appendingPathComponent(HistoryRetention.config), options: .atomic)
      }
      preferences.retentionDays = proposed
      refresh()
      return true
    } catch {
      showOperationError(L10n.text("settings.error.archiveChanged"))
      return false
    }
  }

  static func shouldShowDashboard(loginLaunch: Bool, launchHidden: Bool) -> Bool {
    !(loginLaunch && launchHidden)
  }

  init(
    preferences: DashboardPreferences, loginService: LoginService = OuterLoginService(intent: .viewer),
    archiveDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("work/tools/battery-monitor/data", isDirectory: true)
  ) {
    self.preferences = preferences
    self.loginService = loginService
    self.archiveDirectory = archiveDirectory
  }

  func show() {
    if window == nil { buildWindow() }
    else if windowLanguage != L10n.language { rebuildWindow() }
    refresh()
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  private func buildWindow() {
    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 570, height: 495),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    win.title = L10n.text("settings.title")
    win.isReleasedWhenClosed = false
    win.appearance = NSAppearance(named: .darkAqua)
    win.center()

    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.edgeInsets = NSEdgeInsets(top: 18, left: 28, bottom: 18, right: 28)
    stack.translatesAutoresizingMaskIntoConstraints = false
    win.contentView!.addSubview(stack)

    let heading = NSTextField(labelWithString: L10n.text("settings.general"))
    heading.font = .systemFont(ofSize: 17, weight: .semibold)
    stack.addArrangedSubview(heading)
    stack.addArrangedSubview(label(L10n.text("settings.general.detail"), secondary: true))

    language = NSPopUpButton(frame: .zero, pullsDown: false)
    for available in L10n.languages {
      language.addItem(withTitle: available.name)
      language.lastItem?.representedObject = available.identifier
    }
    if let selected = language.itemArray.first(where: {
      ($0.representedObject as? String) == L10n.language
    }) {
      language.select(selected)
    }
    language.target = self
    language.action = #selector(changeLanguage)
    language.toolTip = L10n.text("settings.language.detail")
    language.setAccessibilityLabel(L10n.text("settings.language"))
    language.widthAnchor.constraint(equalToConstant: 170).isActive = true
    stack.addArrangedSubview(row(
      title: L10n.text("settings.language"), detail: L10n.text("settings.language.detail"),
      control: language))

    monitoring = toggle(L10n.text("dashboard.monitoring.title"), action: #selector(toggleMonitoring))
    agentStatus = label("", secondary: true)
    stack.addArrangedSubview(row(title: L10n.text("dashboard.monitoring.title"),
                                 detail: agentStatus, control: monitoring))
    renderMonitoring()

    autoStart = toggle(L10n.text("settings.autostart"), action: #selector(toggleAutoStart))
    stack.addArrangedSubview(row(
      title: autoStart.toolTip ?? "", detail: L10n.text("settings.autostart.detail"),
      control: autoStart))
    hidden = toggle(L10n.text("settings.launchHidden"), action: #selector(toggleHidden))
    stack.addArrangedSubview(row(
      title: hidden.toolTip ?? "", detail: L10n.text("settings.launchHidden.detail"),
      control: hidden, indent: 14))
    remember = toggle(L10n.text("settings.rememberZoom"), action: #selector(toggleRemember))
    stack.addArrangedSubview(row(
      title: remember.toolTip ?? "", detail: L10n.text("settings.rememberZoom.detail"),
      control: remember))

    let history = NSTextField(labelWithString: L10n.text("settings.history"))
    history.font = .systemFont(ofSize: 16, weight: .semibold)
    stack.addArrangedSubview(history)
    retentionValue = NSTextField(labelWithString: formatDays(30))
    retentionValue.alignment = .right
    retentionValue.widthAnchor.constraint(equalToConstant: 70).isActive = true
    retention = NSStepper()
    retention.minValue = 1
    retention.maxValue = 3650
    retention.increment = 1
    retention.valueWraps = false
    retention.autorepeat = false
    retention.target = self
    retention.action = #selector(changeRetention)
    retention.toolTip = L10n.text("settings.retention.stepper.tooltip")
    retention.setAccessibilityLabel(L10n.text("settings.retention.label"))
    let controls = NSStackView(views: [retentionValue, retention])
    controls.orientation = .horizontal
    controls.alignment = .centerY
    let retentionRow = NSStackView(views: [label(L10n.text("settings.retention.label")), NSView(), controls])
    retentionRow.orientation = .horizontal
    retentionRow.alignment = .centerY
    retentionRow.widthAnchor.constraint(equalToConstant: 514).isActive = true
    stack.addArrangedSubview(retentionRow)
    archiveLabel = label("", secondary: true)
    stack.addArrangedSubview(archiveLabel)
    stack.addArrangedSubview(label(L10n.text("settings.retention.ramExclusion"), secondary: true))

    errorLabel = label("", secondary: true)
    errorLabel.textColor = .systemRed
    errorLabel.maximumNumberOfLines = 2
    stack.addArrangedSubview(errorLabel)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: win.contentView!.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: win.contentView!.trailingAnchor),
      stack.topAnchor.constraint(equalTo: win.contentView!.topAnchor),
      stack.bottomAnchor.constraint(equalTo: win.contentView!.bottomAnchor),
    ])
    window = win
    windowLanguage = L10n.language
  }

  private func rebuildWindow() {
    let oldWindow = window
    let wasVisible = oldWindow?.isVisible == true
    let origin = oldWindow?.frame.origin
    oldWindow?.orderOut(nil)
    window = nil
    buildWindow()
    if let origin { window?.setFrameOrigin(origin) }
    refresh()
    if wasVisible { window?.makeKeyAndOrderFront(nil) }
  }

  private func label(_ text: String, secondary: Bool = false) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)
    if secondary { field.textColor = .secondaryLabelColor; field.font = .systemFont(ofSize: 12) }
    return field
  }

  private func toggle(_ title: String, action: Selector) -> NSSwitch {
    let control = NSSwitch()
    control.target = self
    control.action = action
    control.toolTip = title
    control.setAccessibilityLabel(title)
    return control
  }

  private func row(title: String, detail: String, control: NSView, indent: CGFloat = 0) -> NSView {
    row(title: title, detail: label(detail, secondary: true), control: control, indent: indent)
  }

  private func row(title: String, detail: NSTextField, control: NSView, indent: CGFloat = 0) -> NSView {
    let copy = NSStackView(views: [label(title), detail])
    copy.orientation = .vertical
    copy.alignment = .leading
    copy.spacing = 2
    let row = NSStackView(views: [copy, NSView(), control])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 12
    row.edgeInsets.left = indent
    row.widthAnchor.constraint(equalToConstant: 514).isActive = true
    row.heightAnchor.constraint(equalToConstant: 43).isActive = true
    return row
  }

  func refresh() {
    if let policy = try? HistoryRetention.policy(archiveDirectory) { preferences.retentionDays = policy.days }
    let status = loginService.status
    if let status { lastAutoStart = status == .enabled || status == .requiresApproval ? .on : .off }
    autoStart.state = lastAutoStart
    autoStart.isEnabled = status != nil
    hidden.isEnabled = status != nil && lastAutoStart == .on
    hidden.state = lastAutoStart == .on && preferences.launchHidden ? .on : .off
    remember.state = preferences.rememberZoom ? .on : .off
    retention.integerValue = preferences.retentionDays
    retentionValue.stringValue = formatDays(preferences.retentionDays)
    refreshArchiveSummary()
    switch status {
    case nil:
      errorLabel.stringValue = L10n.text("settings.error.autostartUnavailable")
    case .requiresApproval:
      errorLabel.stringValue = L10n.text("settings.error.autostartApproval")
    case .notFound:
      errorLabel.stringValue = ""
    default:
      errorLabel.stringValue = ""
    }
  }

  private func renderMonitoring() {
    guard let monitoring else { return }
    monitoring.state = monitoringState.requested ? .on : .off
    monitoring.isEnabled = monitoringState.status != nil && onMonitoringRequested != nil
    agentStatus.stringValue = monitoringState.label
    agentStatus.textColor = monitoringState.color
    monitoring.setAccessibilityHelp(monitoringState.label)
  }

  @objc private func toggleMonitoring() {
    // Do not anticipate consent or a successful registration.
    renderMonitoring()
    onMonitoringRequested?()
  }

  @objc private func toggleAutoStart() {
    setAutoStart(autoStart.state == .on)
  }

  func setAutoStart(_ enabled: Bool) {
    var operationError: String?
    do {
      if enabled { try loginService.register() } else { try loginService.unregister() }
      if !enabled { preferences.launchHidden = false }
    } catch {
      operationError = error.localizedDescription
    }
    refresh()
    if let operationError { errorLabel.stringValue = operationError }
  }

  @objc private func toggleHidden() {
    preferences.launchHidden = hidden.state == .on
  }

  @objc private func toggleRemember() {
    preferences.rememberZoom = remember.state == .on
    if !preferences.rememberZoom { preferences.zoomDegree = 1 }
    onRememberZoomChanged?(preferences.rememberZoom, preferences.zoomDegree)
  }

  @objc private func changeLanguage() {
    guard let identifier = language.selectedItem?.representedObject as? String else { return }
    setLanguage(identifier)
  }

  func setLanguage(_ identifier: String) {
    guard L10n.languages.contains(where: { $0.identifier == identifier }),
      identifier != L10n.language else { return }
    L10n.language = identifier
    let selected = L10n.language
    rebuildWindow()
    onLanguageChanged?(selected)
  }

  @objc private func changeRetention() {
    let proposed = max(1, min(3650, retention.integerValue))
    let accepted = setRetentionDays(proposed) { preview in
      let alert = NSAlert()
      alert.messageText = L10n.text("settings.retention.delete.title")
      alert.informativeText = L10n.format(
        "settings.retention.delete.detail", formatCount(preview.count, stem: "settings.closedSessions"),
        formatBytes(preview.bytes))
      alert.alertStyle = .warning
      alert.addButton(withTitle: L10n.text("common.cancel"))
      alert.addButton(withTitle: L10n.text("common.delete")).hasDestructiveAction = true
      return alert.runModal() == .alertSecondButtonReturn
    }
    guard accepted else {
      retention.integerValue = preferences.retentionDays
      retentionValue.stringValue = formatDays(preferences.retentionDays)
      return
    }
    retentionValue.stringValue = formatDays(preferences.retentionDays)
    refreshArchiveSummary()
    DispatchQueue.main.asyncAfter(deadline: .now() + 11) { [weak self] in
      if self?.window?.isVisible == true { self?.refreshArchiveSummary() }
    }
  }

  private func refreshArchiveSummary() {
    guard let current = try? HistoryRetention.preview(directory: archiveDirectory, days: nil),
      let old = try? HistoryRetention.preview(directory: archiveDirectory, days: preferences.retentionDays)
    else { archiveLabel.stringValue = L10n.text("settings.archive.unavailable"); return }
    archiveLabel.stringValue = L10n.format(
      "settings.archive.summary", formatCount(current.count, stem: "settings.sessions"),
      formatBytes(current.bytes), formatCount(old.count, stem: "settings.sessions"),
      formatBytes(old.bytes))
  }

  private func formatDays(_ days: Int) -> String {
    L10n.plural("settings.retention.days", count: days)
  }

  private func formatCount(_ count: Int, stem: String) -> String {
    L10n.plural(stem, count: count)
  }

  private func formatInteger(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.locale = L10n.locale
    formatter.numberStyle = .decimal
    formatter.maximumFractionDigits = 0
    return formatter.string(from: NSNumber(value: value)) ?? String(value)
  }

  private func formatBytes(_ bytes: UInt64) -> String {
    let value = Double(bytes)
    let units: [(threshold: Double, divisor: Double, key: String)] = [
      (1_099_511_627_776, 1_099_511_627_776, "common.bytes.tebibytes"),
      (1_073_741_824, 1_073_741_824, "common.bytes.gibibytes"),
      (1_048_576, 1_048_576, "common.bytes.mebibytes"),
      (1_024, 1_024, "common.bytes.kibibytes"),
    ]
    if let unit = units.first(where: { value >= $0.threshold }) {
      return L10n.format(unit.key, value / unit.divisor)
    }
    return L10n.format("common.bytes.bytes", formatInteger(Int(bytes)))
  }
}
