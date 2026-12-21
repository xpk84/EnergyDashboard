import AppKit

private class EDArchiveFlippedView: NSView {
  override var isFlipped: Bool { true }
}

private final class EDArchiveFlippedStackView: NSStackView {
  override var isFlipped: Bool { true }
}

private enum EDArchiveKind {
  case discharge
  case charge
}

private struct EDArchivePoint {
  let time: Double
  let group: Int
  let ui: Double
  let raw: Double?
  let delta: Double?
  let power: Double?
  let charge: Double?
  let input: Double?
  let rest: Double?
  let limit: Double?
  let eta: Double?
  let voltage: Double?
  let current: Double?
  let batteryTemperature: Double?
  let batteryMaximum: Double?
  let cpuTemperature: Double?
  let cpuMaximum: Double?
  let energy: Double?
  let covered: Double?
}

private struct EDArchiveSession {
  let name: String
  let kind: EDArchiveKind
  let start: Double
  let stop: Double
  let points: [EDArchivePoint]
  let closed: Bool
  let event: String
  let paused: Bool
  let asleep: Bool
  let sleepSeconds: Double

  var wattHours: Double? {
    guard let point = points.last, let covered = point.covered, covered > 0 else { return nil }
    return point.energy
  }

  var averagePower: Double? {
    guard let point = points.last, let covered = point.covered, covered > 0,
          let energy = point.energy else { return nil }
    return energy * 3_600 / covered
  }
}

private enum EDArchiveParseError: Error {
  case invalid
}

private enum EDArchiveParser {
  private static let baseHeader = [
    "timestamp_utc", "event", "source", "display", "macos_pct", "raw_pct", "delta_pp",
    "remaining_mah", "raw_max_mah", "design_mah", "voltage_v", "current_ma", "instant_ma",
    "power_w", "temperature_c", "external", "charging", "cycles", "registry_unix",
    "energy_wh", "covered_s",
  ]
  private static let chargeHeader = ["input_w", "adapter_w", "eta_min", "full"]
  private static let temperatureHeader = [
    "battery_temp_c", "battery_temp_max_c", "cpu_temp_c", "cpu_temp_max_c",
  ]
  private static let dischargeEvents = Set([
    "start", "sleep", "wake", "screen", "sample", "stop", "ac", "ups",
  ])
  private static let chargeEvents = Set([
    "charge", "sample", "screen", "sleep", "wake", "pause", "resume", "full", "battery",
    "ups", "stop",
  ])
  private static let chargePointEvents = Set(["charge", "resume", "sample", "screen", "full"])

  static func parse(name: String, csv: String) throws -> EDArchiveSession {
    guard let newline = csv.lastIndex(of: "\n") else { throw EDArchiveParseError.invalid }
    let complete = String(csv[...newline]).trimmingCharacters(in: .newlines)
    let lines = complete.components(separatedBy: .newlines).map {
      $0.hasSuffix("\r") ? String($0.dropLast()) : $0
    }
    guard let first = lines.first, lines.count > 1, lines.count <= 60_001 else {
      throw EDArchiveParseError.invalid
    }
    let keys = fields(first)
    let dischargeSchemas = [baseHeader, baseHeader + temperatureHeader]
    let chargeSchemas = [baseHeader + chargeHeader, baseHeader + chargeHeader + temperatureHeader]
    if dischargeSchemas.contains(keys) {
      return try parseDischarge(name: name, keys: keys, rows: Array(lines.dropFirst()))
    }
    if chargeSchemas.contains(keys) {
      return try parseCharge(name: name, keys: keys, rows: Array(lines.dropFirst()))
    }
    throw EDArchiveParseError.invalid
  }

  private static func fields(_ line: String) -> [String] {
    line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
  }

  private static func dictionary(keys: [String], row: String) throws -> [String: String] {
    let values = fields(row)
    guard values.count == keys.count else { throw EDArchiveParseError.invalid }
    return Dictionary(uniqueKeysWithValues: zip(keys, values))
  }

  private static func number(_ row: [String: String], _ key: String) throws -> Double? {
    guard let text = row[key], !text.isEmpty else { return nil }
    guard let value = Double(text), value.isFinite, abs(value) <= 100_000_000 else {
      throw EDArchiveParseError.invalid
    }
    return value
  }

  private static func temperature(_ row: [String: String], _ key: String) throws -> Double? {
    guard let value = try number(row, key), value > 0, value < 130 else { return nil }
    return value
  }

  private static func timestamp(_ text: String?) throws -> Double {
    guard let text else { throw EDArchiveParseError.invalid }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    guard let date = fractional.date(from: text) ?? plain.date(from: text) else {
      throw EDArchiveParseError.invalid
    }
    let value = date.timeIntervalSince1970
    guard value >= 86_400, value <= 10_000_000_000 else { throw EDArchiveParseError.invalid }
    return value
  }

