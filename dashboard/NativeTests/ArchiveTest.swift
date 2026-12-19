import AppKit

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
  precondition(condition(), message)
}

@MainActor private func descendant<T: NSView>(
  _ root: NSView,
  id: String,
  as type: T.Type = T.self
) -> T {
  if root.identifier?.rawValue == id, let match = root as? T { return match }
  for child in root.subviews {
    if let match: T = optionalDescendant(child, id: id, as: type) { return match }
  }
  preconditionFailure("Missing view \(id)")
}

@MainActor private func optionalDescendant<T: NSView>(
  _ root: NSView,
  id: String,
  as type: T.Type = T.self
) -> T? {
  if root.identifier?.rawValue == id, let match = root as? T { return match }
  for child in root.subviews {
    if let match: T = optionalDescendant(child, id: id, as: type) { return match }
  }
  return nil
}

private let baseHeader = [
  "timestamp_utc", "event", "source", "display", "macos_pct", "raw_pct", "delta_pp",
  "remaining_mah", "raw_max_mah", "design_mah", "voltage_v", "current_ma", "instant_ma",
  "power_w", "temperature_c", "external", "charging", "cycles", "registry_unix",
  "energy_wh", "covered_s", "battery_temp_c", "battery_temp_max_c", "cpu_temp_c",
  "cpu_temp_max_c",
]

private func dischargeCSV(start: Date, percentages: [Int], closed: Bool = true) -> String {
  var rows = [baseHeader.joined(separator: ",")]
  let offsets = [0, 600, 2_400]
  for index in percentages.indices {
    let event = index == 0 ? "start" : (index == percentages.count - 1 && closed ? "stop" : "sample")
    let ui = percentages[index]
    let raw = Double(ui) - 0.75
    let covered = index == 0 ? 0 : offsets[index]
    let energy = index == 0 ? 0 : Double(covered) * 28 / 3_600
    let values: [String: String] = [
      "timestamp_utc": ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(offsets[index]))),
      "event": event, "source": "battery", "display": "on", "macos_pct": "\(ui)",
      "raw_pct": "\(raw)", "delta_pp": "0.75", "remaining_mah": "5000",
      "raw_max_mah": "6000", "design_mah": "6500", "voltage_v": "12.1",
      "current_ma": "-2300", "instant_ma": "-2300", "power_w": "28",
      "temperature_c": "31", "external": "0", "charging": "0", "cycles": "30",
      "registry_unix": "0", "energy_wh": "\(energy)", "covered_s": "\(covered)",
      "battery_temp_c": "31", "battery_temp_max_c": "33", "cpu_temp_c": "58",
      "cpu_temp_max_c": "72",
    ]
    rows.append(baseHeader.map { values[$0] ?? "" }.joined(separator: ","))
  }
  return rows.joined(separator: "\n") + "\n2026-"
}

private func chargeCSV(start: Date, percentages: [Int], closed: Bool = true) -> String {
  let temperatures = Array(baseHeader.suffix(4))
  let header = Array(baseHeader.dropLast(4)) + ["input_w", "adapter_w", "eta_min", "full"] + temperatures
  var rows = [header.joined(separator: ",")]
  let offsets = [0, 300, 900]
  for index in percentages.indices {
    let event = index == 0 ? "charge" : (index == percentages.count - 1 && closed ? "full" : "sample")
    let ui = percentages[index]
    let covered = index == 0 ? 0 : offsets[index]
    let values: [String: String] = [
      "timestamp_utc": ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(offsets[index]))),
      "event": event, "source": "ac", "display": "on", "macos_pct": "\(ui)",
      "raw_pct": "\(Double(ui) - 1)", "delta_pp": "1", "remaining_mah": "5000",
      "raw_max_mah": "6000", "design_mah": "6500", "voltage_v": "12",
      "current_ma": "-5000", "instant_ma": "-5000", "power_w": "-60",
      "temperature_c": "32", "external": "1", "charging": "1", "cycles": "30",
      "registry_unix": "0", "energy_wh": "\(Double(covered) / 60)",
      "covered_s": "\(covered)", "battery_temp_c": "32", "battery_temp_max_c": "34",
      "cpu_temp_c": "61", "cpu_temp_max_c": "75", "input_w": "93.4",
      "adapter_w": "140", "eta_min": index == percentages.count - 1 ? "65535" : "40",
      "full": event == "full" ? "1" : "0",
    ]
    rows.append(header.map { values[$0] ?? "" }.joined(separator: ","))
  }
  return rows.joined(separator: "\n") + "\n"
}

