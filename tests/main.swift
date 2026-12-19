import Foundation

func check(_ value: Bool, _ why: String) {
  if !value {
    print("FAIL: \(why)")
    exit(1)
  }
  print("PASS: \(why)")
}
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let m = Monitor(dir)
var reads = 0
var props: [String: Any] = [
  "CurrentCapacity": 100, "Voltage": 12000, "Amperage": -900, "InstantAmperage": -1000,
  "IsCharging": false, "ExternalConnected": false, "CycleCount": 25,
  "BatteryData": [
    "AppleRawCurrentCapacity": 7600, "AppleRawMaxCapacity": 8000, "DesignCapacity": 7900,
  ],
]
func step(_ t: Double, _ input: Input, _ source: Supply) throws {
  try m.update(input, source, at: Date(timeIntervalSince1970: 1_700_000_000 + t), screen: "on") {
    if source == .battery { reads += 1 }
    return props
  }
}
func files() throws -> [URL] {
  try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter {
    $0.pathExtension == "csv"
  }
}
func rows(_ url: URL) throws -> [[String: String]] {
  let all = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
    $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
  }
  return all.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(all[0], $0)) }
}
let retentionDir = dir.appendingPathComponent("retention", isDirectory: true)
try FileManager.default.createDirectory(at: retentionDir, withIntermediateDirectories: false)
let retentionNow = Date(timeIntervalSince1970: 1_800_000_000)
let old = retentionDir.appendingPathComponent("2026-01-01T00-00-00.000Z_12345678.csv")
let fresh = retentionDir.appendingPathComponent("2027-01-15T00-00-00.000Z_87654321.csv")
let foreign = retentionDir.appendingPathComponent("notes.csv")
let target = retentionDir.appendingPathComponent("target.csv")
let link = retentionDir.appendingPathComponent("2026-01-02T00-00-00.000Z_ABCDEF12.csv")
let closedCSV = Data("timestamp_utc,event,source,display,macos_pct,raw_pct,delta_pp,remaining_mah,raw_max_mah,design_mah,voltage_v,current_ma,instant_ma,power_w,temperature_c,external,charging,cycles,registry_unix,energy_wh,covered_s\n2026-01-01T00:00:00.000Z,start,battery,on,,,,,,,,,,,,,,,,,\n2026-01-01T00:01:00.000Z,stop,battery,on,,,,,,,,,,,,,,,,,\n".utf8)
try closedCSV.write(to: old)
try closedCSV.write(to: fresh)
for (suffix, body) in [("11111111", "invalid"), ("22222222", String(decoding: closedCSV, as: UTF8.self).replacingOccurrences(of: "stop", with: "pause"))] {
  let other = retentionDir.appendingPathComponent("2026-01-01T00-00-00.000Z_\(suffix).csv")
  try Data(body.utf8).write(to: other)
  try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: other.path)
}
try Data("foreign".utf8).write(to: foreign)
try Data("target".utf8).write(to: target)
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: old.path)
try FileManager.default.setAttributes([.modificationDate: retentionNow], ofItemAtPath: fresh.path)
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
let preview = try HistoryRetention.preview(directory: retentionDir, days: 30, now: retentionNow)
check(preview.items.map(\.name) == [old.lastPathComponent] && preview.bytes == closedCSV.count, "retention previews only matching regular expired CSV")
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: fresh.path)
let removed = try HistoryRetention.cleanup(directory: retentionDir, approved: preview)
check(
  removed == preview && !FileManager.default.fileExists(atPath: old.path)
    && FileManager.default.fileExists(atPath: fresh.path)
    && FileManager.default.fileExists(atPath: foreign.path)
    && FileManager.default.fileExists(atPath: link.path),
  "retention removes only previewed files and preserves foreign files and symlinks")
try step(0, .change, .ac)
try step(1, .tick, .ac)
check(try files().isEmpty && !m.measuring && reads == 0, "idle AC: no battery sampling, no file")
try step(2, .change, .battery)
try step(3, .change, .battery)
let initial = try files()
check(
  initial.count == 1 && m.measuring && reads == 1,
  "unplug: exactly one immediate sample despite duplicate notifications")
let first = initial[0]
let firstRow = try rows(first)[0]
check(firstRow["event"] == "start" && firstRow["source"] == "battery", "start row")
try step(62, .tick, .battery)
try step(80, .change, .ac)
try step(81, .change, .ac)
try step(142, .tick, .ac)
check(
  try rows(first).map { $0["event"]! } == ["start", "sample", "ac"] && !m.measuring && reads == 2,
  "minute tick then stop and no AC telemetry")
