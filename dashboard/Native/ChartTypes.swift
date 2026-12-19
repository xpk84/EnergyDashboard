import AppKit

// Time is seconds since Unix epoch. Series and groups align with times.
struct EDLine {
  let name: String
  let color: NSColor
  let values: [Double?]
  var dashed = false
}
struct EDPlot {
  let title: String
  let lines: [EDLine]
}
// Required public surface of EDCharts: NSView (implements this protocol).
@MainActor protocol EDChartSurface: AnyObject {
  var onCursor: ((Int) -> Void)? { get set }
  var onZoom: ((Double) -> Void)? { get set }
  var degree: Double { get }
  func display(key: String, times: [Double], groups: [Int], plots: [EDPlot])
  func zoom(by multiplier: Double)
  func resetZoom()
  func restore(degree: Double)
}