  private static func parseDischarge(
    name: String,
    keys: [String],
    rows: [String]
  ) throws -> EDArchiveSession {
    var started = 0.0
    var previous = 0.0
    var group = 0
    var points: [EDArchivePoint] = []
    var sleepingAt: Double?
    var sleepSeconds = 0.0
    var closed = false
    var lastEvent = ""

    for text in rows {
      let row = try dictionary(keys: keys, row: text)
      let time = try timestamp(row["timestamp_utc"])
      guard let event = row["event"], dischargeEvents.contains(event),
            (previous == 0) == (event == "start"), !closed else {
        throw EDArchiveParseError.invalid
      }
      if previous > 0, time < previous { group += 1 }
      if event == "wake", let sleptAt = sleepingAt {
        sleepSeconds += max(0, time - sleptAt)
        sleepingAt = nil
      }
      if started == 0 { started = time }
      if previous > 0, time - previous > 90 { group += 1 }
      if event == "wake" { group += 1 }
      let ui = try number(row, "macos_pct")
      let raw = try number(row, "raw_pct")
      let delta = try number(row, "delta_pp")
      if let ui, let raw, let delta {
        guard (0...100).contains(ui), (0...200).contains(raw) else {
          throw EDArchiveParseError.invalid
        }
        points.append(EDArchivePoint(
          time: time,
          group: group,
          ui: ui,
          raw: raw,
          delta: delta,
          power: try number(row, "power_w"),
          charge: nil,
          input: nil,
          rest: nil,
          limit: nil,
          eta: nil,
          voltage: try number(row, "voltage_v"),
          current: (try number(row, "instant_ma") ?? number(row, "current_ma")).map { $0 / 1_000 },
          batteryTemperature: try temperature(row, "battery_temp_c"),
          batteryMaximum: try temperature(row, "battery_temp_max_c"),
          cpuTemperature: try temperature(row, "cpu_temp_c"),
          cpuMaximum: try temperature(row, "cpu_temp_max_c"),
          energy: try number(row, "energy_wh"),
          covered: try number(row, "covered_s")
        ))
      } else {
        group += 1
      }
      if event == "sleep" {
        sleepingAt = time
        group += 1
      }
      previous = time
      lastEvent = event
      closed = ["ac", "stop", "ups"].contains(event)
    }

    guard let last = points.last, last.covered != nil, last.energy != nil,
          previous - started <= 45 * 86_400 else {
      throw EDArchiveParseError.invalid
    }
    return EDArchiveSession(
      name: name,
      kind: .discharge,
      start: started,
      stop: previous,
      points: points,
      closed: closed,
      event: lastEvent,
      paused: false,
      asleep: sleepingAt != nil,
      sleepSeconds: sleepSeconds
    )
  }

  private static func parseCharge(
    name: String,
    keys: [String],
    rows: [String]
  ) throws -> EDArchiveSession {
    var started = 0.0
    var previous = 0.0
    var group = 0
    var points: [EDArchivePoint] = []
    var paused = false
    var asleep = false
    var closed = false
    var lastEvent = ""

    for text in rows {
      let row = try dictionary(keys: keys, row: text)
      let time = try timestamp(row["timestamp_utc"])
      guard let event = row["event"], chargeEvents.contains(event),
            (previous == 0) == (event == "charge"), !closed else {
        throw EDArchiveParseError.invalid
      }
      if previous > 0, time < previous { group += 1 }
      if started == 0 { started = time }
      if previous > 0, time - previous > 90 { group += 1 }
      if ["pause", "wake", "sleep", "resume"].contains(event) { group += 1 }
      previous = time
      lastEvent = event
      closed = ["full", "battery", "stop", "ups"].contains(event)
      if event == "pause" { paused = true }
      if event == "resume" { paused = false }
      if event == "sleep" { asleep = true }
      if event == "wake" { asleep = false }
      guard chargePointEvents.contains(event) else { continue }

      guard let ui = try number(row, "macos_pct") else {
        group += 1
        continue
      }
      let raw = try number(row, "raw_pct")
      let limit = try number(row, "adapter_w")
      guard (0...100).contains(ui), raw.map({ (0...200).contains($0) }) ?? true,
            limit.map({ $0 > 0 && $0 <= 500 }) ?? true else {
        throw EDArchiveParseError.invalid
      }
      let power = try number(row, "power_w")
      let charge = power.map(-)
      let input = try number(row, "input_w")
      let rest = input.flatMap { input in charge.map { input - $0 } }
      let rawEta = try number(row, "eta_min")
      let eta = rawEta.flatMap { $0 >= 0 && $0 < 65_535 ? $0 : nil }
      points.append(EDArchivePoint(
        time: time,
        group: group,
        ui: ui,
        raw: raw,
        delta: try number(row, "delta_pp"),
        power: power,
        charge: charge,
        input: input,
        rest: rest,
        limit: limit,
        eta: eta,
        voltage: try number(row, "voltage_v"),
        current: (try number(row, "instant_ma") ?? number(row, "current_ma")).map { $0 / 1_000 },
        batteryTemperature: try temperature(row, "battery_temp_c"),
        batteryMaximum: try temperature(row, "battery_temp_max_c"),
        cpuTemperature: try temperature(row, "cpu_temp_c"),
        cpuMaximum: try temperature(row, "cpu_temp_max_c"),
        energy: try number(row, "energy_wh"),
        covered: try number(row, "covered_s")
      ))
    }

    guard !points.isEmpty, previous - started <= 45 * 86_400 else {
      throw EDArchiveParseError.invalid
    }
    return EDArchiveSession(
      name: name,
      kind: .charge,
      start: started,
      stop: previous,
      points: points,
      closed: closed,
      event: lastEvent,
      paused: paused && !closed,
      asleep: asleep && !closed,
      sleepSeconds: 0
    )
  }
}