try step(150, .change, .battery)
try step(151, .change, .ac)
check(try files().count == 2, "next discharge in a separate file")
check(
  firstRow["raw_pct"] == "95.000" && firstRow["delta_pp"] == "5.000"
    && firstRow["macos_pct"] == "100", "controller ratio and UI delta")
check(
  firstRow["power_w"] == "12.000" && firstRow["current_ma"] == "-900"
    && firstRow["temperature_c"] == "",
  "instantaneous discharge, signed current, unavailable temperature")
check(
  try rows(first)[1]["energy_wh"] == "0.200000" && rows(first)[2]["power_w"] == "",
  "integrated Wh without AC tail")
try step(200, .change, .battery)
let third = try files().first { $0.lastPathComponent.contains("22-16-40") }!
try step(210, .screen, .battery)
try step(220, .sleep, .battery)
check(!m.measuring, "sleep suspends timer")
try step(240, .tick, .battery)
try step(250, .wake, .battery)
try step(310, .tick, .battery)
let a = try rows(third)
check(
  a.map { $0["event"]! } == ["start", "screen", "sleep", "wake", "sample"],
  "sleep gap and screen events")
check(a.last?["covered_s"] == "80.0", "no integration over sleep")
try step(320, .sleep, .battery)
try step(330, .wake, .ac)
check(try rows(third).last?["event"] == "ac" && !m.measuring, "wake on AC closes prior session")
try step(350, .change, .unknown)
try step(360, .change, .ups)
check(try files().count == 3, "unknown and UPS do not start a discharge")
props = [
  "AppleRawMaxCapacity": 0, "AppleRawCurrentCapacity": 100, "Voltage": 12000, "Amperage": -500,
]
try step(380, .change, .battery)
try step(500, .tick, .battery)
try step(505, .stop, .battery)
let fourth = try files().sorted { $0.path < $1.path }.last!
let lastRows = try rows(fourth)
check(
  lastRows[0]["raw_pct"] == "" && lastRows[0]["power_w"] == "6.000"
    && lastRows.last?["energy_wh"] == "0.000000",
  "zero capacity, current fallback and missing interval")
try step(600, .change, .battery)
try step(610, .sleep, .unknown)
try step(620, .wake, .battery)
try step(680, .tick, .battery)
try step(690, .change, .ac)
let fifth = try files().sorted { $0.path < $1.path }.last!
check(
  try rows(fifth).map { $0["event"]! } == ["start", "sleep", "wake", "sample", "ac"],
  "sleep marker survives transient missing IOPS")
for (i, pair) in [(Supply.unknown, Supply.battery), (.unknown, .ac), (.ac, .ac), (.ups, .ups)]
  .enumerated()
{
  let t = 800.0 + Double(i) * 100
  try step(t, .change, .battery)
  try step(t + 10, .sleep, .battery)
  let before = reads
  try step(t + 20, .wake, pair.0)
  try step(t + 22, .change, pair.1)
  let file = try files().sorted { $0.path < $1.path }.last!
  let records = try rows(file)
  let expected = ["start", "sleep", "wake"] + (pair.1 == .battery ? [] : [pair.1.rawValue])
  check(
    records.map { $0["event"]! } == expected && records[2]["source"] == pair.0.rawValue
      && reads == before, "wake boundary, no phantom battery sample: \(pair.0) -> \(pair.1)")
  try step(t + 30, .change, .ac)
}
let oldCount = try files().count
props = [
  "CurrentCapacity": 99, "Voltage": 12000, "InstantAmperage": 5000, "IsCharging": true,
  "ExternalConnected": true, "FullyCharged": false, "AvgTimeToFull": 12,
  "UpdateTime": 1_700_002_000,
  "AdapterDetails": ["Watts": 140, "SerialNumber": "private"],
  "PowerTelemetryData": ["SystemPowerIn": 81002],
]
try step(2000, .change, .ac)
check(try files().count == oldCount + 1 && m.measuring, "active AC starts its own file")
let charge = try files().sorted { $0.path < $1.path }.last!
try step(2001, .change, .ac)
props["CurrentCapacity"] = 100
props["UpdateTime"] = 1_700_002_060
try step(2060, .tick, .ac)
let cr = try rows(charge)
check(
  cr.count == 2 && cr[0]["event"] == "charge" && cr[1]["power_w"] == "-60.000"
    && cr[1]["energy_wh"] == "1.000000" && m.measuring,
  "charge at UI 100; signed power and incoming Wh")
check(
  cr[0]["input_w"] == "81.002" && cr[0]["adapter_w"] == "140" && cr[0]["eta_min"] == "12"
    && !cr[0].values.contains("private"), "separate adapter, input, ETA; no identifiers")

