import AppKit

@MainActor
private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
  }
  print("PASS: \(message)")
}

private func process(_ index: Int) -> TelemetryWireProcess {
  TelemetryWireProcess(
    pid: Int32(index + 10), startIdentity: UInt64(index + 100),
    displayName: "Процесс \(index)", cpuPercent: Double(index),
    residentBytes: UInt64(100 - index) * 1_048_576)
}

private func item(
  sequence: UInt64, milliseconds: Int64, watts: Double?, state: TelemetryWirePowerState,
  battery: Double?, cpu: Double?, gap: UInt64 = 0,
  processes: [TelemetryWireProcess] = []
) -> TelemetryWireSequencedSample {
  TelemetryWireSequencedSample(
    sequence: sequence,
    sample: TelemetryWireSample(
      wallTimeUnixMilliseconds: milliseconds,
      continuousNanoseconds: sequence * 10_000_000_000,
      source: "test",
      power: TelemetryWirePower(registryTimestamp: sequence, watts: watts, state: state),
      batteryPowerWatts: battery,
      batteryCurrentMilliamps: nil,
      gapBeforeNanoseconds: gap,
      temperatures: TelemetryWireTemperatures(batteryC: 31, cpuC: cpu),
      processes: processes))
}

@MainActor
private func drainMainQueue() {
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
}

@MainActor
private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() && Date() < deadline {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
  }
  return condition()
}