@objc(EDArchive)
@MainActor final class EDArchive: NSView {
  let charts = EDCharts(frame: .zero)
  var onStatus: ((String) -> Void)?
  var onManualSelection: ((Bool) -> Void)?
  private(set) var preferredMode = 0

  private let background = NSColor(calibratedRed: 17 / 255, green: 20 / 255, blue: 25 / 255, alpha: 1)
  private let surface = NSColor(calibratedRed: 24 / 255, green: 28 / 255, blue: 33 / 255, alpha: 1)
  private let divider = NSColor(calibratedRed: 48 / 255, green: 54 / 255, blue: 61 / 255, alpha: 1)
  private let muted = NSColor(calibratedRed: 170 / 255, green: 181 / 255, blue: 194 / 255, alpha: 1)
  private let blue = NSColor(calibratedRed: 105 / 255, green: 173 / 255, blue: 255 / 255, alpha: 1)
  private let green = NSColor(calibratedRed: 76 / 255, green: 222 / 255, blue: 172 / 255, alpha: 1)
  private let orange = NSColor(calibratedRed: 255 / 255, green: 165 / 255, blue: 96 / 255, alpha: 1)
  private let purple = NSColor(calibratedRed: 191 / 255, green: 155 / 255, blue: 255 / 255, alpha: 1)
  private let cyan = NSColor(calibratedRed: 81 / 255, green: 223 / 255, blue: 235 / 255, alpha: 1)
  private let red = NSColor(calibratedRed: 255 / 255, green: 132 / 255, blue: 154 / 255, alpha: 1)

  private let kpi = EDArchiveFlippedView(frame: .zero)
  private let controls = EDArchiveFlippedView(frame: .zero)
  private let side = EDArchiveFlippedView(frame: .zero)
  private let session = NSPopUpButton(frame: .zero, pullsDown: false)
  private let follow = NSButton(title: "Последняя", target: nil, action: nil)
  private let compare = NSButton(title: "Сравнить", target: nil, action: nil)
  private let ranges = NSSegmentedControl(
    labels: ["Вся сессия", "Начало", "Конец"],
    trackingMode: .selectOne,
    target: nil,
    action: nil
  )
  private let heading = NSTextField(labelWithString: "Сессии")
  private let subheading = NSTextField(labelWithString: "Локальный CSV-архив")
  private let sessionScroll = NSScrollView(frame: .zero)
  private let sessionList = EDArchiveFlippedStackView(frame: .zero)
  private let stages = NSTextField(wrappingLabelWithString: "")
  private let comparison = NSTextField(wrappingLabelWithString: "")
  private let empty = NSTextField(labelWithString: "Ожидание архивных CSV…")
  private var statLabels: [NSTextField] = []
  private var statValues: [NSTextField] = []
  private var statDetails: [NSTextField] = []