props["IsCharging"] = false
props["InstantAmperage"] = 0
try step(2070, .change, .ac)
try step(2071, .change, .ac)
check(
  try !m.measuring && rows(charge).map { $0["event"]! } == ["charge", "sample", "pause"],
  "same AC pause disarms, once")
props["IsCharging"] = true
props["InstantAmperage"] = -1000
props["UpdateTime"] = 1_700_002_090
try step(2090, .change, .ac)
check(try m.measuring && rows(charge).last?["event"] == "resume", "resume on unchanged AC")
try step(2095, .sleep, .ac)
try step(2100, .wake, .unknown)
try step(2102, .change, .ac)
props["UpdateTime"] = 1_700_002_162
try step(2162, .tick, .ac)
try step(2222, .tick, .ac)
let afterSleep = try rows(charge)
check(
  afterSleep.contains { $0["event"] == "wake" } && afterSleep.last?["energy_wh"] == "1.000000"
    && afterSleep.last?["covered_s"] == "60.0",
  "no reverse charge, sleep bridge or stale integration")
props["IsCharging"] = false
props["FullyCharged"] = true
props["InstantAmperage"] = 0
props["UpdateTime"] = 1_700_002_230
try step(2230, .change, .ac)
try step(2240, .change, .ac)
check(
  try !m.measuring && rows(charge).last?["event"] == "full" && rows(charge).last?["full"] == "1",
  "full disarms with final observation")
props["IsCharging"] = true
props["FullyCharged"] = false
try step(2250, .change, .ac)
try step(2260, .sleep, .ac)
try step(2270, .wake, .battery)
let recent = try files().sorted { $0.path < $1.path }.suffix(2)
check(
  try m.measuring && rows(recent.first!).suffix(2).map { $0["event"]! } == ["wake", "battery"]
    && rows(recent.last!).first?["event"] == "start", "unplug during sleep splits files")
try step(2280, .change, .ac)
check(
  try m.measuring && rows(recent.last!).last?["event"] == "ac" && files().count == oldCount + 4,
  "direct battery to active AC")

props["InstantAmperage"] = 250
props["IsCharging"] = false
props["FullyCharged"] = true
props["UpdateTime"] = 1_700_002_340
try step(2340, .tick, .ac)
check(m.measuring, "positive battery current prevents premature full")
props["InstantAmperage"] = 0
props["UpdateTime"] = 1_700_002_400
try step(2400, .tick, .ac)
check(!m.measuring, "confirmed full after tail current")

let tempNames = ["battery_temp_c", "battery_temp_max_c", "cpu_temp_c", "cpu_temp_max_c"]
check(
  tempNames.allSatisfy { firstRow[$0] == "" && afterSleep[0][$0] == "" },
  "both CSVs: empty temperatures without sensors")
check(
  afterSleep.suffix(2).map { $0["registry_unix"] } == ["1700002162", "1700002162"],
  "AC: repeated controller still records the minute")

var sampleNumber = 0
let therm = Monitor(dir) {
  sampleNumber += 1
  return Temperatures(
    battery: [30, 34, .nan, 0, -4, 130], cpu: [40, Double(60 + sampleNumber), .infinity])
}
func thermalStep(_ n: Int, _ event: Input, _ supply: Supply) throws {
  try therm.update(
    event, supply, at: Date(timeIntervalSince1970: Double(1_800_000_000 + n)), screen: "on"
  ) { props }
}
try thermalStep(0, .change, .battery)
props["IsCharging"] = true
props["FullyCharged"] = false
props["InstantAmperage"] = 2000
try thermalStep(5, .change, .ac)
try thermalStep(15, .change, .ac)
try thermalStep(65, .tick, .ac)
try thermalStep(66, .stop, .ac)
let pairT = try files().sorted { $0.path < $1.path }.suffix(2)
let battT = try rows(pairT.first!)
let acT = try rows(pairT.last!)
check(
  tempNames.map { battT[0][$0] } == ["32.000", "34.000", "50.500", "61.000"],
  "ignore invalid channels; mean and max")
check(
  sampleNumber == 3 && acT[0]["cpu_temp_c"] == "51.000" && acT[1]["cpu_temp_c"] == "51.500"
    && acT[1]["covered_s"] == "0.0",
  "fresh temperature on stale AC without extra energy or duplicate notifications")
check(
  acT.last?["cpu_temp_c"] == "" && battT.last?["battery_temp_c"] == "", "empty terminal markers")
check(
  Temperatures(battery: [.nan], cpu: [80]).fields == ["", "", "80.000", "80.000"],
  "groups are independent")
