import AppKit

@inline(__always) func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
  }
  print("PASS: \(message)")
}

@MainActor
func makePlots() -> [EDPlot] {
  [
    EDPlot(title: "Мощность · Вт", lines: [
      EDLine(name: "Вход", color: .systemOrange, values: [40, 42, nil, 44]),
      EDLine(name: "Аккумулятор", color: .systemGreen, values: [-12, -11, -10, -9], dashed: true),
    ]),
    EDPlot(title: "Температура · °C", lines: [
      EDLine(name: "Батарея", color: .systemCyan, values: [31, nil, nil, 32], dashed: true),
      EDLine(name: "CPU", color: .systemPink, values: [61, 62, 63, 64]),
    ]),
    EDPlot(title: "Разница · п. п.", lines: [
      EDLine(name: "macOS − контроллер", color: .systemPurple, values: [0.1, 0.2, 0.3, 0.4])
    ]),
  ]
}

@MainActor
func testLayoutSegmentsAndClipping() {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
  charts.display(key: "session-a", times: [1_000, 1_010, 1_020, 1_030], groups: [0, 0, 1, 1], plots: makePlots())
  charts.layoutSubtreeIfNeeded()

  expect(charts.clipsToBounds, "chart surface clips to its bounds")
  expect(charts.plotViews.count == 3, "three plots are vertically stacked")
  expect(charts.plotViews.allSatisfy(\.clipsToBounds), "every AppKit chart clips to bounds")
  expect(charts.plotViews.allSatisfy { charts.bounds.contains($0.frame) }, "plot frames stay inside current bounds")
  expect(zip(charts.plotViews, charts.plotViews.dropFirst()).allSatisfy { $0.frame.minY >= $1.frame.maxY }, "plots do not overlap")
  expect(charts.plotViews[0].segmentLengths(forLine: 0) == [2, 1], "groups and missing values split curves")
  expect(charts.plotViews[1].segmentLengths(forLine: 0) == [1, 1], "singletons survive segmentation")

  charts.frame = NSRect(x: 0, y: 0, width: 510, height: 400)
  charts.layoutSubtreeIfNeeded()
  expect(charts.plotViews.allSatisfy { charts.bounds.contains($0.frame) }, "resize uses fresh bounds without stale geometry")
}

@MainActor
func testCursorPinningAndDatasetLifecycle() {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
  var callbacks: [Int] = []
  charts.onCursor = { callbacks.append($0) }
  charts.display(key: "live", times: [10, 20, 30, 40], groups: [0, 0, 1, 1], plots: makePlots())
  expect(charts.selectedIndex == 3 && !charts.isPinned, "new dataset selects latest point without pinning")
  expect(callbacks.last == 3, "display reports the original latest array index")

  charts.hover(index: 1)
  expect(charts.selectedIndex == 1 && callbacks.last == 1, "hover synchronizes the shared cursor")
  charts.togglePin(index: 1)
  expect(charts.isPinned && charts.selectedIndex == 1, "click pins the hovered reading")
  charts.hover(index: 3)
  expect(charts.selectedIndex == 1, "hover cannot move a pinned cursor")

  let appended = makePlots().map { plot in
    EDPlot(title: plot.title, lines: plot.lines.map { line in
      EDLine(name: line.name, color: line.color, values: line.values + [line.values.last ?? nil], dashed: line.dashed)
    })
  }
  charts.display(key: "live", times: [10, 20, 30, 40, 50], groups: [0, 0, 1, 1, 1], plots: appended)
  expect(charts.selectedIndex == 1 && charts.isPinned, "append preserves a pinned reading")

  charts.handleKey("Escape")
  expect(charts.selectedIndex == 4 && !charts.isPinned, "Escape resumes automatic latest-point following")
  charts.display(key: "live", times: [10, 20, 30, 40, 50, 60], groups: [0, 0, 1, 1, 1, 1], plots: appended)
  expect(charts.selectedIndex == 5 && !charts.isPinned, "append auto-follows while unpinned")

  charts.handleKey("Home")
  charts.handleKey("ArrowRight")
  expect(charts.selectedIndex == 1 && charts.isPinned, "keyboard navigation pins and advances by chronological point")
  charts.display(key: "replacement", times: [300, 100, 200], groups: [0, 0, 0], plots: makePlots())
  expect(charts.selectedIndex == 0 && !charts.isPinned, "new dataset resets to its latest chronological original index")
  expect(callbacks.last == 0, "cursor callback keeps original array indexing after sorting")
}