@MainActor private func textDescendant(_ root: NSView, value: String) -> NSTextField {
  if let field = root as? NSTextField, field.stringValue == value { return field }
  for child in root.subviews {
    if let match = optionalTextDescendant(child, value: value) { return match }
  }
  preconditionFailure("Missing text \(value)")
}

@MainActor private func optionalTextDescendant(_ root: NSView, value: String) -> NSTextField? {
  if let field = root as? NSTextField, field.stringValue == value { return field }
  for child in root.subviews {
    if let match = optionalTextDescendant(child, value: value) { return match }
  }
  return nil
}

@MainActor private func frame(_ view: NSView, in root: NSView) -> NSRect {
  view.convert(view.bounds, to: root)
}

@MainActor private func verifyIntegratedGeometry(
  _ archive: EDArchive,
  width: CGFloat,
  height: CGFloat
) {
  archive.frame = NSRect(x: 0, y: 0, width: width, height: height)
  archive.show(mode: 1)
  let follow: NSButton = descendant(archive, id: "archive.follow")
  follow.performClick(nil)
  archive.layoutSubtreeIfNeeded()

  let kpi: NSView = descendant(archive, id: "archive.kpi")
  let title = textDescendant(kpi, value: "Заряд macOS")
  let value = textDescendant(kpi, value: "40% → 100%")
  let detail = textDescendant(kpi, value: "Заряжено")
  expect(frame(title, in: archive).minY < frame(value, in: archive).minY,
         "KPI title must render above its value at width \(Int(width))")
  expect(frame(value, in: archive).minY < frame(detail, in: archive).minY,
         "KPI detail must render below its value at width \(Int(width))")

  let stages: NSTextField = descendant(archive, id: "archive.stages")
  guard let side = stages.superview,
        let scroll = side.subviews.compactMap({ $0 as? NSScrollView }).first,
        let list = scroll.documentView as? NSStackView else {
    preconditionFailure("Missing integrated archive sidebar")
  }
  let heading = textDescendant(side, value: "Сессии зарядки")
  let subheading = textDescendant(side, value: "Локальный CSV-архив")
  let headingFrame = frame(heading, in: archive)
  let subheadingFrame = frame(subheading, in: archive)
  let scrollFrame = frame(scroll, in: archive)
  let stagesFrame = frame(stages, in: archive)
  expect(headingFrame.minY < subheadingFrame.minY,
         "sidebar heading must render above its label at width \(Int(width))")
  expect(subheadingFrame.maxY + 4 <= scrollFrame.minY,
         "session list must begin below its label at width \(Int(width))")
  expect(scrollFrame.maxY + 6 <= stagesFrame.minY,
         "charge stages must follow sessions without overlap at width \(Int(width))")
  expect(stagesFrame.maxY <= archive.bounds.maxY - 7,
         "charge stages must not clip at width \(Int(width))")
  expect(scroll.frame.height <= list.frame.height + 1,
         "short session lists must not reserve a blank scrolling column at width \(Int(width))")

  list.layoutSubtreeIfNeeded()
  let visibleWidth = scroll.contentView.bounds.width
  for row in list.arrangedSubviews {
    let visibleFrame = row.convert(row.bounds, to: scroll.contentView)
    expect(visibleFrame.minX >= -0.5 && visibleFrame.maxX <= visibleWidth + 0.5,
           "session labels must not clip horizontally at width \(Int(width))")
    if let button = row as? NSButton {
      let availableLabelWidth = max(0, visibleFrame.width - 24)
      for line in button.title.split(separator: "\n", omittingEmptySubsequences: false) {
        let measured = NSAttributedString(
          string: String(line),
          attributes: [.font: button.font ?? NSFont.systemFont(ofSize: 11)]
        ).size().width
        expect(measured <= availableLabelWidth,
               "session text must fit without truncation at width \(Int(width))")
      }
    }
  }
  guard list.arrangedSubviews.count > 1, let older = list.arrangedSubviews[1] as? NSButton else {
    preconditionFailure("Missing selectable archive session row")
  }
  older.performClick(nil)
  let session: NSPopUpButton = descendant(archive, id: "archive.session")
  expect(session.indexOfSelectedItem == 1,
         "sidebar selection must remain interactive at width \(Int(width))")
  guard let selectedRow = list.arrangedSubviews[1] as? NSButton else {
    preconditionFailure("Missing selected archive session row")
  }
  expect(selectedRow.bezelStyle == .inline,
         "selected sessions must preserve multiline label geometry at width \(Int(width))")

  let compare: NSButton = descendant(archive, id: "archive.compare")
  compare.performClick(nil)
  let comparison: NSTextField = descendant(archive, id: "archive.comparison")
  let comparisonFrame = frame(comparison, in: archive)
  expect(!comparison.isHidden, "comparison must open at width \(Int(width))")
  expect(archive.bounds.insetBy(dx: 20, dy: 20).contains(comparisonFrame),
         "comparison must stay inside the archive at width \(Int(width))")

  archive.show(mode: 2)
  if let last = archive.charts.times.indices.last {
    archive.charts.select(index: last, pinned: false)
  }
  archive.layoutSubtreeIfNeeded()
  let balanceStages: NSTextField = descendant(archive, id: "archive.stages")
  expect(balanceStages.stringValue.contains("До номинала"),
         "balance stages must include the final line at width \(Int(width))")
  let lineCount = balanceStages.stringValue.components(separatedBy: "\n").count
  let lineHeight = ceil(balanceStages.font?.boundingRectForFont.height ?? 13)
  expect(balanceStages.frame.height >= CGFloat(lineCount) * lineHeight + 2,
         "balance stages must reserve every line at width \(Int(width))")
}

