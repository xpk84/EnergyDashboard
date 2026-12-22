import AppKit

private extension NSColor {
  static let edChartBackground = NSColor(srgbRed: 17 / 255, green: 20 / 255, blue: 25 / 255, alpha: 1)
  static let edChartDivider = NSColor(srgbRed: 48 / 255, green: 54 / 255, blue: 61 / 255, alpha: 1)
  static let edChartGrid = NSColor(srgbRed: 50 / 255, green: 56 / 255, blue: 64 / 255, alpha: 1)
  static let edChartMuted = NSColor(srgbRed: 163 / 255, green: 175 / 255, blue: 191 / 255, alpha: 1)
  static let edChartCursor = NSColor(srgbRed: 195 / 255, green: 204 / 255, blue: 215 / 255, alpha: 0.88)
}

@MainActor
final class EDChartPlotView: NSView {
  weak var surface: EDCharts?
  let plotIndex: Int
  private(set) var plot: EDPlot
  private(set) var enabled: [Bool]
  private var segments: [[[Int]]] = []
  private var tracking: NSTrackingArea?
  private var dragStart: NSPoint?
  private var dragRange: ClosedRange<Double>?
  private var dragMoved = false
  private(set) var legendButtons: [NSButton] = []

  private static let timeFormatter = DateFormatter()
  private static let secondsFormatter = DateFormatter()
  private static let dateFormatter = DateFormatter()
  private static var formatterSignature = ""

  init(plotIndex: Int, plot: EDPlot, surface: EDCharts) {
    self.plotIndex = plotIndex
    self.plot = plot
    self.surface = surface
    self.enabled = Array(repeating: true, count: plot.lines.count)
    super.init(frame: .zero)
    clipsToBounds = true
    wantsLayer = true
    layer?.backgroundColor = NSColor.edChartBackground.cgColor
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    rebuildSegments()
    rebuildLegendButtons()
  }

  required init?(coder: NSCoder) {
    nil
  }

  override var isOpaque: Bool { true }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  var selectedMarkerCount: Int {
    guard let surface, let selected = surface.selectedIndex,
      surface.times.indices.contains(selected), surface.visibleRange.contains(surface.times[selected])
    else { return 0 }
    return plot.lines.indices.reduce(into: 0) { count, index in
      if enabled[index], selected < plot.lines[index].values.count,
        plot.lines[index].values[selected] != nil
      {
        count += 1
      }
    }
  }

  var selectedReadingText: String {
    guard let surface, let selected = surface.selectedIndex else { return "" }
    return plot.lines.indices.compactMap { index in
      guard enabled[index], selected < plot.lines[index].values.count,
        let value = plot.lines[index].values[selected]
      else { return nil }
      return "\(plot.lines[index].name) \(Self.format(value))"
    }.joined(separator: " · ")
  }

  var drawingValueRange: ClosedRange<Double>? {
    let values = drawingValues
    guard let low = values.min(), let high = values.max() else { return nil }
    return low...high
  }

  var chartRect: NSRect {
    let top: CGFloat = bounds.height < 125 ? 35 : 40
    return NSRect(
      x: 43,
      y: top,
      width: max(1, bounds.width - 57),
      height: max(1, bounds.height - top - 22))
  }

  func replace(plot: EDPlot, resetToggles: Bool) {
    dragStart = nil
    dragRange = nil
    dragMoved = false
    let oldLines = self.plot.lines
    let oldEnabled = enabled
    self.plot = plot
    enabled = plot.lines.indices.map { index in
      guard !resetToggles, index < oldEnabled.count, index < oldLines.count,
        oldLines[index].name == plot.lines[index].name
      else { return true }
      return oldEnabled[index]
    }
    rebuildSegments()
    rebuildLegendButtons()
    needsLayout = true
    needsDisplay = true
  }

  func segmentLengths(forLine index: Int) -> [Int] {
    guard segments.indices.contains(index) else { return [] }
    return segments[index].map(\.count)
  }