@main
struct LiveCheck {
  @MainActor
  static func main() {
    L10n.language = "ru"
    let _ = NSApplication.shared
    let live = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    var status = ""
    live.onStatus = { status = $0 }
    let first = item(
      sequence: 1, milliseconds: 1_800_000_000_000, watts: 41.25, state: .reset,
      battery: 12, cpu: 61, processes: [process(1), process(2)])
    let second = item(
      sequence: 2, milliseconds: 1_800_000_010_000, watts: 42, state: .fresh,
      battery: -8, cpu: 62, processes: [process(3)])
    live.apply(LiveFeedBatch(generation: 9, reset: true, samples: [first]))
    live.apply(LiveFeedBatch(generation: 9, reset: false, samples: [second]))
    drainMainQueue()

    require(live.sampleCount == 2, "paged batches merge immediately")
    require(live.charts.displayCount == 1, "paged delivery coalesces one chart projection")
    require(live.charts.times.count == 2, "chart receives complete coalesced history")
    require(live.charts.plotViews.count == 2, "power and temperature plots share one timeline")
    require(live.selectedSequence == 2, "unfixed selection follows the newest sample")
    require(live.kpiValues == ["42,00 Вт", "-8,00 Вт", "62,0 °C", "1"], "2.3 KPI values use the selected moment")
    require(live.kpiDetails == ["Свежий замер", "Разряжается", "В выбранный момент", "Снимок CPU/RAM"], "2.3 KPI detail semantics are preserved")
    require(status == "Локальный агент · 24 часа в RAM", "footer status is delegated to the parent")
    live.layoutSubtreeIfNeeded()
    require(abs(live.kpiStrip.frame.height - 64) < 0.5, "compact KPI strip is exactly 64 points")

    let paged = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    var issued = 0
    let feed = LiveFeed(request: { _ in
      let start = issued * 64
      issued += 1
      return TelemetryPageResponse(generation: 77, reset: start == 0,
        samples: LiveFixture.batch(start: start, count: 64).samples, hasMore: issued < 12)
    }, pollDelay: 10) { paged.apply($0) }
    feed.start()
    let deadline = Date().addingTimeInterval(3)
    while paged.charts.times.count < 768 && Date() < deadline { drainMainQueue() }
    feed.stop()
    print("PROJECTIONS", paged.charts.displayCount)
    require(paged.sampleCount == 768 && paged.charts.times.count == 768,
            "all serial pages reach the chart")
    require(paged.charts.displayCount <= 2, "avoid rebuilding history for every socket page")

    let selected = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    let many = (0..<35).map(process)
    let pinned = item(
      sequence: 10, milliseconds: 1_800_000_100_000, watts: 40, state: .fresh,
      battery: 4, cpu: 55, processes: many)
    let newer = item(
      sequence: 11, milliseconds: 1_800_000_110_000, watts: 41, state: .fresh,
      battery: 5, cpu: 56, processes: [process(1)])
    selected.apply(LiveFeedBatch(generation: 10, reset: true, samples: [pinned, newer]))
    drainMainQueue()
    selected.charts.togglePin(index: 0)
    let appended = item(
      sequence: 12, milliseconds: 1_800_000_120_000, watts: 42, state: .fresh,
      battery: 6, cpu: 57,
      processes: [
        TelemetryWireProcess(
          pid: 999, startIdentity: 999, displayName: "Новый процесс",
          cpuPercent: 99, residentBytes: 999 * 1_048_576)
      ])
    selected.apply(LiveFeedBatch(generation: 10, reset: false, samples: [appended]))
    drainMainQueue()
    require(selected.selectedSequence == 10, "paged append preserves the selected time")

    func descendants<T>(of type: T.Type, in root: NSView) -> [T] {
      var result = root is T ? [root as! T] : []
      for child in root.subviews { result.append(contentsOf: descendants(of: type, in: child)) }
      return result
    }
    let tables = descendants(of: NSTableView.self, in: selected)
    selected.layoutSubtreeIfNeeded()
    let exactDividers = descendants(of: NSView.self, in: selected).filter { view in
      guard let components = view.layer?.backgroundColor?.components, components.count >= 3 else {
        return false
      }
      return abs(components[0] - 0.188) < 0.002
        && abs(components[1] - 0.212) < 0.002
        && abs(components[2] - 0.239) < 0.002
    }
    require(exactDividers.count >= 4, "compact dividers use exact #30363d")
    require(tables.count == 1, "process snapshot is rendered in one native table")
    let table = tables[0]
    require(table.numberOfRows == 30, "process table is bounded to TOP-30")
    func text(_ row: Int, _ identifier: String) -> String {
      guard let column = table.tableColumns.first(where: { $0.identifier.rawValue == identifier }),
        let view = table.delegate?.tableView?(table, viewFor: column, row: row)
          as? NSTextField
      else { return "" }
      return view.stringValue
    }
    require(text(0, "name") == "Процесс 34" && text(29, "name") == "Процесс 5", "CPU defaults to descending TOP-30")
    require((0..<30).allSatisfy { !text($0, "name").contains("Новый процесс") }, "pinned TOP snapshot survives append")

    require(table.headerView != nil && table.sortDescriptors.first?.key == "cpu" && table.sortDescriptors.first?.ascending == false,
      "CPU descending is selected in the native header")
    require(!descendants(of: NSButton.self, in: selected).contains { $0.identifier?.rawValue.hasPrefix("live.sort.") == true }, "no duplicate sort bar")
    func clickHeader(_ index: Int) {
      let column = table.tableColumns[index]
      guard let prototype = column.sortDescriptorPrototype else { require(false,"sortable header");return }
      if let current = table.sortDescriptors.first, current.key == prototype.key {
        table.sortDescriptors = [current.reversedSortDescriptor as! NSSortDescriptor]
      } else { table.sortDescriptors = [prototype] }
    }
    clickHeader(1)
    require(text(0, "name") == "Процесс 5" && text(29, "name") == "Процесс 34", "CPU toggles to ascending within TOP-30")
    clickHeader(2)
    require(text(0, "name") == "Процесс 0", "RAM selects descending order first")
    clickHeader(2)
    require(text(0, "name") == "Процесс 29", "RAM toggles to ascending within TOP-30")
    require(selected.selectedSequence == 10, "sorting does not lose selected time")

    for width in [900.0, 1_090.0, 1_140.0] {
      let geometryLive = EDLive(frame: NSRect(x: 0, y: 0, width: width, height: 494))
      geometryLive.apply(LiveFeedBatch(generation: 15, reset: true, samples: [pinned]))
      drainMainQueue()
      geometryLive.layoutSubtreeIfNeeded()
      guard let title = descendants(of: NSTextField.self, in: geometryLive).first(where: {
        $0.stringValue == "Процессы в выбранный момент"
      }) else {
        require(false, "process title exists at width \(Int(width))")
        return
      }
      let titleFrame = geometryLive.convert(title.bounds, from: title)
      let header = geometryLive.processTable.headerView!
      let cpuFrame = geometryLive.convert(header.headerRect(ofColumn: 1), from: header)
      let ramFrame = geometryLive.convert(header.headerRect(ofColumn: 2), from: header)
      require(
        !titleFrame.intersects(cpuFrame.union(ramFrame)),
        "process title and sort controls never overlap at width \(Int(width))")
      guard let processScroll = descendants(of: NSScrollView.self, in: geometryLive).first(where: {
        $0.documentView === geometryLive.processTable
      }) else {
        require(false, "process scroll container exists at width \(Int(width))")
        return
      }
      require(
        processScroll.scrollerStyle == .legacy && !processScroll.autohidesScrollers,
        "process table keeps a visible reserved scrollbar at width \(Int(width))")
      guard let pidIndex = geometryLive.processTable.tableColumns.firstIndex(where: {
        $0.identifier.rawValue == "pid"
      }) else {
        require(false, "PID column exists at width \(Int(width))")
        return
      }
      let pidRect = geometryLive.processTable.rect(ofColumn: pidIndex)
      let columnWidths = geometryLive.processTable.tableColumns.enumerated().map { index, column in
        let rect = geometryLive.processTable.rect(ofColumn: index)
        return "\(column.identifier.rawValue)=\(column.width)[\(rect.minX),\(rect.maxX)]"
      }.joined(separator: ",")
      require(
        pidRect.maxX <= processScroll.documentVisibleRect.maxX + 0.5,
        "PID column stays outside the scrollbar gutter at width \(Int(width)): pidMax=\(pidRect.maxX), visibleMax=\(processScroll.documentVisibleRect.maxX), columns=\(columnWidths)")
      let cpuRect = geometryLive.processTable.rect(ofColumn: 1)
      let ramRect = geometryLive.processTable.rect(ofColumn: 2)
      require(
        cpuRect.width >= 65 && ramRect.width >= 80,
        "CPU and RAM text columns remain legible at width \(Int(width))")
      geometryLive.processTable.scrollRowToVisible(geometryLive.processTable.numberOfRows - 1)
      geometryLive.layoutSubtreeIfNeeded()
      let lastRow = geometryLive.processTable.rect(
        ofRow: geometryLive.processTable.numberOfRows - 1)
      let visibleRows = geometryLive.processTable.visibleRect
      require(
        visibleRows.minY <= lastRow.minY + 0.5 && visibleRows.maxY >= lastRow.maxY - 0.5,
        "process table can reveal its last TOP-30 row at width \(Int(width))")
    }

    selected.apply(LiveFeedBatch(generation: 11, reset: true, samples: []))
    drainMainQueue()
    let emptyLabels = descendants(of: NSTextField.self, in: selected).filter {
      $0.stringValue == "Ожидание оперативных данных…"
    }
    require(selected.sampleCount == 0 && selected.selectedSequence == nil, "empty generation reset clears history and time selection")
    require(selected.kpiStrip.isHidden && emptyLabels.count == 1 && !emptyLabels[0].isHidden, "empty state replaces KPI and workspace")
    require(table.numberOfRows == 0, "empty reset clears stale process rows")
    require(selected.charts.times.isEmpty == true, "empty reset clears chart data")

    let segmented = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    let segments = [
      item(sequence: 1, milliseconds: 1_800_001_000_000, watts: 40, state: .fresh, battery: 1, cpu: 50),
      item(sequence: 2, milliseconds: 1_800_001_010_000, watts: nil, state: .missing, battery: 2, cpu: 51),
      item(sequence: 3, milliseconds: 1_800_001_020_000, watts: 42, state: .reset, battery: 0, cpu: 52),
      item(sequence: 4, milliseconds: 1_800_001_050_000, watts: 43, state: .fresh, battery: -1, cpu: 53, gap: 30_000_000_000),
    ]
    segmented.apply(LiveFeedBatch(generation: 12, reset: true, samples: segments))
    drainMainQueue()
    let segmentDisplay = segmented.charts
    require(segmentDisplay.groups == [0, 0, 1, 2], "reset and explicit gaps split chart continuity")
    require(segmentDisplay.plotViews[0].plot.lines[0].values == [40, nil, 42, 43], "missing input remains an empty chart value")
    segmented.charts.togglePin(index: 2)
    require(segmented.kpiValues[0] == "42,00 Вт" && segmented.kpiDetails[0] == "Нет свежего замера", "reset power is visible but not labelled fresh")
    require(segmented.kpiDetails[1] == "Нет обмена", "zero battery power preserves neutral flow semantics")

    let negativeZero = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    negativeZero.apply(LiveFeedBatch(
      generation: 13, reset: true,
      samples: [
        item(
          sequence: 1, milliseconds: 1_800_002_000_000, watts: -0.0, state: .fresh,
          battery: -0.0, cpu: -0.0)
      ]))
    drainMainQueue()
    require(negativeZero.kpiValues == ["0,00 Вт", "0,00 Вт", "0,0 °C", "0"], "KPI formatting normalizes signed zero like 2.3")

    let hostileName = "x" + String(repeating: "\u{301}", count: 1_000)
    let boundedText = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    let hostileProcess = TelemetryWireProcess(
      pid: 77, startIdentity: 77, displayName: hostileName,
      cpuPercent: .nan, residentBytes: 1_048_576)
    boundedText.apply(LiveFeedBatch(
      generation: 14, reset: true,
      samples: [
        item(
          sequence: 1, milliseconds: 1_800_003_000_000, watts: 1, state: .fresh,
          battery: 1, cpu: 1, processes: [hostileProcess])
      ]))
    drainMainQueue()
    let boundedTable = descendants(of: NSTableView.self, in: boundedText)[0]
    let boundedNameColumn = boundedTable.tableColumns.first { $0.identifier.rawValue == "name" }!
    let boundedCPUColumn = boundedTable.tableColumns.first { $0.identifier.rawValue == "cpu" }!
    let boundedName = (boundedTable.delegate?.tableView?(boundedTable, viewFor: boundedNameColumn, row: 0) as? NSTextField)?.stringValue ?? ""
    let boundedCPU = (boundedTable.delegate?.tableView?(boundedTable, viewFor: boundedCPUColumn, row: 0) as? NSTextField)?.stringValue ?? ""
    require(boundedName.unicodeScalars.count <= 256, "process names are bounded by Unicode scalar storage")
    require(boundedCPU == "0,0", "non-finite process CPU is normalized before sorting and display")

    let precise = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    let closeBytes = (0...1).map { offset in
      TelemetryWireProcess(pid: Int32(offset + 1), startIdentity: 1,
        displayName: "row-\(offset)", cpuPercent: 1, residentBytes: (UInt64(1) << 54) + UInt64(offset))
    }
    let exact = item(sequence: 1, milliseconds: 1234, watts: 1, state: .fresh,
                     battery: 1, cpu: 1, processes: closeBytes)
    precise.apply(LiveFeedBatch(generation: 1, reset: true, samples: [exact]))
    drainMainQueue()
    let exactTable = precise.processTable
    exactTable.sortDescriptors = [NSSortDescriptor(key: "ram", ascending: false)]
    let leader = exactTable.delegate?.tableView?(exactTable, viewFor: exactTable.tableColumns[0], row: 0) as? NSTextField
    require(leader?.stringValue == "row-1", "RAM ordering keeps all UInt64 bits")
    require(MemoryLayout<EDLiveProcessProjection>.stride <= 24, "compact viewer readings fit 24 bytes")

    let full = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    for start in stride(from: 0, to: 8_640, by: 256) {
      full.apply(LiveFixture.batch(start: start, count: min(256, 8_640 - start)))
    }
    require(full.sampleCount == 8_640, "typed live history reaches the exact 24-hour bound")
    drainMainQueue()
    require(full.charts.displayCount == 1, "all 34 full-load pages coalesce into one chart delivery")
    require(full.selectedSequence == 8_640, "full-load follow selects the newest sequence")
    let oversizedProcesses = (0..<70).map(process)
    let bounded = item(
      sequence: 8_641, milliseconds: 1_800_086_410_000, watts: 50, state: .fresh,
      battery: 2, cpu: 60, processes: oversizedProcesses)
    full.apply(LiveFeedBatch(generation: 77, reset: false, samples: [bounded]))
    drainMainQueue()
    require(full.sampleCount == 8_640 && full.selectedSequence == 8_641, "history evicts only beyond 8640 while following latest")
    require(full.kpiValues[3] == "60", "RAM projection caps each process snapshot at 60")

    let staged = EDLive(frame: NSRect(x: 0, y: 0, width: 900, height: 494))
    staged.apply(LiveFeedBatch(generation: 2, reset: true, samples: [first], hasMore: true))
    drainMainQueue()
    staged.apply(LiveFeedBatch(generation: 2, reset: false, samples: [second], hasMore: true))
    require(waitUntil(timeout: 1.5) { staged.charts.times.count == 2 },
            "stalled transfer reveals the last received page")
    staged.apply(LiveFeedBatch(generation: 2, reset: false, samples: [pinned], hasMore: true))
    staged.apply(LiveFeedBatch(generation: 3, reset: true, samples: []))
    RunLoop.main.run(until: Date().addingTimeInterval(0.55))
    require(staged.sampleCount == 0 && staged.processTable.numberOfRows == 0 && staged.charts.times.isEmpty,
            "generation reset drops staged samples and cached rows")
    let renamed = TelemetryWireProcess(pid: 11, startIdentity: 101, displayName: "changed",
                                       cpuPercent: 99, residentBytes: 123)
    let changed = item(sequence: 3, milliseconds: 1_800_000_020_000, watts: 1, state: .fresh,
                       battery: 1, cpu: 1, processes: [renamed])
    staged.apply(LiveFeedBatch(generation: 4, reset: true, samples: [first, changed]))
    drainMainQueue()
    let names = staged.processTable
    func title(_ index: Int) -> String? {
      (names.delegate?.tableView?(names, viewFor: names.tableColumns[0], row: index) as? NSTextField)?.stringValue
    }
    staged.charts.togglePin(index: 0)
    require(title(1) == "Процесс 1", "older timestamp retains the original process name")
    staged.charts.handleKey("End")
    require(title(0) == "changed", "moving the cursor replaces the visible ranking")

    let fixture = LiveFixture.batch(start: 10, count: 3)
    require(fixture.samples.map(\.sequence) == [11, 12, 13], "full-day fixture sequences start at start plus one")
    require(fixture.samples.allSatisfy { $0.sample.processes.count == 60 }, "full-day fixture carries 60 typed processes")
  }
}