  private var stored: [String: EDArchiveSession] = [:]
  private var invalidNames: Set<String> = []
  private var discharges: [EDArchiveSession] = []
  private var charges: [EDArchiveSession] = []
#if DASHBOARD_TEST
  var visibleSessionNames: Set<String> { Set((discharges + charges).map(\.name)) }
#endif
  private var selectedDischarge: String?
  private var selectedCharge: String?
  private var followingDischarge = true
  private var followingCharge = true
  private var displayedMode = 0
  private var range = 0
  private var feedErrors = 0
  private var batteryActive = false
  private var compareVisible = false
  private var displayedPoints: [EDArchivePoint] = []

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: 900, height: 420) }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = background.cgColor
    configureUI()
    configureActions()
    charts.onCursor = { [weak self] index in self?.cursorChanged(index) }
  }

  required init?(coder: NSCoder) {
    nil
  }

  private func configureUI() {
    kpi.identifier = NSUserInterfaceItemIdentifier("archive.kpi")
    kpi.wantsLayer = true
    kpi.layer?.backgroundColor = NSColor(calibratedRed: 16 / 255, green: 19 / 255, blue: 24 / 255, alpha: 1).cgColor
    addSubview(kpi)
    for _ in 0..<4 {
      let label = labelField(size: 11, color: muted)
      let value = labelField(size: 18, color: .labelColor, weight: .medium)
      let detail = labelField(size: 10, color: muted)
      kpi.addSubview(label)
      kpi.addSubview(value)
      kpi.addSubview(detail)
      statLabels.append(label)
      statValues.append(value)
      statDetails.append(detail)
    }

    controls.wantsLayer = true
    controls.layer?.backgroundColor = surface.cgColor
    controls.layer?.borderColor = divider.cgColor
    controls.layer?.borderWidth = 0.5
    addSubview(controls)
    session.identifier = NSUserInterfaceItemIdentifier("archive.session")
    session.font = .systemFont(ofSize: 11)
    session.setAccessibilityLabel("Архивная сессия")
    controls.addSubview(session)
    follow.identifier = NSUserInterfaceItemIdentifier("archive.follow")
    follow.bezelStyle = .rounded
    follow.font = .systemFont(ofSize: 11)
    controls.addSubview(follow)
    compare.identifier = NSUserInterfaceItemIdentifier("archive.compare")
    compare.bezelStyle = .rounded
    compare.font = .systemFont(ofSize: 11)
    controls.addSubview(compare)
    ranges.identifier = NSUserInterfaceItemIdentifier("archive.ranges")
    ranges.selectedSegment = 0
    ranges.segmentStyle = .rounded
    ranges.font = .systemFont(ofSize: 11)
    controls.addSubview(ranges)

    charts.wantsLayer = true
    charts.layer?.backgroundColor = background.cgColor
    addSubview(charts)

    side.wantsLayer = true
    side.clipsToBounds = true
    side.layer?.backgroundColor = surface.cgColor
    side.layer?.borderColor = divider.cgColor
    side.layer?.borderWidth = 0.5
    addSubview(side)
    heading.font = .systemFont(ofSize: 15, weight: .semibold)
    heading.textColor = .labelColor
    subheading.font = .systemFont(ofSize: 11)
    subheading.textColor = muted
    side.addSubview(heading)
    side.addSubview(subheading)

    sessionList.orientation = .vertical
    sessionList.alignment = .leading
    sessionList.spacing = 4
    sessionScroll.documentView = sessionList
    sessionScroll.hasVerticalScroller = true
    sessionScroll.hasHorizontalScroller = false
    sessionScroll.autohidesScrollers = true
    sessionScroll.drawsBackground = false
    sessionScroll.borderType = .noBorder
    side.addSubview(sessionScroll)

    stages.identifier = NSUserInterfaceItemIdentifier("archive.stages")
    stages.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    stages.textColor = muted
    stages.maximumNumberOfLines = 0
    stages.isHidden = true
    side.addSubview(stages)

    comparison.identifier = NSUserInterfaceItemIdentifier("archive.comparison")
    comparison.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    comparison.textColor = .labelColor
    comparison.maximumNumberOfLines = 0
    comparison.wantsLayer = true
    comparison.layer?.backgroundColor = surface.cgColor
    comparison.layer?.borderColor = divider.cgColor
    comparison.layer?.borderWidth = 1
    comparison.isHidden = true
    addSubview(comparison)

    empty.font = .systemFont(ofSize: 14)
    empty.textColor = muted
    empty.alignment = .center
    addSubview(empty)
  }

  private func configureActions() {
    session.target = self
    session.action = #selector(selectFromPopup(_:))
    follow.target = self
    follow.action = #selector(followLatest(_:))
    compare.target = self
    compare.action = #selector(toggleCompare(_:))
    ranges.target = self
    ranges.action = #selector(changeRange(_:))
  }

  private func labelField(
    size: CGFloat,
    color: NSColor,
    weight: NSFont.Weight = .regular
  ) -> NSTextField {
    let field = NSTextField(labelWithString: "—")
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let height = bounds.height
    kpi.frame = NSRect(x: 0, y: 0, width: width, height: 64)
    for index in 0..<4 {
      let cellWidth = width / 4
      let x = cellWidth * CGFloat(index) + 16
      statLabels[index].frame = NSRect(x: x, y: 7, width: cellWidth - 24, height: 15)
      statValues[index].frame = NSRect(x: x, y: 21, width: cellWidth - 24, height: 23)
      statDetails[index].frame = NSRect(x: x, y: 45, width: cellWidth - 24, height: 13)
    }

    controls.frame = NSRect(x: 0, y: 64, width: width, height: 38)
    let compact = width < 1_020
    let popupWidth: CGFloat = compact ? 190 : 250
    session.frame = NSRect(x: 10, y: 5, width: popupWidth, height: 28)
    follow.frame = NSRect(x: popupWidth + 16, y: 5, width: 82, height: 28)
    compare.frame = NSRect(x: popupWidth + 104, y: 5, width: 84, height: 28)
    ranges.frame = NSRect(x: width - (compact ? 270 : 330), y: 5, width: compact ? 260 : 320, height: 28)

    let sideWidth = max(300, min(390, width * 0.34))
    let horizontal: CGFloat = displayedMode == 2 ? 0 : 12
    let vertical: CGFloat = displayedMode == 2 ? 0 : 8
    let top = controls.frame.maxY + vertical
    let contentHeight = max(0, height - top - vertical)
    let sideX = width - horizontal - sideWidth
    charts.frame = NSRect(x: horizontal, y: top, width: max(0, sideX - 2 * horizontal), height: contentHeight)
    side.frame = NSRect(x: sideX, y: top, width: sideWidth, height: contentHeight)
    side.layer?.cornerRadius = displayedMode == 2 ? 0 : 6
    heading.frame = NSRect(x: 14, y: 12, width: sideWidth - 28, height: 20)
    subheading.frame = NSRect(x: 14, y: 32, width: sideWidth - 28, height: 16)
    let listY: CGFloat = 54
    let bottomInset: CGFloat = 8
    let gap: CGFloat = 8
    let stageWidth = max(0, sideWidth - 28)
    let stageHeight = stages.isHidden ? 0 : textHeight(stages, width: stageWidth)
    let maximumListHeight = max(
      0,
      contentHeight - listY - bottomInset - (stages.isHidden ? 0 : stageHeight + gap)
    )
    let listHeight = min(sessionList.fittingSize.height, maximumListHeight)
    sessionScroll.frame = NSRect(
      x: 8,
      y: listY,
      width: max(0, sideWidth - 16),
      height: max(0, listHeight)
    )
    sessionList.frame = NSRect(
      x: 0,
      y: 0,
      width: max(0, sessionScroll.contentSize.width),
      height: sessionList.fittingSize.height
    )
    if stages.isHidden {
      stages.frame = NSRect(x: 14, y: sessionScroll.frame.maxY, width: stageWidth, height: 0)
    } else {
      let stageY = sessionScroll.frame.maxY + gap
      stages.frame = NSRect(
        x: 14,
        y: stageY,
        width: stageWidth,
        height: min(stageHeight, max(0, contentHeight - stageY - bottomInset))
      )
    }
    comparison.frame = NSRect(x: 24, y: 118, width: max(300, width - 48), height: max(180, height - 142))
    empty.frame = NSRect(x: 20, y: 102, width: max(0, width - 40), height: contentHeight)
  }

  func apply(changes: [[String: String]], removed: [String], errors: Int, battery: Bool) {
    let oldDischarge = selectedDischarge
    let oldCharge = selectedCharge
    feedErrors = max(0, errors)
    batteryActive = battery
    for name in removed {
      stored.removeValue(forKey: name)
      invalidNames.remove(name)
    }
    for change in changes {
      guard let name = change["name"], !name.isEmpty else {
        feedErrors += 1
        continue
      }
      guard let csv = change["csv"] else {
        stored.removeValue(forKey: name)
        invalidNames.insert(name)
        continue
      }
      do {
        stored[name] = try EDArchiveParser.parse(name: name, csv: csv)
        invalidNames.remove(name)
      } catch {
        stored.removeValue(forKey: name)
        invalidNames.insert(name)
      }
    }
    let visible = Array(stored.values)
    discharges = visible.filter { $0.kind == .discharge }.sorted { $0.start > $1.start }
    charges = visible.filter { $0.kind == .charge }.sorted { $0.start > $1.start }

    if followingDischarge || selectedDischarge.map({ name in !discharges.contains { $0.name == name } }) != false {
      selectedDischarge = discharges.first?.name
      if oldDischarge != nil, oldDischarge != selectedDischarge, !followingDischarge {
        followingDischarge = true
        onManualSelection?(false)
      }
    }
    if followingCharge || selectedCharge.map({ name in !charges.contains { $0.name == name } }) != false {
      selectedCharge = charges.first?.name
      if oldCharge != nil, oldCharge != selectedCharge, !followingCharge {
        followingCharge = true
        onManualSelection?(false)
      }
    }

    let newestDischarge = discharges.map { max($0.start, $0.stop) }.max() ?? -.infinity
    let newestCharge = charges.map { max($0.start, $0.stop) }.max() ?? -.infinity
    let activeCharge = charges.contains {
      !battery && !$0.closed && $0.stop >= newestDischarge
    }
    preferredMode = !charges.isEmpty && (discharges.isEmpty || activeCharge || newestCharge > newestDischarge) ? 1 : 0
    render()
  }

  func show(mode: Int) {
    displayedMode = min(2, max(0, mode))
    compareVisible = false
    comparison.isHidden = true
    compare.title = "Сравнить"
    range = 0
    ranges.selectedSegment = 0
    render()
  }

  @objc private func selectFromPopup(_ sender: NSPopUpButton) {
    let list = displayedMode == 0 ? discharges : charges
    guard sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < list.count else { return }
    let name = list[sender.indexOfSelectedItem].name
    if displayedMode == 0 {
      selectedDischarge = name
      followingDischarge = sender.indexOfSelectedItem == 0
    } else {
      selectedCharge = name
      followingCharge = sender.indexOfSelectedItem == 0
    }
    onManualSelection?(true)
    render()
  }

  @objc private func followLatest(_ sender: NSButton) {
    if displayedMode == 0 {
      selectedDischarge = discharges.first?.name
      followingDischarge = true
    } else {
      selectedCharge = charges.first?.name
      followingCharge = true
    }
    onManualSelection?(false)
    render()
  }

  @objc private func toggleCompare(_ sender: NSButton) {
    compareVisible.toggle()
    comparison.isHidden = !compareVisible
    compare.title = compareVisible ? "К графикам" : "Сравнить"
    if compareVisible { updateComparison() }
  }

  @objc private func changeRange(_ sender: NSSegmentedControl) {
    range = max(0, sender.selectedSegment)
    renderCharts()
  }

  private func currentSession() -> EDArchiveSession? {
    if displayedMode == 0 {
      return discharges.first { $0.name == selectedDischarge } ?? discharges.first
    }
    return charges.first { $0.name == selectedCharge } ?? charges.first
  }

  private func render() {
    let list = displayedMode == 0 ? discharges : charges
    let current = currentSession()
    empty.isHidden = current != nil
    charts.isHidden = current == nil
    side.isHidden = current == nil
    controls.isHidden = false
    session.removeAllItems()
    session.addItems(withTitles: list.map(sessionTitle))
    if let current, let index = list.firstIndex(where: { $0.name == current.name }) {
      session.selectItem(at: index)
    }
    follow.isHidden = list.isEmpty
    compare.isHidden = list.count < 2
    ranges.isHidden = current == nil
    heading.stringValue = displayedMode == 0 ? "Сессии разряда" : "Сессии зарядки"
    subheading.stringValue = displayedMode == 2 ? "Исторический энергобаланс" : "Локальный CSV-архив"
    rebuildSessionList(list: list, current: current)
    updateStages(session: current)
    updateKPI(session: current, point: current?.points.last)
    renderCharts()
    if compareVisible { updateComparison() }
    emitStatus()
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  private func renderCharts() {
    guard let current = currentSession() else { return }
    displayedPoints = rangedPoints(current)
    guard !displayedPoints.isEmpty else { return }
    let times = displayedPoints.map(\.time)
    let groups = displayedPoints.map(\.group)
    let plots: [EDPlot]
    if displayedMode == 0 {
      plots = [
        EDPlot(title: "Заряд и мощность", lines: [
          EDLine(name: "macOS", color: blue, values: displayedPoints.map { $0.ui }),
          EDLine(name: "Контроллер", color: green, values: displayedPoints.map(\.raw), dashed: true),
          EDLine(name: "Мощность, Вт", color: orange, values: displayedPoints.map(\.power)),
        ]),
        EDPlot(title: "Расхождение · п. п.", lines: [
          EDLine(name: "macOS − контроллер", color: purple, values: displayedPoints.map(\.delta)),
        ]),
        EDPlot(title: "Температура · °C", lines: [
          EDLine(name: "Батарея", color: cyan, values: displayedPoints.map(\.batteryTemperature), dashed: true),
          EDLine(name: "CPU", color: red, values: displayedPoints.map(\.cpuTemperature)),
        ]),
      ]
    } else if displayedMode == 1 {
      plots = [
        EDPlot(title: "Заряд и мощность", lines: [
          EDLine(name: "macOS", color: blue, values: displayedPoints.map { $0.ui }),
          EDLine(name: "Контроллер", color: green, values: displayedPoints.map(\.raw), dashed: true),
          EDLine(name: "В аккумулятор", color: orange, values: displayedPoints.map(\.charge)),
        ]),
        EDPlot(title: "Температура · °C", lines: [
          EDLine(name: "Батарея", color: cyan, values: displayedPoints.map(\.batteryTemperature), dashed: true),
          EDLine(name: "CPU", color: red, values: displayedPoints.map(\.cpuTemperature)),
        ]),
      ]
    } else {
      plots = [
        EDPlot(title: "Распределение мощности · Вт", lines: [
          EDLine(name: "На входе", color: orange, values: displayedPoints.map(\.input)),
          EDLine(name: "В аккумулятор", color: green, values: displayedPoints.map(\.charge)),
          EDLine(name: "Остальная нагрузка", color: blue, values: displayedPoints.map(\.rest)),
          EDLine(name: "Номинал", color: NSColor(calibratedWhite: 0.78, alpha: 1), values: displayedPoints.map(\.limit), dashed: true),
        ]),
        EDPlot(title: "Температура · °C", lines: [
          EDLine(name: "Батарея", color: cyan, values: displayedPoints.map(\.batteryTemperature), dashed: true),
          EDLine(name: "CPU", color: red, values: displayedPoints.map(\.cpuTemperature)),
        ]),
      ]
    }
    charts.display(key: chartKey(current), times: times, groups: groups, plots: plots)
  }

  private func rangedPoints(_ session: EDArchiveSession) -> [EDArchivePoint] {
    guard let first = session.points.first, let last = session.points.last else { return [] }
    if range == 1 { return session.points.filter { $0.time <= first.time + 30 * 60 } }
    if range == 2 { return session.points.filter { $0.time >= last.time - 30 * 60 } }
    return session.points
  }

  private func chartKey(_ session: EDArchiveSession) -> String {
    let mode = displayedMode == 0 ? "discharge" : displayedMode == 1 ? "charge" : "balance"
    return "archive:\(mode):\(session.name):\(range)"
  }

  private func cursorChanged(_ index: Int) {
    guard index >= 0, index < displayedPoints.count, let session = currentSession() else { return }
    updateKPI(session: session, point: displayedPoints[index])
    if displayedMode == 2 { updateStages(session: session, selected: displayedPoints[index]) }
  }

  private func updateKPI(session: EDArchiveSession?, point: EDArchivePoint?) {
    guard let session, let first = session.points.first, let last = session.points.last else {
      setStats([
        ("Архив", "—", "Нет данных"), ("Сессии", "0", "Ожидание CSV"),
        ("Замеры", "0", "Локально"), ("Ошибки", "\(feedErrors + invalidNames.count)", "Чтение"),
      ])
      return
    }
    let selected = point ?? last
    if displayedMode == 0 {
      setStats([
        ("Заряд macOS", "\(integer(first.ui))% → \(integer(last.ui))%", dateAndTime(session.start)),
        ("На батарее", duration(session.stop - session.start), session.sleepSeconds > 0 ? "Сон · \(duration(session.sleepSeconds))" : "Без сна"),
        ("Средняя мощность", unit(session.averagePower, "Вт"), "Без учёта сна"),
        ("Расход энергии", unit(session.wattHours, "Вт·ч"), "\(session.points.count) замеров"),
      ])
    } else if displayedMode == 1 {
      let state = session.closed ? (session.event == "full" ? "Заряжено" : "Запись завершена") : session.paused ? "Пауза" : session.asleep ? "Сон" : "Нет метки завершения"
      setStats([
        ("Заряд macOS", "\(integer(first.ui))% → \(integer(last.ui))%", state),
        ("Время зарядки", duration(session.stop - session.start), "\(session.points.count) замеров"),
        ("В аккумулятор", unit(selected.charge, "Вт"), time(selected.time)),
        ("До полного", selected.eta.map { "\(integer($0)) мин" } ?? "—", "Прогноз контроллера"),
      ])
    } else {
      setStats([
        ("На входе MacBook", unit(selected.input, "Вт"), "От адаптера"),
        ("В аккумулятор", unit(selected.charge, "Вт"), "Заряд \(integer(selected.ui))%"),
        ("Остальная нагрузка", unit(selected.rest, "Вт"), "По разнице"),
        ("Адаптер", unit(selected.limit, "Вт", digits: 0), time(selected.time)),
      ])
    }
  }

  private func setStats(_ values: [(String, String, String)]) {
    for index in 0..<4 {
      statLabels[index].stringValue = values[index].0
      statValues[index].stringValue = values[index].1
      statDetails[index].stringValue = values[index].2
    }
  }

  private func rebuildSessionList(list: [EDArchiveSession], current: EDArchiveSession?) {
    for view in sessionList.arrangedSubviews {
      sessionList.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    for (index, item) in list.enumerated() {
      let title = "\(dateAndTime(item.start))   \(integer(item.points.first?.ui)) → \(integer(item.points.last?.ui))%\n\(duration(item.stop - item.start)) · \(item.points.count) замеров · \(item.closed ? "завершена" : "идёт запись")"
      let button = NSButton(title: title, target: self, action: #selector(selectFromList(_:)))
      button.tag = index
      button.bezelStyle = .inline
      button.isBordered = false
      button.wantsLayer = true
      button.layer?.cornerRadius = 6
      button.layer?.backgroundColor = item.name == current?.name
        ? NSColor(calibratedWhite: 0.23, alpha: 1).cgColor
        : NSColor.clear.cgColor
      button.alignment = .left
      button.font = .systemFont(ofSize: 11)
      button.setButtonType(.momentaryPushIn)
      button.cell?.wraps = true
      button.cell?.usesSingleLineMode = false
      button.cell?.lineBreakMode = .byTruncatingTail
      sessionList.addArrangedSubview(button)
      button.heightAnchor.constraint(equalToConstant: 36).isActive = true
      button.widthAnchor.constraint(equalTo: sessionList.widthAnchor).isActive = true
    }
  }

  private func textHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
    guard width > 0, !field.stringValue.isEmpty else { return 0 }
    let bounds = field.attributedStringValue.boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let lines = field.stringValue.components(separatedBy: "\n").count
    let lineHeight = ceil(field.font?.boundingRectForFont.height ?? 13)
    return max(ceil(bounds.height) + 2, CGFloat(lines) * lineHeight + 4)
  }

  @objc private func selectFromList(_ sender: NSButton) {
    let list = displayedMode == 0 ? discharges : charges
    guard sender.tag >= 0, sender.tag < list.count else { return }
    session.selectItem(at: sender.tag)
    selectFromPopup(session)
  }

  private func updateStages(session: EDArchiveSession?, selected: EDArchivePoint? = nil) {
    guard displayedMode != 0, let session else {
      stages.isHidden = true
      stages.stringValue = ""
      return
    }
    var parts: [(Double, Double, Double, Double)] = []
    var first = session.points.first
    for (index, point) in session.points.enumerated() {
      let previous = index > 0 ? session.points[index - 1] : nil
      let next = index + 1 < session.points.count ? session.points[index + 1] : nil
      if previous == nil || previous?.group != point.group || point.ui < (previous?.ui ?? point.ui) {
        first = point
      }
      let boundary = next == nil || next?.group != point.group || (next?.ui ?? point.ui) < point.ui ||
        ([20.0, 50.0, 80.0, 90.0, 100.0].contains(point.ui) && point.ui != previous?.ui)
      if boundary, let start = first {
        let elapsed = point.time - start.time
        if elapsed > 0, point.ui > start.ui {
          parts.append((start.ui, point.ui, elapsed, (point.ui - start.ui) * 3_600 / elapsed))
        }
        first = point
      }
    }
    var lines = ["Скорость по диапазонам      п. п./ч"]
    lines.append(contentsOf: parts.map {
      "\(integer($0.0))–\(integer($0.1))%   \(duration($0.2))   \(decimal($0.3, digits: 1)) п. п./ч"
    })
    if parts.isEmpty { lines.append("Пока нет пройденных диапазонов · п. п./ч") }
    if displayedMode == 2, let selected {
      lines.append("")
      lines.append("Баланс в \(time(selected.time))")
      lines.append("Заряд \(unit(selected.charge, "Вт"))")
      lines.append("Остальная нагрузка \(unit(selected.rest, "Вт"))")
      if let limit = selected.limit, let input = selected.input {
        lines.append("До номинала \(decimal(max(0, limit - input))) Вт")
      }
    }
    stages.stringValue = lines.joined(separator: "\n")
    stages.isHidden = false
  }

  private func updateComparison() {
    let list = displayedMode == 0 ? discharges : charges
    guard !list.isEmpty else {
      comparison.stringValue = "Для сравнения нужна ещё одна сессия."
      return
    }
    var lines = ["Сравнение сессий", "Первая колонка — выбранная сессия; прочерк означает недостаточно данных."]
    let ordered: [EDArchiveSession]
    if let current = currentSession() {
      ordered = [current] + list.filter { $0.name != current.name }
    } else {
      ordered = list
    }
    for item in ordered {
      let first = item.points.first
      let last = item.points.last
      let charge = first.flatMap { a in last.map { "\(integer(a.ui)) → \(integer($0.ui))%" } } ?? "—"
      if item.kind == .discharge {
        lines.append("\(item.name) | \(dateAndTime(item.start)) | \(charge) | \(duration(item.stop - item.start)) | \(unit(item.averagePower, "Вт")) | \(unit(item.wattHours, "Вт·ч"))")
      } else {
        lines.append("\(item.name) | \(dateAndTime(item.start)) | \(charge) | \(duration(item.stop - item.start)) | \(unit(item.wattHours, "Вт·ч")) | \(item.points.count) замеров")
      }
    }
    comparison.stringValue = lines.joined(separator: "\n")
  }

  private func emitStatus() {
    var pieces = ["Локальный архив", "Разряд: \(discharges.count)", "Заряд: \(charges.count)"]
    let unread = feedErrors + invalidNames.count
    if unread > 0 { pieces.append("Не прочитано: \(unread)") }
    if let current = currentSession() {
      pieces.append("\(current.points.count) замеров")
      if batteryActive, displayedMode == 0, current.name == discharges.first?.name, !current.closed {
        pieces.append("идёт запись")
      }
    }
    onStatus?(pieces.joined(separator: " · "))
  }

  private func sessionTitle(_ session: EDArchiveSession) -> String {
    "\(dateAndTime(session.start)) · \(integer(session.points.first?.ui))→\(integer(session.points.last?.ui))%"
  }

  private func integer(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(Int(value.rounded()))
  }

  private func decimal(_ value: Double?, digits: Int = 2) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: "%.*f", digits, value)
  }

  private func unit(_ value: Double?, _ unit: String, digits: Int = 2) -> String {
    guard value != nil else { return "—" }
    return "\(decimal(value, digits: digits)) \(unit)"
  }

  private func duration(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total < 3_600 { return "\(total / 60) мин \(total % 60) с" }
    return "\(total / 3_600) ч \((total / 60) % 60) мин"
  }

  private func dateAndTime(_ timestamp: Double) -> String {
    let date = Date(timeIntervalSince1970: timestamp)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.timeZone = TimeZone(identifier: "Europe/Moscow")
    formatter.dateFormat = "d MMM yyyy · HH:mm:ss"
    return formatter.string(from: date)
  }

  private func time(_ timestamp: Double) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.timeZone = TimeZone(identifier: "Europe/Moscow")
    formatter.dateFormat = "HH:mm:ss 'МСК'"
    return formatter.string(from: Date(timeIntervalSince1970: timestamp))
  }
}