  func drawingSegmentLengths(forLine index: Int) -> [Int] {
    guard segments.indices.contains(index) else { return [] }
    return segments[index].compactMap { segment in
      let count = drawingIndices(for: segment).count
      return count == 0 ? nil : count
    }
  }

  func lineEnabled(at index: Int) -> Bool {
    enabled.indices.contains(index) && enabled[index]
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 9
    let y: CGFloat = bounds.height < 125 ? 18 : 20
    for button in legendButtons {
      let width = min(max(42, button.intrinsicContentSize.width), max(42, bounds.width - x - 8))
      button.frame = NSRect(x: x, y: y, width: width, height: 17)
      x += width + 7
      if x >= bounds.width - 40 { break }
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(chartRect, cursor: .crosshair)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.edChartBackground.setFill()
    dirtyRect.fill()
    drawHeader()
    drawChart()
    NSColor.edChartDivider.setStroke()
    let divider = NSBezierPath()
    divider.move(to: NSPoint(x: 0, y: bounds.maxY - 0.5))
    divider.line(to: NSPoint(x: bounds.maxX, y: bounds.maxY - 0.5))
    divider.lineWidth = 1
    divider.stroke()
  }

  override func mouseMoved(with event: NSEvent) {
    guard dragStart == nil, let index = nearestIndex(for: event) else { return }
    surface?.hover(index: index)
  }

  override func mouseExited(with event: NSEvent) {
    if dragStart == nil { surface?.leaveCursor() }
  }

  override func mouseDown(with event: NSEvent) {
    guard event.buttonNumber == 0 else { return }
    window?.makeFirstResponder(self)
    dragStart = convert(event.locationInWindow, from: nil)
    dragRange = surface?.visibleRange
    dragMoved = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let surface, let start = dragStart, let original = dragRange else { return }
    let point = convert(event.locationInWindow, from: nil)
    let deltaX = point.x - start.x
    if abs(deltaX) > 4 { dragMoved = true }
    guard dragMoved else { return }
    let span = original.upperBound - original.lowerBound
    let timeWidth = max(1, chartRect.insetBy(dx: min(4, chartRect.width / 4), dy: 0).width)
    let seconds = -Double(deltaX / timeWidth) * span
    surface.setVisibleFromDrag(original: original, seconds: seconds)
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      dragStart = nil
      dragRange = nil
      dragMoved = false
    }
    if dragMoved {
      surface?.finishUserViewportChange()
    } else if let index = nearestIndex(for: event) {
      surface?.togglePin(index: index)
    }
  }

  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }
    let point = convert(event.locationInWindow, from: nil)
    if event.modifierFlags.contains(.control) {
      let multiplier = exp(-Double(max(-120, min(120, event.scrollingDeltaY))) * 0.006)
      surface.applyZoom(multiplier: multiplier, anchor: time(at: point.x), userInitiated: true)
    } else {
      // Moving the plot right reveals earlier times, just like mouse dragging.
      let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        ? -event.scrollingDeltaX : event.scrollingDeltaY
      let span = surface.visibleRange.upperBound - surface.visibleRange.lowerBound
      let timeWidth = max(1, chartRect.insetBy(dx: min(4, chartRect.width / 4), dy: 0).width)
      surface.pan(seconds: Double(delta / timeWidth) * span, userInitiated: true)
    }
  }

  override func magnify(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    surface?.applyZoom(
      multiplier: exp(Double(event.magnification)),
      anchor: time(at: point.x),
      userInitiated: true)
  }

  override func keyDown(with event: NSEvent) {
    guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) else {
      super.keyDown(with: event)
      return
    }
    let mapped: String
    switch scalar {
    case 27: mapped = "Escape"
    case NSHomeFunctionKey: mapped = "Home"
    case NSEndFunctionKey: mapped = "End"
    case NSLeftArrowFunctionKey: mapped = "ArrowLeft"
    case NSRightArrowFunctionKey: mapped = "ArrowRight"
    default:
      super.keyDown(with: event)
      return
    }
    surface?.handleKey(mapped)
  }

  private func rebuildSegments() {
    guard let surface else {
      segments = plot.lines.map { _ in [] }
      return
    }
    segments = plot.lines.map { line in
      var result: [[Int]] = []
      var part: [Int] = []
      var previousGroup: Int?
      for index in surface.orderedIndices {
        let group = surface.group(at: index)
        let value = index < line.values.count ? line.values[index] : nil
        if value == nil || previousGroup.map({ $0 != group }) == true {
          if !part.isEmpty { result.append(part) }
          part.removeAll(keepingCapacity: true)
        }
        if value != nil { part.append(index) }
        previousGroup = group
      }
      if !part.isEmpty { result.append(part) }
      return result
    }
  }

  private func rebuildLegendButtons() {
    legendButtons.forEach { $0.removeFromSuperview() }
    legendButtons = plot.lines.enumerated().map { index, line in
      let button = NSButton(title: "", target: self, action: #selector(toggleLegend(_:)))
      button.tag = index
      button.isBordered = false
      button.setButtonType(.toggle)
      button.state = enabled[index] ? .on : .off
      button.focusRingType = .exterior
      let actionLabel = L10n.format("charts.legend.toggle", line.name)
      button.toolTip = actionLabel
      button.setAccessibilityLabel(actionLabel)
      updateLegend(button)
      addSubview(button)
      return button
    }
  }

  private func updateLegend(_ button: NSButton) {
    guard plot.lines.indices.contains(button.tag) else { return }
    let line = plot.lines[button.tag]
    let active = enabled[button.tag]
    let prefix = line.dashed ? "┄ " : "━ "
    button.attributedTitle = NSAttributedString(
      string: prefix + line.name,
      attributes: [
        .font: NSFont.systemFont(ofSize: 10),
        .foregroundColor: active ? line.color : NSColor.edChartMuted.withAlphaComponent(0.55),
        .strikethroughStyle: active ? 0 : NSUnderlineStyle.single.rawValue,
      ])
    button.state = active ? .on : .off
  }

  @objc private func toggleLegend(_ sender: NSButton) {
    guard enabled.indices.contains(sender.tag) else { return }
    enabled[sender.tag].toggle()
    updateLegend(sender)
    needsDisplay = true
  }

  private func drawHeader() {
    let titleAttributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
      .foregroundColor: NSColor.labelColor,
    ]
    plot.title.draw(at: NSPoint(x: 10, y: 4), withAttributes: titleAttributes)
    let reading = selectedReadingText
    guard !reading.isEmpty, bounds.width > 330 else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .right
    reading.draw(
      in: NSRect(x: bounds.width * 0.48, y: 5, width: bounds.width * 0.5 - 10, height: 14),
      withAttributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
        .foregroundColor: NSColor.edChartMuted,
        .paragraphStyle: paragraph,
      ])
  }

  private var drawingValues: [Double] {
    plot.lines.indices.flatMap { lineIndex -> [Double] in
      guard enabled[lineIndex] else { return [] }
      let line = plot.lines[lineIndex]
      return segments[lineIndex].flatMap { segment in
        drawingIndices(for: segment).compactMap { index in
          index < line.values.count ? line.values[index] : nil
        }
      }
    }
  }

  private func drawChart() {
    guard let surface, !surface.orderedIndices.isEmpty else { return }
    let rect = chartRect
    let values = drawingValues
    var low = values.min() ?? 0
    var high = values.max() ?? 1
    if high <= low {
      let pad = max(1, abs(high) * 0.1)
      low -= pad
      high += pad
    } else {
      let pad = max(0.001, (high - low) * 0.08)
      low -= pad
      high += pad
    }
    let yFor: (Double) -> CGFloat = { value in
      rect.maxY - CGFloat((value - low) / max(0.000_001, high - low)) * rect.height
    }

    drawGrid(in: rect, low: low, high: high)
    NSGraphicsContext.saveGraphicsState()
    rect.clip()
    drawGaps(in: rect)
    for lineIndex in plot.lines.indices where enabled[lineIndex] {
      drawLine(lineIndex, in: rect, yFor: yFor)
    }
    drawCursor(in: rect, yFor: yFor)
    NSGraphicsContext.restoreGraphicsState()
  }

  private func drawGrid(in rect: NSRect, low: Double, high: Double) {
    let grid = NSBezierPath()
    for step in 0...4 {
      let fraction = CGFloat(step) / 4
      let y = rect.minY + fraction * rect.height
      grid.move(to: NSPoint(x: rect.minX, y: y))
      grid.line(to: NSPoint(x: rect.maxX, y: y))
      let value = high - Double(fraction) * (high - low)
      Self.format(value).draw(
        in: NSRect(x: 2, y: y - 6, width: rect.minX - 7, height: 13),
        withAttributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
          .foregroundColor: NSColor.edChartMuted,
        ])
    }
    NSColor.edChartGrid.setStroke()
    grid.lineWidth = 0.65
    grid.stroke()

    guard let surface else { return }
    let span = surface.visibleRange.upperBound - surface.visibleRange.lowerBound
    let timeRect = rect.insetBy(dx: min(4, rect.width / 4), dy: 0)
    for step in 0...4 {
      let fraction = Double(step) / 4
      let time = surface.visibleRange.lowerBound + span * fraction
      let x = timeRect.minX + CGFloat(fraction) * timeRect.width
      let vertical = NSBezierPath()
      vertical.move(to: NSPoint(x: x, y: rect.minY))
      vertical.line(to: NSPoint(x: x, y: rect.maxY))
      NSColor.edChartGrid.withAlphaComponent(0.45).setStroke()
      vertical.lineWidth = 0.5
      vertical.stroke()
      let text = Self.timeText(time, span: span)
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular),
        .foregroundColor: NSColor.edChartMuted,
      ]
      let width = text.size(withAttributes: attributes).width
      text.draw(at: NSPoint(x: max(0, min(bounds.width - width, x - width / 2)), y: rect.maxY + 4), withAttributes: attributes)
    }
  }

  private func drawGaps(in rect: NSRect) {
    guard let surface else { return }
    let ordered = surface.orderedIndices
    guard ordered.count > 1 else { return }
    for position in 1..<ordered.count {
      let previous = ordered[position - 1]
      let current = ordered[position]
      guard surface.group(at: previous) != surface.group(at: current) else { continue }
      let a = surface.times[previous]
      let b = surface.times[current]
      guard b >= surface.visibleRange.lowerBound, a <= surface.visibleRange.upperBound else { continue }
      let x1 = xFor(max(a, surface.visibleRange.lowerBound), in: rect)
      let x2 = xFor(min(b, surface.visibleRange.upperBound), in: rect)
      NSColor.edChartMuted.withAlphaComponent(0.08).setFill()
      NSRect(x: min(x1, x2), y: rect.minY, width: max(1, abs(x2 - x1)), height: rect.height).fill()
    }
  }

  private func drawLine(_ lineIndex: Int, in rect: NSRect, yFor: (Double) -> CGFloat) {
    guard let surface else { return }
    let line = plot.lines[lineIndex]
    line.color.setStroke()
    line.color.setFill()
    for segment in segments[lineIndex] {
      guard let first = segment.first, let last = segment.last,
        surface.times[last] >= surface.visibleRange.lowerBound,
        surface.times[first] <= surface.visibleRange.upperBound
      else { continue }
      let visiblePart = drawingIndices(for: segment)
      if segment.count == 1, let index = visiblePart.first,
        let value = line.values[index]
      {
        NSBezierPath(ovalIn: NSRect(
          x: xFor(surface.times[index], in: rect) - 3,
          y: yFor(value) - 3,
          width: 6,
          height: 6)).fill()
        continue
      }
      guard !visiblePart.isEmpty else { continue }
      let path = NSBezierPath()
      for (position, index) in visiblePart.enumerated() {
        guard let value = line.values[index] else { continue }
        let point = NSPoint(x: xFor(surface.times[index], in: rect), y: yFor(value))
        if position == 0 { path.move(to: point) } else { path.line(to: point) }
      }
      path.lineWidth = 2.1
      path.lineJoinStyle = .round
      path.lineCapStyle = .round
      if line.dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
      path.stroke()
    }
  }

  private func drawCursor(in rect: NSRect, yFor: (Double) -> CGFloat) {
    guard let surface, let selected = surface.selectedIndex,
      surface.times.indices.contains(selected), surface.visibleRange.contains(surface.times[selected])
    else { return }
    let x = xFor(surface.times[selected], in: rect)
    let cursor = NSBezierPath()
    cursor.move(to: NSPoint(x: x, y: rect.minY))
    cursor.line(to: NSPoint(x: x, y: rect.maxY))
    cursor.setLineDash([3, 4], count: 2, phase: 0)
    cursor.lineWidth = 1
    NSColor.edChartCursor.setStroke()
    cursor.stroke()
    for index in plot.lines.indices where enabled[index] {
      guard selected < plot.lines[index].values.count,
        let value = plot.lines[index].values[selected]
      else { continue }
      let marker = NSBezierPath(ovalIn: NSRect(x: x - 3.8, y: yFor(value) - 3.8, width: 7.6, height: 7.6))
      plot.lines[index].color.setFill()
      marker.fill()
      NSColor.edChartBackground.setStroke()
      marker.lineWidth = 1.2
      marker.stroke()
    }
  }

  private func drawingIndices(for segment: [Int]) -> [Int] {
    guard let surface, let first = segment.first, let last = segment.last,
      surface.times[last] >= surface.visibleRange.lowerBound,
      surface.times[first] <= surface.visibleRange.upperBound
    else { return [] }
    var lower = 0
    var upper = segment.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if surface.times[segment[middle]] < surface.visibleRange.lowerBound {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    let start = max(0, lower - 1)
    lower = 0
    upper = segment.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if surface.times[segment[middle]] <= surface.visibleRange.upperBound {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    let end = min(segment.count, lower + 1)
    guard start < end else { return [] }
    return Array(segment[start..<end])
  }

  private func nearestIndex(for event: NSEvent) -> Int? {
    let point = convert(event.locationInWindow, from: nil)
    guard chartRect.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
    return surface?.nearestIndex(to: time(at: point.x))
  }

  private func time(at x: CGFloat) -> Double {
    guard let surface else { return 0 }
    let rect = chartRect.insetBy(dx: min(4, chartRect.width / 4), dy: 0)
    let fraction = max(0, min(1, (x - rect.minX) / max(1, rect.width)))
    return surface.visibleRange.lowerBound
      + Double(fraction) * (surface.visibleRange.upperBound - surface.visibleRange.lowerBound)
  }

  private func xFor(_ time: Double, in rect: NSRect) -> CGFloat {
    guard let surface else { return rect.minX }
    let timeRect = rect.insetBy(dx: min(4, rect.width / 4), dy: 0)
    let span = max(0.000_001, surface.visibleRange.upperBound - surface.visibleRange.lowerBound)
    return timeRect.minX + CGFloat((time - surface.visibleRange.lowerBound) / span) * timeRect.width
  }

  private static func format(_ value: Double) -> String {
    guard value.isFinite else { return L10n.text("charts.value.unavailable") }
    var text = String(format: "%.2f", locale: L10n.locale, value)
    while text.last == "0" { text.removeLast() }
    if text.last.map({ String($0) }) == L10n.locale.decimalSeparator { text.removeLast() }
    return text.replacingOccurrences(of: "-", with: "−")
  }

  private static func timeText(_ seconds: Double, span: Double) -> String {
    prepareFormatters()
    let date = Date(timeIntervalSince1970: seconds)
    if span <= 120 { return secondsFormatter.string(from: date) }
    if span >= 86_400 { return dateFormatter.string(from: date) }
    return timeFormatter.string(from: date)
  }

  private static func prepareFormatters() {
    let timeFormat = L10n.text("charts.time.shortFormat")
    let secondsFormat = L10n.text("charts.time.secondsFormat")
    let dateFormat = L10n.text("charts.time.dateFormat")
    let signature = [L10n.locale.identifier, timeFormat, secondsFormat, dateFormat]
      .joined(separator: "\u{0}")
    guard signature != formatterSignature else { return }
    formatterSignature = signature
    for formatter in [timeFormatter, secondsFormatter, dateFormatter] {
      formatter.locale = L10n.locale
      formatter.timeZone = TimeZone(identifier: "Europe/Moscow")
    }
    timeFormatter.dateFormat = timeFormat
    secondsFormatter.dateFormat = secondsFormat
    dateFormatter.dateFormat = dateFormat
  }
}

@MainActor
final class EDCharts: NSView, EDChartSurface {
  var onCursor: ((Int) -> Void)?
  var onZoom: ((Double) -> Void)?

  private(set) var dataKey = ""
  private(set) var times: [Double] = []
  private(set) var groups: [Int] = []
  private(set) var orderedIndices: [Int] = []
  private(set) var plotViews: [EDChartPlotView] = []
  private(set) var selectedIndex: Int?
  private(set) var isPinned = false
  private(set) var domainRange: ClosedRange<Double> = 0...1
  private(set) var visibleRange: ClosedRange<Double> = 0...1
  private var preferredDegree = 1.0
  private var hasDataset = false
  private var viewportAtDragStart: ClosedRange<Double>?

  var degree: Double {
    let domainSpan = domainRange.upperBound - domainRange.lowerBound
    let visibleSpan = visibleRange.upperBound - visibleRange.lowerBound
    guard domainSpan > 0, visibleSpan > 0 else { return preferredDegree }
    return max(1, domainSpan / visibleSpan)
  }

  var visibleIndices: [Int] {
    guard !orderedIndices.isEmpty else { return [] }
    var lower = 0
    var upper = orderedIndices.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if times[orderedIndices[middle]] < visibleRange.lowerBound { lower = middle + 1 } else { upper = middle }
    }
    let start = lower
    lower = 0
    upper = orderedIndices.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if times[orderedIndices[middle]] <= visibleRange.upperBound { lower = middle + 1 } else { upper = middle }
    }
    guard start < lower else { return [] }
    return Array(orderedIndices[start..<lower])
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    clipsToBounds = true
    wantsLayer = true
    layer?.backgroundColor = NSColor.edChartBackground.cgColor
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    setContentCompressionResistancePriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .vertical)
  }

  required init?(coder: NSCoder) {
    nil
  }

  override var isOpaque: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: 510, height: 400) }

  #if DASHBOARD_TEST
  private(set) var displayCount = 0
  #endif
  func display(key: String, times: [Double], groups: [Int], plots: [EDPlot]) {
    #if DASHBOARD_TEST
    displayCount += 1
    #endif
    viewportAtDragStart = nil
    let append = hasDataset && key == dataKey && isAppend(oldTimes: self.times, oldGroups: self.groups, newTimes: times, newGroups: groups)
    // A full rolling day evicts a prefix on every tick. Match the retained
    // suffix, not the old index; gap groups can be renumbered after eviction.
    let shift = !append && hasDataset && key == dataKey && key.hasPrefix("live:")
      ? rollingShift(to: times) : nil
    if let shift, let index = selectedIndex {
      selectedIndex = index >= shift ? index - shift : nil
    }
    let reset = !append && shift == nil
    let oldVisible = visibleRange
    let oldWasManual = degree > 1.000_000_1
    hasDataset = true
    dataKey = key
    self.times = times
    self.groups = groups
    orderedIndices = times.indices.sorted { lhs, rhs in
      if times[lhs] == times[rhs] { return lhs < rhs }
      return times[lhs] < times[rhs]
    }
    updateDomain()
    if !reset && oldWasManual {
      visibleRange = normalized(lower: oldVisible.lowerBound, span: oldVisible.upperBound - oldVisible.lowerBound)
    } else {
      applyPreferredDegree()
    }

    if reset {
      isPinned = false
      selectedIndex = orderedIndices.last
    } else if !isPinned || selectedIndex.map({ !times.indices.contains($0) }) != false {
      isPinned = false
      selectedIndex = orderedIndices.last
    }

    let displayedPlots = Array(plots.prefix(4))
    if plotViews.count != displayedPlots.count {
      plotViews.forEach { $0.removeFromSuperview() }
      plotViews = displayedPlots.enumerated().map { index, plot in
        let view = EDChartPlotView(plotIndex: index, plot: plot, surface: self)
        addSubview(view)
        return view
      }
    } else {
      for (view, plot) in zip(plotViews, displayedPlots) {
        view.replace(plot: plot, resetToggles: reset)
      }
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
    viewportChanged()
    if let selectedIndex { onCursor?(selectedIndex) }
  }

  func zoom(by multiplier: Double) {
    let anchor: Double
    if let selectedIndex, times.indices.contains(selectedIndex), visibleRange.contains(times[selectedIndex]) {
      anchor = times[selectedIndex]
    } else {
      anchor = (visibleRange.lowerBound + visibleRange.upperBound) / 2
    }
    applyZoom(multiplier: multiplier, anchor: anchor, userInitiated: true)
  }

  func resetZoom() {
    let changed = degree > 1.000_000_1 || visibleRange != domainRange
    preferredDegree = 1
    visibleRange = domainRange
    viewportChanged()
    if changed { onZoom?(1) }
  }

  func restore(degree: Double) {
    preferredDegree = max(1, min(1_000, degree.isFinite ? degree : 1))
    applyPreferredDegree()
    viewportChanged()
  }

  func hover(index: Int) {
    guard !isPinned else { return }
    select(index: index, pinned: false)
  }

  func togglePin(index: Int) {
    guard times.indices.contains(index) else { return }
    let nextPinned = !(isPinned && selectedIndex == index)
    select(index: index, pinned: nextPinned)
  }

  func leaveCursor() {
    guard !isPinned, let latest = orderedIndices.last else { return }
    select(index: latest, pinned: false)
  }

  func handleKey(_ key: String) {
    guard !orderedIndices.isEmpty else { return }
    if key == "Escape" {
      isPinned = false
      if let latest = orderedIndices.last { select(index: latest, pinned: false) }
      return
    }
    guard ["Home", "End", "ArrowLeft", "ArrowRight"].contains(key) else { return }
    let currentPosition = selectedIndex.flatMap { orderedIndices.firstIndex(of: $0) } ?? orderedIndices.count - 1
    let position: Int
    switch key {
    case "Home": position = 0
    case "End": position = orderedIndices.count - 1
    case "ArrowLeft": position = max(0, currentPosition - 1)
    default: position = min(orderedIndices.count - 1, currentPosition + 1)
    }
    select(index: orderedIndices[position], pinned: true)
  }

  func select(index: Int, pinned: Bool, notify: Bool = true) {
    guard times.indices.contains(index) else { return }
    let changed = selectedIndex != index
    selectedIndex = index
    isPinned = pinned
    plotViews.forEach { $0.needsDisplay = true }
    if notify && (changed || pinned) { onCursor?(index) }
  }

  func applyZoom(multiplier: Double, anchor: Double, userInitiated: Bool) {
    guard multiplier.isFinite, multiplier > 0 else { return }
    let domainSpan = domainRange.upperBound - domainRange.lowerBound
    let oldSpan = visibleRange.upperBound - visibleRange.lowerBound
    guard domainSpan > 0, oldSpan > 0 else { return }
    let nextSpan = max(minimumSpan, min(domainSpan, oldSpan / multiplier))
    let fraction = max(0, min(1, (anchor - visibleRange.lowerBound) / oldSpan))
    let next = normalized(lower: anchor - nextSpan * fraction, span: nextSpan)
    guard next != visibleRange else { return }
    visibleRange = next
    preferredDegree = degree
    viewportChanged()
    if userInitiated { onZoom?(degree) }
  }

  func pan(seconds: Double, userInitiated: Bool) {
    guard seconds.isFinite else { return }
    let span = visibleRange.upperBound - visibleRange.lowerBound
    let next = normalized(lower: visibleRange.lowerBound + seconds, span: span)
    guard next != visibleRange else { return }
    visibleRange = next
    preferredDegree = degree
    viewportChanged()
    if userInitiated { onZoom?(degree) }
  }

  func setVisibleFromDrag(original: ClosedRange<Double>, seconds: Double) {
    if viewportAtDragStart == nil { viewportAtDragStart = visibleRange }
    let next = normalized(lower: original.lowerBound + seconds, span: original.upperBound - original.lowerBound)
    guard next != visibleRange else { return }
    visibleRange = next
    preferredDegree = degree
    viewportChanged()
  }

  func finishUserViewportChange() {
    defer { viewportAtDragStart = nil }
    guard let start = viewportAtDragStart, start != visibleRange else { return }
    onZoom?(degree)
  }

  func nearestIndex(to time: Double) -> Int? {
    guard !orderedIndices.isEmpty else { return nil }
    var low = 0
    var high = orderedIndices.count
    while low < high {
      let middle = (low + high) / 2
      if times[orderedIndices[middle]] < time { low = middle + 1 } else { high = middle }
    }
    if low == 0 { return orderedIndices[0] }
    if low == orderedIndices.count { return orderedIndices[orderedIndices.count - 1] }
    let before = orderedIndices[low - 1]
    let after = orderedIndices[low]
    return abs(times[before] - time) <= abs(times[after] - time) ? before : after
  }

  override func layout() {
    super.layout()
    guard !plotViews.isEmpty else { return }
    let separators = CGFloat(max(0, plotViews.count - 1))
    let available = max(0, bounds.height - separators)
    let base = floor(available / CGFloat(plotViews.count))
    var top = bounds.maxY
    for (index, view) in plotViews.enumerated() {
      let height = index == plotViews.count - 1 ? top - bounds.minY : base
      top -= height
      view.frame = NSRect(x: bounds.minX, y: top, width: bounds.width, height: height)
      top -= index == plotViews.count - 1 ? 0 : 1
    }
  }

  func group(at index: Int) -> Int {
    groups.indices.contains(index) ? groups[index] : 0
  }

  private var minimumSpan: Double {
    let span = domainRange.upperBound - domainRange.lowerBound
    return min(span, max(0.001, span / 1_000))
  }

  private func updateDomain() {
    guard let first = orderedIndices.first, let last = orderedIndices.last else {
      domainRange = 0...1
      visibleRange = domainRange
      return
    }
    let lower = times[first]
    let upper = max(lower, times[last])
    domainRange = lower...upper
  }

  private func applyPreferredDegree() {
    let span = domainRange.upperBound - domainRange.lowerBound
    guard span > 0, preferredDegree > 1 else {
      visibleRange = domainRange
      return
    }
    let nextSpan = max(minimumSpan, span / preferredDegree)
    let center = (domainRange.lowerBound + domainRange.upperBound) / 2
    visibleRange = normalized(lower: center - nextSpan / 2, span: nextSpan)
  }

  private func normalized(lower: Double, span: Double) -> ClosedRange<Double> {
    let domainSpan = domainRange.upperBound - domainRange.lowerBound
    guard domainSpan > 0 else { return domainRange }
    let width = max(minimumSpan, min(domainSpan, span))
    var start = lower
    if start < domainRange.lowerBound { start = domainRange.lowerBound }
    if start + width > domainRange.upperBound { start = domainRange.upperBound - width }
    return start...(start + width)
  }

  private func viewportChanged() {
    needsDisplay = true
    plotViews.forEach { $0.needsDisplay = true }
  }

  private func rollingShift(to next: [Double]) -> Int? {
    guard let first = next.first, let offset = times.firstIndex(of: first), offset > 0,
      times.count - offset <= next.count,
      times.dropFirst(offset).elementsEqual(next.prefix(times.count - offset)) else { return nil }
    return offset
  }

  private func isAppend(
    oldTimes: [Double], oldGroups: [Int], newTimes: [Double], newGroups: [Int]
  ) -> Bool {
    guard newTimes.count >= oldTimes.count else { return false }
    for index in oldTimes.indices {
      guard oldTimes[index] == newTimes[index] else { return false }
      if oldGroups.indices.contains(index), newGroups.indices.contains(index),
        oldGroups[index] != newGroups[index]
      {
        return false
      }
    }
    return true
  }
}