@MainActor
func testZoomRestoreAnchorPanAndCallbacks() {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
  var zoomCallbacks: [Double] = []
  charts.onZoom = { zoomCallbacks.append($0) }
  charts.restore(degree: 4)
  charts.display(key: "zoom-a", times: [0, 25, 50, 75, 100], groups: [0, 0, 0, 0, 0], plots: makePlots())
  expect(abs(charts.degree - 4) < 0.0001, "restore applies zoom degree to the current dataset")
  expect(abs(charts.visibleRange.lowerBound - 37.5) < 0.0001 && abs(charts.visibleRange.upperBound - 62.5) < 0.0001, "restored zoom is centered when no position was saved")
  expect(zoomCallbacks.isEmpty, "restore and display do not emit user zoom callbacks")

  let before = charts.visibleRange
  let anchor = before.lowerBound + (before.upperBound - before.lowerBound) * 0.25
  charts.applyZoom(multiplier: 2, anchor: anchor, userInitiated: true)
  let after = charts.visibleRange
  let kept = after.lowerBound + (after.upperBound - after.lowerBound) * 0.25
  expect(abs(kept - anchor) < 0.0001, "pointer-anchored zoom preserves the exact time under the pointer")
  expect(abs(charts.degree - 8) < 0.0001 && zoomCallbacks.count == 1, "user zoom emits one degree callback")

  let panned = charts.visibleRange
  charts.pan(seconds: 5, userInitiated: true)
  expect(abs(charts.visibleRange.lowerBound - (panned.lowerBound + 5)) < 0.0001, "scroll and drag pan by an exact time delta")
  expect(zoomCallbacks.count == 2, "user pan reports the retained zoom degree")

  let preserved = charts.visibleRange
  charts.display(key: "zoom-a", times: [0, 25, 50, 75, 100, 125], groups: [0, 0, 0, 0, 0, 0], plots: makePlots())
  expect(abs(charts.visibleRange.lowerBound - preserved.lowerBound) < 0.0001 && abs(charts.visibleRange.upperBound - preserved.upperBound) < 0.0001, "append preserves a manual zoom window")

  charts.display(key: "zoom-b", times: [1_000, 1_100, 1_200, 1_300, 1_400], groups: [0, 0, 0, 0, 0], plots: makePlots())
  expect(abs(charts.degree - 8) < 0.0001, "restored degree also applies to future datasets")
  expect(zoomCallbacks.count == 2, "new datasets never emit zoom callbacks")

  charts.restore(degree: 1)
  charts.display(key: "zoom-c", times: [2_000, 2_100, 2_200], groups: [0, 0, 0], plots: makePlots())
  expect(charts.degree == 1 && charts.visibleRange == charts.domainRange, "restore degree one disables remembered zoom")
  charts.zoom(by: 2)
  expect(abs(charts.degree - 2) < 0.0001 && zoomCallbacks.last == 2, "public multiplier greater than one zooms in")
  charts.resetZoom()
  expect(charts.degree == 1 && charts.visibleRange == charts.domainRange && zoomCallbacks.last == 1, "reset returns to follow mode and reports the user change")
}

@MainActor
func testZoomedCurveKeepsBoundaryNeighbors() {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 620, height: 400))
  let plot = EDPlot(title: "Редкие точки", lines: [
    EDLine(name: "Линия", color: .systemOrange, values: [0, 100])
  ])
  charts.restore(degree: 2)
  charts.display(key: "sparse", times: [0, 100], groups: [0, 0], plots: [plot, plot])
  expect(charts.plotViews[0].drawingSegmentLengths(forLine: 0) == [2], "zoom keeps neighboring points so sparse curves cross the visible window")
  expect(charts.plotViews[0].drawingValueRange == 0...100, "zoomed sparse curves keep a scale derived from their boundary neighbors")
}