@main
struct ArchiveTest {
  @MainActor static func main() {
    let calendar = ISO8601DateFormatter()
    let d0 = calendar.date(from: "2026-01-01T08:00:00Z")!
    let d1 = calendar.date(from: "2026-01-02T08:00:00Z")!
    let c0 = calendar.date(from: "2026-01-03T08:00:00Z")!
    let c1 = calendar.date(from: "2026-01-04T08:00:00Z")!

    let archive = EDArchive(frame: .zero)
    archive.frame = NSRect(x: 0, y: 0, width: 1_140, height: 724)
    archive.layoutSubtreeIfNeeded()
    expect(archive.charts.superview === archive, "shared EDCharts must be mounted")

    var statuses: [String] = []
    var manual: [Bool] = []
    archive.onStatus = { statuses.append($0) }
    archive.onManualSelection = { manual.append($0) }

    archive.apply(changes: [
      ["name": "discharge-old.csv", "csv": dischargeCSV(start: d0, percentages: [100, 96, 88])],
      ["name": "discharge-new.csv", "csv": dischargeCSV(start: d1, percentages: [90, 86, 78])],
      ["name": "charge-old.csv", "csv": chargeCSV(start: c0, percentages: [20, 45, 80])],
      ["name": "charge-new.csv", "csv": chargeCSV(start: c1, percentages: [40, 70, 100])],
      ["name": "broken.csv", "csv": "not,a,battery,csv\n"],
    ], removed: [], errors: 2, battery: false)

    expect(archive.preferredMode == 1, "latest charge must select charge mode automatically")
    expect(statuses.last?.contains("Разряд: 2") == true, "status must count discharge sessions")
    expect(statuses.last?.contains("Заряд: 2") == true, "status must count charge sessions")
    expect(statuses.last?.contains("Не прочитано: 3") == true, "parse and feed errors must not be omitted")

    let kpi: NSView = descendant(archive, id: "archive.kpi")
    expect(abs(kpi.frame.height - 64) < 1, "KPI strip must be 64 points high")
    let session: NSPopUpButton = descendant(archive, id: "archive.session")
    let follow: NSButton = descendant(archive, id: "archive.follow")
    let compare: NSButton = descendant(archive, id: "archive.compare")
    let ranges: NSSegmentedControl = descendant(archive, id: "archive.ranges")
    expect(session.numberOfItems == 2, "discharge mode must expose every session")
    expect(!follow.isHidden, "session and follow controls belong to archive view")
    expect(!compare.isHidden && !ranges.isHidden, "compare and range controls belong to archive view")

    archive.show(mode: 0)
    expect(archive.preferredMode == 1, "show(mode:) must not overwrite automatic preferred mode")
    expect(archive.charts.dataKey.contains("discharge-new.csv") == true, "latest discharge must render")
    expect(archive.charts.plotViews.map(\.plot).count == 3, "discharge renders charge/power, delta, temperature")
    expect(archive.charts.times.count == 3, "partial trailing CSV row must be ignored")

    session.selectItem(at: 1)
    session.sendAction(session.action, to: session.target)
    expect(manual.last == true, "choosing a session reports manual selection")
    expect(archive.charts.dataKey.contains("discharge-old.csv") == true, "manual discharge selection renders")
    expect(!follow.isHidden, "follow action appears after manual selection")
    follow.performClick(nil)
    expect(manual.last == false, "follow latest reports automatic selection")
    expect(session.indexOfSelectedItem == 0, "follow latest restores newest session")

    ranges.selectedSegment = 1
    ranges.sendAction(ranges.action, to: ranges.target)
    expect(archive.charts.times.count == 2, "first range shows the first 30 minutes")
    ranges.selectedSegment = 2
    ranges.sendAction(ranges.action, to: ranges.target)
    expect(archive.charts.times.count == 2, "last range includes the final 30 minutes")
    ranges.selectedSegment = 0
    ranges.sendAction(ranges.action, to: ranges.target)

    compare.performClick(nil)
    let comparison: NSTextField = descendant(archive, id: "archive.comparison")
    expect(!comparison.isHidden, "compare action opens comparison")
    expect(comparison.stringValue.contains("discharge-new.csv"), "comparison includes selected session")
    expect(comparison.stringValue.contains("discharge-old.csv"), "comparison includes all comparable sessions")

    archive.show(mode: 1)
    expect(compare.title == "Сравнить", "changing tabs closes comparison and restores its control")
    expect(session.numberOfItems == 2, "charge mode must expose every charge session")
    expect(archive.charts.plotViews.map(\.plot).first?.lines.map(\.name).contains("В аккумулятор") == true,
           "charge chart preserves charge power semantics")
    session.selectItem(at: 1)
    session.sendAction(session.action, to: session.target)
    let selectedCharge = session.titleOfSelectedItem
    archive.show(mode: 2)
    expect(session.titleOfSelectedItem == selectedCharge, "charge selection is shared with history balance")
    expect(archive.charts.plotViews.map(\.plot).first?.lines.map(\.name) == ["На входе", "В аккумулятор", "Остальная нагрузка", "Номинал"],
           "historical balance renders all power channels without omission")
    expect(optionalDescendant(archive, id: "archive.stages", as: NSTextField.self)?.stringValue.contains("п. п./ч") == true,
           "charge ranges are available in historical views")

    verifyIntegratedGeometry(archive, width: 900, height: 494)
    verifyIntegratedGeometry(archive, width: 1_090, height: 798)
    verifyIntegratedGeometry(archive, width: 1_140, height: 798)

    let scrollingArchive = EDArchive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    let scrollingChanges = (0..<12).map { index -> [String: String] in
      let start = c1.addingTimeInterval(-Double(index) * 86_400)
      return [
        "name": "charge-scroll-\(index).csv",
        "csv": chargeCSV(start: start, percentages: [20, 50, 80]),
      ]
    }
    scrollingArchive.apply(changes: scrollingChanges, removed: [], errors: 0, battery: false)
    scrollingArchive.show(mode: 1)
    scrollingArchive.layoutSubtreeIfNeeded()
    let scrollingStages: NSTextField = descendant(scrollingArchive, id: "archive.stages")
    guard let scrollingSide = scrollingStages.superview,
          let scrollingView = scrollingSide.subviews.compactMap({ $0 as? NSScrollView }).first,
          let scrollingList = scrollingView.documentView as? NSStackView else {
      preconditionFailure("Missing scrolling archive sessions")
    }
    expect(scrollingList.frame.height > scrollingView.contentView.bounds.height,
           "long session archives must use vertical scrolling")
    scrollingView.contentView.scroll(to: NSPoint(
      x: 0,
      y: max(0, scrollingList.bounds.height - scrollingView.contentView.bounds.height)
    ))
    scrollingView.reflectScrolledClipView(scrollingView.contentView)
    guard let lastRow = scrollingList.arrangedSubviews.last as? NSButton else {
      preconditionFailure("Missing final scrolling session")
    }
    lastRow.performClick(nil)
    let scrollingPopup: NSPopUpButton = descendant(scrollingArchive, id: "archive.session")
    expect(scrollingPopup.indexOfSelectedItem == scrollingChanges.count - 1,
           "a scrolled session row must remain selectable")

    archive.apply(changes: [], removed: ["charge-old.csv"], errors: 0, battery: true)
    expect(session.numberOfItems == 1, "removed charge disappears from shared selection")
    expect(manual.last == false, "removing manual selection resumes follow latest")
    expect(statuses.last?.contains("Не прочитано: 1") == true, "unrepaired invalid files remain visible after feed errors clear")

    archive.apply(changes: [["name": "missing-payload.csv"]], removed: [], errors: 0, battery: true)
    expect(statuses.last?.contains("Не прочитано: 2") == true, "malformed feed changes must not be silently omitted")

    archive.apply(changes: [[
      "name": "discharge-latest.csv",
      "csv": dischargeCSV(start: calendar.date(from: "2026-01-05T08:00:00Z")!, percentages: [80, 75, 70]),
    ]], removed: [], errors: 0, battery: true)
    expect(archive.preferredMode == 0, "newest discharge must become automatic preferred mode")

    expect(archive.fittingSize.width >= 900, "archive has a 900 point minimum fitting width")
    expect(archive.fittingSize.height >= 404, "archive reserves content below shared toolbar/footer")

    let equalStop = EDArchive(frame: .zero)
    let equalDischargeStart = calendar.date(from: "2026-02-01T08:00:00Z")!
    let equalChargeStart = calendar.date(from: "2026-02-01T08:25:00Z")!
    equalStop.apply(changes: [
      ["name": "equal-discharge.csv", "csv": dischargeCSV(start: equalDischargeStart, percentages: [80, 75, 70])],
      ["name": "equal-charge.csv", "csv": chargeCSV(start: equalChargeStart, percentages: [40, 50, 60], closed: false)],
    ], removed: [], errors: 0, battery: false)
    expect(equalStop.preferredMode == 1, "an active charge wins an equal latest timestamp")
    equalStop.apply(changes: [], removed: [], errors: 0, battery: true)
    expect(equalStop.preferredMode == 0, "battery activity wins when equal charge data is not active")
    print("PASS: archive parsing, automatic mode, controls, ranges, compare, shared charge selection, balance")
  }
}
