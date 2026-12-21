import AppKit

@MainActor final class BalanceTabs: NSControl {
  private let buttons = ["Сейчас", "История"].map { NSButton(title: $0, target: nil, action: nil) }
  var selectedSegment = 0 { didSet { refresh() } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    for (index, button) in buttons.enumerated() {
      button.tag = index
      button.isBordered = false
      button.bezelStyle = .inline
      button.font = .systemFont(ofSize: 12, weight: .medium)
      button.target = self
      button.action = #selector(choose(_:))
      addSubview(button)
    }
    refresh()
  }
  required init?(coder: NSCoder) { nil }
  @objc private func choose(_ sender: NSButton) {
    selectedSegment = sender.tag
    sendAction(action, to: target)
  }
  private func refresh() {
    for button in buttons {
      let active = button.tag == selectedSegment
      button.contentTintColor = active ? .systemBlue : .secondaryLabelColor
      button.setAccessibilityValue(active ? "Выбрано" : "")
    }
    needsDisplay = true
  }
  override func layout() {
    super.layout()
    for button in buttons {
      button.frame = NSRect(x: 20 + 76 * button.tag, y: 2, width: 70, height: 24)
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.separatorColor.setFill()
    NSRect(x: 0, y: 3, width: 1, height: 22).fill()
    NSColor.systemBlue.setFill()
    NSRect(x: 24 + 76 * selectedSegment, y: 0, width: 62, height: 2).fill()
  }
}

@MainActor final class DashboardView: NSView {
  let archive = EDArchive(frame: .zero)
  let live = EDLive(frame: .zero)
  let tabs = NSSegmentedControl(labels: ["Разряд", "Заряд", "Энергобаланс"], trackingMode: .selectOne, target: nil, action: nil)
  let balance = BalanceTabs(frame: .zero)
  let settings = NSButton(title: "⚙ Настройки", target: nil, action: nil)
  let reset = NSButton(title: "Сбросить", target: nil, action: nil)
  private let minus = NSButton(title: "−", target: nil, action: nil)
  private let plus = NSButton(title: "+", target: nil, action: nil)
  private let scale = NSTextField(labelWithString: "×1")
  private let status = NSTextField(labelWithString: "")
  let memory = NSTextField(labelWithString: "Размер программы в RAM: —")
  let versions = NSTextField(labelWithString: "")
  private let preferences: DashboardPreferences
  private var archiveText = "Локальный архив"
  private var liveText = "Локальный агент · 24 часа в RAM"
  private var agent = "—"
  private var agentPID: pid_t?
  private var automatic = true
  private var charts: EDCharts { live.isHidden ? archive.charts : live.charts }
  override var isFlipped: Bool { true }

  init(frame: NSRect, preferences: DashboardPreferences) {
    self.preferences = preferences
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1).cgColor
    for view: NSView in [archive, live, tabs, balance, minus, scale, plus, reset, settings, status, memory, versions] {
      addSubview(view)
    }
    for control: NSControl in [tabs, balance, minus, plus, reset, settings] {
      control.target = self
      control.controlSize = .small
      control.font = .systemFont(ofSize: 12, weight: .medium)
    }
    for label in [status, memory, versions, scale] {
      label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
    }
    scale.alignment = .center
    tabs.action = #selector(switchTab)
    balance.action = #selector(switchBalance)
    minus.action = #selector(less)
    plus.action = #selector(more)
    reset.action = #selector(resetScale)
    tabs.selectedSegment = 0
    balance.selectedSegment = 0
    archive.onManualSelection = { [weak self] manual in self?.automatic = !manual }
    archive.onStatus = { [weak self] text in self?.archiveText = text; self?.updateStatus() }
    live.onStatus = { [weak self] text in self?.liveText = text; self?.updateStatus() }
    for plot in [archive.charts, live.charts] {
      plot.onZoom = { [weak self] value in
        guard let self, value.isFinite else { return }
        if self.preferences.rememberZoom { self.preferences.zoomDegree = value }
        self.updateScale(value)
      }
    }
    activate()
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    let width = bounds.width
    tabs.frame = NSRect(x: 12, y: 10, width: 254, height: 28)
    balance.frame = NSRect(x: tabs.frame.maxX+24, y: 10, width: 170, height: 28)
    var right = width-10
    for (control, size) in [(settings as NSControl, 108), (reset, 80), (plus, 32), (scale, 50), (minus, 32)] {
      right -= CGFloat(size)
      control.frame = NSRect(x: right, y: control === scale ? 16 : 10, width: CGFloat(size), height: control === scale ? 17 : 28)
      right -= 5
    }
    let pane = NSRect(x: 0, y: 48, width: width, height: max(0,bounds.height-74))
    archive.frame = pane
    live.frame = pane
    right = width-12
    for field in [versions, memory] {
      let w = ceil(field.intrinsicContentSize.width)+4
      field.frame = NSRect(x: right-w, y: bounds.height-21, width: w, height: 17)
      right -= w+18
    }
    status.frame = NSRect(x: 12, y: bounds.height-21, width: max(0,right-12), height: 17)
  }