@MainActor
func testNativeMouseAndKeyboardEvents() {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 620, height: 500))
  let window = NSWindow(
    contentRect: charts.frame,
    styleMask: [.borderless],
    backing: .buffered,
    defer: false)
  window.contentView = charts
  charts.display(key: "events", times: [10, 20, 30, 40], groups: [0, 0, 0, 0], plots: makePlots())
  charts.layoutSubtreeIfNeeded()
  let plot = charts.plotViews[0]

  func mouse(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
    let point = plot.convert(NSPoint(x: x, y: plot.chartRect.midY), to: nil)
    return NSEvent.mouseEvent(
      with: type,
      location: point,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: 1,
      pressure: 1)!
  }

  plot.mouseMoved(with: mouse(.mouseMoved, x: plot.chartRect.minX))
  expect(charts.selectedIndex == 0 && !charts.isPinned, "native mouse hover selects the nearest original point")
  plot.mouseDown(with: mouse(.leftMouseDown, x: plot.chartRect.minX))
  plot.mouseUp(with: mouse(.leftMouseUp, x: plot.chartRect.minX))
  expect(charts.selectedIndex == 0 && charts.isPinned, "native click pins the synchronized cursor")
  plot.mouseMoved(with: mouse(.mouseMoved, x: plot.chartRect.maxX))
  expect(charts.selectedIndex == 0, "native hover leaves a pinned cursor unchanged")

  let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
  let rightEvent = NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: [],
    timestamp: 0,
    windowNumber: window.windowNumber,
    context: nil,
    characters: right,
    charactersIgnoringModifiers: right,
    isARepeat: false,
    keyCode: 124)!
  plot.keyDown(with: rightEvent)
  expect(charts.selectedIndex == 1 && charts.isPinned, "native arrow key advances the pinned cursor")

  let escapeEvent = NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: [],
    timestamp: 0,
    windowNumber: window.windowNumber,
    context: nil,
    characters: "\u{1b}",
    charactersIgnoringModifiers: "\u{1b}",
    isARepeat: false,
    keyCode: 53)!
  plot.keyDown(with: escapeEvent)
  expect(charts.selectedIndex == 3 && !charts.isPinned, "native Escape restores latest-point follow")
  charts.restore(degree: 2)
  let initial = charts.visibleRange
  let degree = charts.degree
  func scroll(x: Int32, y: Int32) {
    let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                     wheel1: y, wheel2: x, wheel3: 0)!
    cg.flags = []
    plot.scrollWheel(with: NSEvent(cgEvent: cg)!)
  }
  scroll(x: 40, y: 2)
  let past = charts.visibleRange
  expect(past.lowerBound < initial.lowerBound && past.upperBound < initial.upperBound,
         "positive horizontal trackpad delta reveals earlier times")
  scroll(x: -40, y: -2)
  expect(abs(charts.visibleRange.lowerBound - initial.lowerBound) < 0.0001 &&
         abs(charts.degree - degree) < 0.0001, "reverse swipe restores time without zooming")
  scroll(x: 1, y: 40)
  expect(charts.visibleRange.lowerBound > initial.lowerBound, "vertical scrolling keeps its direction")
  window.close()
}

@MainActor
func testFullDayRenderingBudget() {
  let count = 8_640
  let times = (0..<count).map { 1_800_000_000 + Double($0 * 10) }
  let groups = Array(repeating: 0, count: count)
  let a = (0..<count).map { index in 50 + 20 * sin(Double(index) / 180) }
  let b = (0..<count).map { index in 30 + 8 * cos(Double(index) / 130) }
  let plots = (0..<4).map { plot in
    EDPlot(title: "Плот \(plot + 1)", lines: [
      EDLine(name: "A", color: .systemOrange, values: a),
      EDLine(name: "B", color: .systemGreen, values: b, dashed: true),
    ])
  }
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 720, height: 560))
  charts.display(key: "full-day", times: times, groups: groups, plots: plots)
  charts.layoutSubtreeIfNeeded()
  guard let bitmap = charts.bitmapImageRepForCachingDisplay(in: charts.bounds) else {
    expect(false, "full-day bitmap allocation")
    return
  }
  let started = CFAbsoluteTimeGetCurrent()
  charts.cacheDisplay(in: charts.bounds, to: bitmap)
  let milliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1_000
  print(String(format: "METRIC: full-day native render %.2f ms for %d samples × 8 lines", milliseconds, count))
  expect(milliseconds < 1_500, "full-day native render stays inside the standalone budget")
}

