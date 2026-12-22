import AppKit

private enum EDLivePalette {
  static let background = NSColor(calibratedRed: 0.067, green: 0.078, blue: 0.098, alpha: 1)
  static let surface = NSColor(calibratedRed: 0.063, green: 0.075, blue: 0.094, alpha: 1)
  static let line = NSColor(calibratedRed: 0.188, green: 0.212, blue: 0.239, alpha: 1)
  static let muted = NSColor(calibratedRed: 0.64, green: 0.69, blue: 0.75, alpha: 1)
  static let orange = NSColor(calibratedRed: 1, green: 0.65, blue: 0.38, alpha: 1)
  static let green = NSColor(calibratedRed: 0.30, green: 0.87, blue: 0.67, alpha: 1)
  static let pink = NSColor(calibratedRed: 1, green: 0.52, blue: 0.60, alpha: 1)
  static let cyan = NSColor(calibratedRed: 0.32, green: 0.87, blue: 0.92, alpha: 1)
}

private final class EDLiveDivider: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = EDLivePalette.line.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

private final class EDLiveKPI: NSView {
  let name = NSTextField(labelWithString: "")
  let value = NSTextField(labelWithString: L10n.text("live.value.unavailable"))
  let detail = NSTextField(labelWithString: "")

  init(name: String, color: NSColor, divided: Bool) {
    super.init(frame: .zero)
    wantsLayer = true
    self.name.stringValue = name
    self.name.font = .systemFont(ofSize: 11)
    self.name.textColor = EDLivePalette.muted
    value.font = .monospacedDigitSystemFont(ofSize: 18, weight: .medium)
    value.textColor = color
    value.lineBreakMode = .byTruncatingTail
    detail.font = .systemFont(ofSize: 10)
    detail.textColor = EDLivePalette.muted
    let stack = NSStackView(views: [self.name, value, detail])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    if divided {
      let separator = EDLiveDivider()
      separator.translatesAutoresizingMaskIntoConstraints = false
      addSubview(separator)
      NSLayoutConstraint.activate([
        separator.leadingAnchor.constraint(equalTo: leadingAnchor),
        separator.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        separator.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        separator.widthAnchor.constraint(equalToConstant: 1),
      ])
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

private final class EDProcessLabel {
  let pid: Int32
  let startIdentity: UInt64
  let displayName: String

  init(_ process: TelemetryWireProcess) {
    pid = process.pid
    startIdentity = process.startIdentity
    displayName = String(process.displayName.unicodeScalars.prefix(256))
  }
}

struct EDLiveProcessProjection {
  fileprivate let label: EDProcessLabel
  var pid: Int32 { label.pid }
  var displayName: String { label.displayName }
  let cpuPercent: Double
  let residentBytes: UInt64
}

private struct EDLivePoint {
  let sequence: UInt64
  let milliseconds: Int64
  let powerState: TelemetryWirePowerState
  let inputWatts: Double?
  let batteryWatts: Double?
  let batteryC: Double?
  let cpuC: Double?
  let gapBeforeNanoseconds: UInt64
  let processes: [EDLiveProcessProjection]
}

private final class EDLiveProcessScrollView: NSScrollView {
  override func layout() {
    super.layout()
    guard let table = documentView as? NSTableView,
      let nameColumn = table.tableColumns.first
    else { return }
    let visibleWidth = documentVisibleRect.width
    guard visibleWidth > 0 else { return }
    let lastColumn = table.tableColumns.count - 1
    let occupiedWidth = table.rect(ofColumn: lastColumn).maxX
    nameColumn.width = max(nameColumn.minWidth, nameColumn.width + visibleWidth - occupiedWidth)
    table.setFrameSize(NSSize(width: visibleWidth, height: table.frame.height))
  }
}

@MainActor
final class EDLive: NSView, NSTableViewDataSource, NSTableViewDelegate {
  static let maximumSamples = 8_640
  static let maximumProcesses = 60
  static var footerStatus: String { L10n.text("live.footer.status") }

  let charts = EDCharts(frame: .zero)
  let kpiStrip = NSStackView()
  let processTable = NSTableView()
  private let processScroll = EDLiveProcessScrollView()
  private let emptyLabel = NSTextField(labelWithString: L10n.text("live.empty.waiting"))
  private let processPanel = NSView()
  private let processPlaceholder = NSTextField(labelWithString: L10n.text("live.processes.title"))
  private let timeLabel = NSTextField(labelWithString: "")
  private let content = NSView()
  private let kpis: [EDLiveKPI]
  private var generation: UInt64?
  private var points: [EDLivePoint] = []
  private var labels: [Int32: EDProcessLabel] = [:]
  private var displayedProcesses: [EDLiveProcessProjection] = []
  private var selectedKey: (sequence: UInt64, milliseconds: Int64)?
  private var pendingRefresh = false
  private var staged: [EDLivePoint] = []
  private var deferredRefresh: DispatchWorkItem?
  private enum SortMetric { case cpu, ram }
  private var sortMetric = SortMetric.cpu
  private var sortAscending = false

  var onStatus: ((String) -> Void)? {
    didSet { onStatus?(Self.footerStatus) }
  }
  var sampleCount: Int { points.count }
  var selectedSequence: UInt64? { selectedPoint?.sequence }
  var kpiValues: [String] { kpis.map { $0.value.stringValue } }
  var kpiDetails: [String] { kpis.map { $0.detail.stringValue } }

  override init(frame frameRect: NSRect) {
    kpis = [
      EDLiveKPI(name: L10n.text("live.kpi.input"), color: EDLivePalette.orange, divided: false),
      EDLiveKPI(name: L10n.text("live.kpi.battery"), color: EDLivePalette.green, divided: true),
      EDLiveKPI(name: L10n.text("live.kpi.cpuTemperature"), color: EDLivePalette.pink, divided: true),
      EDLiveKPI(name: L10n.text("live.kpi.processes"), color: .labelColor, divided: true),
    ]
    super.init(frame: frameRect)
    buildView()
    charts.onCursor = { [weak self] index in self?.select(index: index, pinned: true) }
    showEmptyState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func showLiveAvailability(_ available: Bool) {
    emptyLabel.stringValue = L10n.text(available ? "live.empty.waiting" : "live.empty.offline")
  }

  func apply(_ batch: LiveFeedBatch) {
    let mustReset = batch.reset || generation != batch.generation
    if mustReset {
      deferredRefresh?.cancel()
      deferredRefresh = nil
      staged.removeAll(keepingCapacity: true)
      labels.removeAll(keepingCapacity: true)
      points.removeAll(keepingCapacity: true)
      selectedKey = nil
    }
    generation = batch.generation
    let incoming = batch.samples.map(project)
    // Keep the displayed array and its chart indices together while catching up.
    // Show reset immediately, then flush periodically even if the socket stalls.
    if batch.hasMore && !mustReset && staged.count + incoming.count < Self.maximumSamples {
      staged.append(contentsOf: incoming)
      if deferredRefresh == nil {
        let work = DispatchWorkItem { [weak self] in self?.flush([]) }
        deferredRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
      }
      return
    }
    flush(incoming)
  }

  private func flush(_ incoming: [EDLivePoint]) {
    deferredRefresh?.cancel()
    deferredRefresh = nil
    merge(staged)
    staged.removeAll(keepingCapacity: true)
    merge(incoming)
    if let selectedKey,
      !points.contains(where: {
        $0.sequence == selectedKey.sequence && $0.milliseconds == selectedKey.milliseconds
      })
    {
      self.selectedKey = nil
    }
    scheduleRefresh()
  }

  private func label(for process: TelemetryWireProcess) -> EDProcessLabel {
    if let current = labels[process.pid], current.startIdentity == process.startIdentity,
       current.displayName.utf8.elementsEqual(process.displayName.utf8) { return current }
    // The lookup cache is disposable; older readings retain their original labels.
    if labels.count >= 4_096 { labels.removeAll(keepingCapacity: true) }
    let next = EDProcessLabel(process)
    labels[process.pid] = next
    return next
  }

  private func project(_ item: TelemetryWireSequencedSample) -> EDLivePoint {
    let sample = item.sample
    let projectedProcesses = sample.processes.prefix(Self.maximumProcesses).map { process in
      EDLiveProcessProjection(
        label: label(for: process),
        cpuPercent: process.cpuPercent.isFinite ? process.cpuPercent : 0,
        residentBytes: process.residentBytes)
    }
    return EDLivePoint(
      sequence: item.sequence,
      milliseconds: sample.wallTimeUnixMilliseconds,
      powerState: sample.power.state,
      inputWatts: finite(sample.power.watts),
      batteryWatts: finite(sample.batteryPowerWatts),
      batteryC: finite(sample.temperatures.batteryC),
      cpuC: finite(sample.temperatures.cpuC),
      gapBeforeNanoseconds: sample.gapBeforeNanoseconds,
      processes: projectedProcesses)
  }

  private func finite(_ value: Double?) -> Double? {
    guard let value, value.isFinite else { return nil }
    return value
  }

  private func merge(_ incoming: [EDLivePoint]) {
    guard !incoming.isEmpty else { return }
    if let last = points.last, incoming.first?.sequence ?? 0 > last.sequence {
      points.append(contentsOf: incoming)
    } else if points.isEmpty {
      points = incoming
    } else {
      var bySequence = Dictionary(uniqueKeysWithValues: points.map { ($0.sequence, $0) })
      for point in incoming { bySequence[point.sequence] = point }
      points = bySequence.values.sorted { $0.sequence < $1.sequence }
    }
    if points.count > Self.maximumSamples {
      points.removeFirst(points.count - Self.maximumSamples)
    }
  }

  private func scheduleRefresh() {
    guard !pendingRefresh else { return }
    pendingRefresh = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.pendingRefresh = false
      self.refresh()
    }
  }

  private func refresh() {
    guard !points.isEmpty else {
      showEmptyState()
      charts.display(key: chartKey, times: [], groups: [], plots: [])
      onStatus?(Self.footerStatus)
      return
    }
    kpiStrip.isHidden = false
    content.isHidden = false
    emptyLabel.isHidden = true
    displayCharts()
    if selectedKey == nil { select(index: points.count - 1, pinned: false) }
    else if let index = selectedIndex { select(index: index, pinned: true) }
    onStatus?(Self.footerStatus)
  }

  private var chartKey: String { "live:\(generation ?? 0)" }

  private func displayCharts() {
    var group = 0
    var groups = [Int]()
    groups.reserveCapacity(points.count)
    for (index, point) in points.enumerated() {
      if index > 0 && (point.gapBeforeNanoseconds > 0 || point.powerState == .reset) {
        group += 1
      }
      groups.append(group)
    }
    let times = points.map { Double($0.milliseconds) / 1_000 }
    let input = points.map { point -> Double? in
      point.powerState == .fresh || point.powerState == .reset ? point.inputWatts : nil
    }
    var battery = EDLine(
      name: L10n.text("live.chart.line.batteryPower"), color: EDLivePalette.green,
      values: points.map(\.batteryWatts))
    battery.dashed = true
    var batteryTemperature = EDLine(
      name: L10n.text("live.chart.line.batteryTemperature"), color: EDLivePalette.cyan,
      values: points.map(\.batteryC))
    batteryTemperature.dashed = true
    charts.display(
      key: chartKey,
      times: times,
      groups: groups,
      plots: [
        EDPlot(
          title: L10n.text("live.chart.power.title"),
          lines: [
            EDLine(name: L10n.text("live.chart.line.macBookInput"), color: EDLivePalette.orange, values: input),
            battery,
          ]),
        EDPlot(
          title: L10n.text("live.chart.temperature.title"),
          lines: [
            batteryTemperature,
            EDLine(name: L10n.text("live.chart.line.cpu"), color: EDLivePalette.pink, values: points.map(\.cpuC)),
          ]),
      ])
  }

  private var selectedIndex: Int? {
    guard let selectedKey else { return nil }
    return points.firstIndex {
      $0.sequence == selectedKey.sequence && $0.milliseconds == selectedKey.milliseconds
    }
  }

  private var selectedPoint: EDLivePoint? {
    if let selectedIndex { return points[selectedIndex] }
    return points.last
  }

  private func select(index: Int, pinned: Bool) {
    guard points.indices.contains(index) else { return }
    let point = points[index]
    selectedKey = pinned ? (point.sequence, point.milliseconds) : nil
    updateKPI(point)
    timeLabel.stringValue = Self.clock(point.milliseconds)
    displayedProcesses = ranked(point.processes)
    processTable.reloadData()
  }

  private func ranked(_ rows: [EDLiveProcessProjection]) -> [EDLiveProcessProjection] {
    let sorted = rows.sorted { left, right in
      if sortMetric == .ram {
        if left.residentBytes != right.residentBytes { return left.residentBytes > right.residentBytes }
      } else if left.cpuPercent != right.cpuPercent {
        return left.cpuPercent > right.cpuPercent
      }
      return left.pid < right.pid
    }
    let top = Array(sorted.prefix(30))
    return sortAscending ? top.reversed() : top
  }

  func numberOfRows(in tableView: NSTableView) -> Int { displayedProcesses.count }

  func tableView(
    _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
  ) -> NSView? {
    guard displayedProcesses.indices.contains(row), let tableColumn else { return nil }
    let process = displayedProcesses[row]
    let identifier = tableColumn.identifier
    let field = NSTextField(labelWithString: "")
    field.identifier = identifier
    field.lineBreakMode = .byTruncatingTail
    field.font = identifier.rawValue == "name"
      ? .systemFont(ofSize: 11)
      : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    switch identifier.rawValue {
    case "name": field.stringValue = process.displayName
    case "cpu":
      field.stringValue = Self.decimal(process.cpuPercent, digits: 1)
      field.textColor = EDLivePalette.green
    case "ram":
      field.stringValue = Self.decimal(
        Double(process.residentBytes) / 1_048_576, digits: 0)
    case "pid": field.stringValue = String(process.pid)
    default: return nil
    }
    return field
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard let order = tableView.sortDescriptors.first else { return }
    // AppKit remembers secondary descriptors. A newly selected metric
    // always starts at its largest value; only repeat clicks reverse it.
    if tableView.sortDescriptors.count > 1 {
      tableView.sortDescriptors = [NSSortDescriptor(key: order.key, ascending: false)]
      return
    }
    sortMetric = order.key == "ram" ? .ram : .cpu
    sortAscending = order.ascending
    displayedProcesses = ranked(selectedPoint?.processes ?? [])
    tableView.reloadData()
    if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
  }

  private func updateKPI(_ point: EDLivePoint) {
    let input = point.powerState == .fresh || point.powerState == .reset ? point.inputWatts : nil
    kpis[0].value.stringValue = Self.power(input)
    kpis[0].detail.stringValue = L10n.text(
      point.powerState == .fresh ? "live.kpi.input.fresh" : "live.kpi.input.stale")
    kpis[1].value.stringValue = Self.power(point.batteryWatts)
    if let battery = point.batteryWatts {
      let key = battery > 0
        ? "live.kpi.battery.charging"
        : battery < 0 ? "live.kpi.battery.discharging" : "live.kpi.battery.idle"
      kpis[1].detail.stringValue = L10n.text(key)
    } else {
      kpis[1].detail.stringValue = L10n.text("live.kpi.battery.unavailable")
    }
    kpis[2].value.stringValue = point.cpuC.map {
      L10n.format("live.value.celsius", Self.decimal($0, digits: 1))
    } ?? L10n.text("live.value.unavailable")
    kpis[2].detail.stringValue = L10n.text("live.kpi.selectedTime")
    kpis[3].value.stringValue = String(point.processes.count)
    kpis[3].detail.stringValue = L10n.text("live.kpi.processSnapshot")
  }

  private static func decimal(_ value: Double, digits: Int) -> String {
    let normalized = value == 0 ? 0 : value
    return String(format: "%.*f", locale: L10n.locale, digits, normalized)
  }

  private static func power(_ value: Double?) -> String {
    value.map { L10n.format("live.value.watts", decimal($0, digits: 2)) }
      ?? L10n.text("live.value.unavailable")
  }

  private static func clock(_ milliseconds: Int64) -> String {
    let seconds = (milliseconds / 1_000) + 3 * 60 * 60
    let day = ((seconds % 86_400) + 86_400) % 86_400
    return L10n.format(
      "live.time.moscow", day / 3_600, day / 60 % 60, day % 60)
  }

  private func showEmptyState() {
    kpiStrip.isHidden = true
    content.isHidden = true
    emptyLabel.isHidden = false
    timeLabel.stringValue = ""
    displayedProcesses.removeAll()
    processTable.reloadData()
  }

  private func buildView() {
    wantsLayer = true
    layer?.backgroundColor = EDLivePalette.background.cgColor
    kpiStrip.orientation = .horizontal
    kpiStrip.distribution = .fillEqually
    kpiStrip.spacing = 0
    kpiStrip.wantsLayer = true
    kpiStrip.layer?.backgroundColor = EDLivePalette.surface.cgColor
    for kpi in kpis { kpiStrip.addArrangedSubview(kpi) }

    charts.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(charts)
    processPanel.wantsLayer = true
    processPanel.layer?.backgroundColor = EDLivePalette.background.cgColor
    processPanel.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(processPanel)
    let divider = EDLiveDivider()
    divider.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(divider)

    processPlaceholder.font = .systemFont(ofSize: 15, weight: .semibold)
    processPlaceholder.textColor = .labelColor
    processPlaceholder.translatesAutoresizingMaskIntoConstraints = false
    processPanel.addSubview(processPlaceholder)
    let processDetail = NSTextField(labelWithString: L10n.text("live.processes.detail"))
    processDetail.font = .systemFont(ofSize: 11)
    processDetail.textColor = EDLivePalette.muted
    processDetail.translatesAutoresizingMaskIntoConstraints = false
    processPanel.addSubview(processDetail)
    timeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    timeLabel.textColor = EDLivePalette.muted
    timeLabel.alignment = .right
    timeLabel.translatesAutoresizingMaskIntoConstraints = false
    processPanel.addSubview(timeLabel)

    processTable.style = .plain
    processTable.intercellSpacing = NSSize(width: 4, height: 2)
    processTable.allowsColumnReordering = false
    processTable.allowsColumnResizing = false
    processTable.columnAutoresizingStyle = .noColumnAutoresizing
    for (identifier, title, width) in [
      ("name", L10n.text("live.process.column.name"), 74.0),
      ("cpu", L10n.text("live.process.column.cpu"), 76.0),
      ("ram", L10n.text("live.process.column.ram"), 96.0),
      ("pid", L10n.text("live.process.column.pid"), 40.0),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
      column.title = title
      if identifier == "cpu" || identifier == "ram" {
        column.sortDescriptorPrototype = NSSortDescriptor(key: identifier, ascending: false)
      }
      column.width = width
      column.minWidth = width
      processTable.addTableColumn(column)
    }
    processTable.sortDescriptors = [NSSortDescriptor(key: "cpu", ascending: false)]
    processTable.dataSource = self
    processTable.delegate = self
    processTable.rowHeight = 24
    processTable.backgroundColor = EDLivePalette.background
    processTable.gridStyleMask = [.solidHorizontalGridLineMask]
    processTable.gridColor = EDLivePalette.line
    processTable.usesAlternatingRowBackgroundColors = false
    processTable.headerView?.wantsLayer = true
    processTable.headerView?.layer?.backgroundColor = EDLivePalette.surface.cgColor
    processScroll.hasVerticalScroller = true
    processScroll.hasHorizontalScroller = false
    processScroll.scrollerStyle = .legacy
    processScroll.autohidesScrollers = false
    processScroll.documentView = processTable
    processScroll.drawsBackground = true
    processScroll.backgroundColor = EDLivePalette.background
    processScroll.borderType = .bezelBorder
    processScroll.translatesAutoresizingMaskIntoConstraints = false
    processPanel.addSubview(processScroll)

    for view in [kpiStrip, content, emptyLabel] { view.translatesAutoresizingMaskIntoConstraints = false }
    addSubview(kpiStrip)
    addSubview(content)
    emptyLabel.font = .systemFont(ofSize: 13)
    emptyLabel.textColor = EDLivePalette.muted
    emptyLabel.alignment = .center
    addSubview(emptyLabel)

    let sideWidth = processPanel.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.37)
    sideWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      kpiStrip.topAnchor.constraint(equalTo: topAnchor),
      kpiStrip.leadingAnchor.constraint(equalTo: leadingAnchor),
      kpiStrip.trailingAnchor.constraint(equalTo: trailingAnchor),
      kpiStrip.heightAnchor.constraint(equalToConstant: 64),
      content.topAnchor.constraint(equalTo: kpiStrip.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
      content.bottomAnchor.constraint(equalTo: bottomAnchor),
      charts.topAnchor.constraint(equalTo: content.topAnchor),
      charts.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
      charts.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
      charts.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -12),
      charts.widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
      divider.topAnchor.constraint(equalTo: content.topAnchor),
      divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      divider.widthAnchor.constraint(equalToConstant: 1),
      processPanel.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      processPanel.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      processPanel.topAnchor.constraint(equalTo: content.topAnchor),
      processPanel.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      processPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 362),
      sideWidth,
      processPlaceholder.topAnchor.constraint(equalTo: processPanel.topAnchor, constant: 12),
      processPlaceholder.leadingAnchor.constraint(equalTo: processPanel.leadingAnchor, constant: 12),
      processDetail.topAnchor.constraint(equalTo: processPlaceholder.bottomAnchor, constant: 2),
      processDetail.leadingAnchor.constraint(equalTo: processPlaceholder.leadingAnchor),
      timeLabel.centerYAnchor.constraint(equalTo: processDetail.centerYAnchor),
      timeLabel.trailingAnchor.constraint(equalTo: processPanel.trailingAnchor, constant: -12),
      processScroll.topAnchor.constraint(equalTo: processDetail.bottomAnchor, constant: 6),
      processScroll.leadingAnchor.constraint(equalTo: processPanel.leadingAnchor, constant: 12),
      processScroll.trailingAnchor.constraint(equalTo: processPanel.trailingAnchor, constant: -12),
      processScroll.bottomAnchor.constraint(equalTo: processPanel.bottomAnchor, constant: -8),
      emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }
}