  func history(_ changes: [[String:String]], _ removed: [String], _ errors: Int, _ battery: Bool) {
    archive.apply(changes: changes, removed: removed, errors: errors, battery: battery)
    if automatic && (archive.preferredMode != tabs.selectedSegment || !live.isHidden) {
      tabs.selectedSegment = archive.preferredMode
      if archive.preferredMode == 2 { balance.selectedSegment = 1 }
      activate()
    }
    updateScale(charts.degree)
  }
  func receive(_ batch: LiveFeedBatch) {
    // The last pre-SemVer collector identifies itself as 2.3.
    let version = batch.agentVersion == "2.3" ? "0.2.3" : batch.agentVersion
    agent = batch.connected ? (version ?? "—") : "нет связи"
    let pid = batch.connected ? batch.agentPID : nil
    if pid != agentPID {
      agentPID = pid
      sampleMemory()
    }
    if batch.connected && (batch.reset || !batch.samples.isEmpty) { live.apply(batch) }
    updateStatus()
  }
  func sampleMemory() {
    showMemory(dashboard: ApplicationMemorySampler.physicalFootprint(),
               agent: ApplicationMemorySampler.agentFootprint(agentPID))
  }
  func showMemory(dashboard: UInt64, agent: UInt64) {
    func detail(_ bytes: UInt64) -> String {
      guard bytes > 0 else { return "—" }
      return String(format: "%.2f МиБ", locale: Locale(identifier: "ru_RU"), Double(bytes) / 1048576)
    }
    let total = dashboard > 0 && agent > 0 ? dashboard + agent : 0
    let shown = total > 0 ? total : dashboard
    var value = shown > 0 ? "\(Int((Double(shown) / 1048576).rounded())) МиБ" : "—"
    if dashboard > 0 && agent == 0 { value += " (только Dashboard)" }
    memory.stringValue = "Размер программы в RAM: \(value)"
    memory.toolTip = "Dashboard: \(detail(dashboard))\nAgent: \(detail(agent))\nВсего: \(detail(total))"
    needsLayout = true
  }
  private func updateStatus() {
    status.stringValue = live.isHidden ? archiveText : liveText
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    let text = "Dashboard \(version) · Агент \(agent)"
    if versions.stringValue != text { versions.stringValue = text; needsLayout = true }
  }
  private func updateScale(_ value: Double) {
    scale.stringValue = String(format: "×%.2g",value)
    reset.isEnabled = value > 1.0001
  }
  func applyPreferences() {
    let degree = preferences.rememberZoom ? preferences.zoomDegree : 1
    archive.charts.restore(degree: degree)
    live.charts.restore(degree: degree)
    updateScale(charts.degree)
  }
  private func activate() {
    balance.isHidden = tabs.selectedSegment != 2
    live.isHidden = balance.isHidden || balance.selectedSegment != 0
    archive.isHidden = !live.isHidden
    if live.isHidden { archive.show(mode: tabs.selectedSegment) }
    applyPreferences()
    updateStatus()
    needsLayout = true
  }
  @objc func switchTab() {
    automatic = false
    if tabs.selectedSegment == 2 { balance.selectedSegment = 0 }
    activate()
  }
  @objc func switchBalance() { automatic = false; activate() }
  @objc private func more() { charts.zoom(by: 1.5) }
  @objc private func less() { charts.zoom(by: 1/1.5) }
  @objc private func resetScale() { charts.resetZoom() }
}