@MainActor
func testLegendMarkersRenderingAndScreenshot() throws {
  let charts = EDCharts(frame: NSRect(x: 0, y: 0, width: 720, height: 560))
  let fourth = EDPlot(title: "Ток · А", lines: [
    EDLine(name: "Ток", color: .systemYellow, values: [1, 2, 3, 4])
  ])
  charts.display(key: "render", times: [1_800_000_000, 1_800_000_010, 1_800_000_020, 1_800_000_030], groups: [0, 0, 1, 1], plots: makePlots() + [fourth])
  charts.layoutSubtreeIfNeeded()
  charts.displayIfNeeded()

  expect(charts.plotViews.count == 4, "all supported four vertically stacked plots render")
  expect(charts.plotViews[0].legendButtons.count == 2, "each colored legend is a real toggle button")
  expect(charts.plotViews[0].selectedMarkerCount == 2, "cursor has one actual marker per visible reading")
  expect(charts.plotViews[0].selectedReadingText.contains("44") && charts.plotViews[0].selectedReadingText.contains("−9"), "selected readings are visible in the compact header")

  charts.plotViews[0].legendButtons[0].performClick(nil)
  charts.plotViews[0].displayIfNeeded()
  expect(!charts.plotViews[0].lineEnabled(at: 0), "legend click hides its series")
  expect(charts.plotViews[0].selectedMarkerCount == 1, "hidden series removes its cursor marker")

  guard let bitmap = charts.bitmapImageRepForCachingDisplay(in: charts.bounds) else {
    expect(false, "bitmap allocation")
    return
  }
  charts.cacheDisplay(in: charts.bounds, to: bitmap)
  var coloredPixels = 0
  for y in 0..<bitmap.pixelsHigh {
    for x in 0..<bitmap.pixelsWide {
      guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
      if color.saturationComponent > 0.35 && color.brightnessComponent > 0.45 { coloredPixels += 1 }
    }
  }
  expect(coloredPixels > 200, "native renderer paints colored curves, legends, and markers")
  let target = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.temporaryDirectory.appendingPathComponent("charts-\(UUID().uuidString).png").path
  guard let png = bitmap.representation(using: .png, properties: [:]) else {
    expect(false, "PNG encoding")
    return
  }
  try png.write(to: URL(fileURLWithPath: target))
  print("SCREENSHOT: \(target)")

  charts.frame = NSRect(x: 0, y: 0, width: 510, height: 400)
  charts.layoutSubtreeIfNeeded()
  guard let minimumBitmap = charts.bitmapImageRepForCachingDisplay(in: charts.bounds) else {
    expect(false, "minimum bitmap allocation")
    return
  }
  charts.cacheDisplay(in: charts.bounds, to: minimumBitmap)
  let targetURL = URL(fileURLWithPath: target)
  let minimumTarget = targetURL.deletingPathExtension().path + "-min.png"
  guard let minimumPNG = minimumBitmap.representation(using: .png, properties: [:]) else {
    expect(false, "minimum PNG encoding")
    return
  }
  try minimumPNG.write(to: URL(fileURLWithPath: minimumTarget))
  expect(charts.plotViews.allSatisfy { charts.bounds.contains($0.frame) && $0.chartRect.height > 20 }, "four plots remain usable at the 510×400 left-pane minimum")
  print("SCREENSHOT: \(minimumTarget)")
}

@main
struct ChartsTest {
  @MainActor static func main() throws {
    _ = NSApplication.shared
    testLayoutSegmentsAndClipping()
    testCursorPinningAndDatasetLifecycle()
    testZoomRestoreAnchorPanAndCallbacks()
    testZoomedCurveKeepsBoundaryNeighbors()
    testNativeMouseAndKeyboardEvents()
    testFullDayRenderingBudget()
    try testLegendMarkersRenderingAndScreenshot()
    print("PASS: ChartsTest")
  }
}