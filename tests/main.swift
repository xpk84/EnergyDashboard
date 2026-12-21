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
  try m.update(input, source, at: Date(timeIntervalSince1970: 1_700_000_000 + t),
               continuousNanoseconds: UInt64(t * 1_000_000_000), screen: "on") {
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
let retirementEmpty = retentionDir.appendingPathComponent(".retiring-empty")
try FileManager.default.createDirectory(at: retirementEmpty, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
let retirementData = retentionDir.appendingPathComponent(".retiring-data")
try FileManager.default.createDirectory(at: retirementData, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
try Data("approved private residue".utf8).write(to: retirementData.appendingPathComponent("closed.csv"))
try HistoryRetention.recoverClaims(directory: retentionDir)
check(!FileManager.default.fileExists(atPath: retirementEmpty.path)
        && !FileManager.default.fileExists(atPath: retirementData.path),
      "retention recovery removes empty and nonempty retirement crash residue")
let retirementRace = retentionDir.appendingPathComponent(".retiring-race")
try FileManager.default.createDirectory(at: retirementRace, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
let retirementClaimed = retirementRace.appendingPathComponent("closed.csv")
let retirementMoved = retirementRace.appendingPathComponent("original.data")
let retirementReplacement = Data("same uid replacement".utf8)
try Data("approved private residue".utf8).write(to: retirementClaimed)
HistoryRetention.beforeClaimUnlink = { path in
  try FileManager.default.moveItem(at: path, to: retirementMoved)
  try retirementReplacement.write(to: path)
}
do { try HistoryRetention.recoverClaims(directory: retentionDir) } catch {}
HistoryRetention.beforeClaimUnlink = nil
check(try Data(contentsOf: retirementClaimed) == retirementReplacement
        && (try Data(contentsOf: retirementMoved)).isEmpty,
      "retention recovery never unlinks a same-UID pathname replacement")
try FileManager.default.removeItem(at: retirementRace)
let cleanupRace = retentionDir.appendingPathComponent("2026-01-03T00-00-00.000Z_33333333.csv")
let cleanupCSV = Data(String(decoding: closedCSV, as: UTF8.self)
  .replacingOccurrences(of: "2026-01-01", with: "2026-01-03").utf8)
try cleanupCSV.write(to: cleanupRace)
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                      ofItemAtPath: cleanupRace.path)
let cleanupApproved = try HistoryRetention.preview(directory: retentionDir, days: 30, now: retentionNow)
let cleanupReplacement = Data("cleanup replacement".utf8)
var cleanupMoved: URL?
var cleanupClaimed: URL?
HistoryRetention.afterClaim = { claimed in
  let moved = claimed.appendingPathExtension("original")
  try FileManager.default.moveItem(at: claimed, to: moved)
  try cleanupReplacement.write(to: claimed)
  cleanupMoved = moved
  cleanupClaimed = claimed
  throw POSIXError(.EINTR)
}
do { _ = try HistoryRetention.cleanup(directory: retentionDir, approved: cleanupApproved) } catch {}
HistoryRetention.afterClaim = nil
let cleanupClaimedData = try Data(contentsOf: cleanupClaimed!)
let cleanupMovedData = try Data(contentsOf: cleanupMoved!)
check(cleanupClaimedData == cleanupReplacement && cleanupMovedData == cleanupCSV,
      "retention cleanup never truncates or unlinks a post-claim pathname replacement")
try step(0, .change, .ac)
try step(1, .tick, .ac)
check(try files().isEmpty && !m.measuring && reads == 0, "idle AC: no battery sampling, no file")
let shortDir = dir.appendingPathComponent("short", isDirectory: true)
try FileManager.default.createDirectory(at: shortDir, withIntermediateDirectories: false)
let shortMonitor = Monitor(shortDir)
func shortStep(_ seconds: Double, _ source: Supply) throws {
  try shortMonitor.update(.change, source, at: Date(timeIntervalSince1970: 1_710_000_000 + seconds),
                          continuousNanoseconds: UInt64(seconds * 1_000_000_000), screen: "on") {
    props
  }
}
try shortStep(0, .battery)
check(try FileManager.default.contentsOfDirectory(atPath: shortDir.path).isEmpty,
      "a new session remains only in RAM before one minute")
try shortStep(59.999, .ac)
check(try FileManager.default.contentsOfDirectory(atPath: shortDir.path).filter { $0.hasSuffix(".csv") }.isEmpty,
      "completed sessions shorter than one minute never reach disk")
try shortStep(100, .battery)
check(try FileManager.default.contentsOfDirectory(atPath: shortDir.path).isEmpty,
      "the next session also starts without a disk file")
try shortStep(160, .ac)
check(try FileManager.default.contentsOfDirectory(atPath: shortDir.path).filter { $0.hasSuffix(".csv") }.count == 1,
      "completed sessions lasting exactly one minute are retained")
let pausedDeadlineDir = dir.appendingPathComponent("paused-deadline", isDirectory: true)
try FileManager.default.createDirectory(at: pausedDeadlineDir, withIntermediateDirectories: false)
var pausedProps = props
pausedProps["IsCharging"] = true
pausedProps["ExternalConnected"] = true
pausedProps["InstantAmperage"] = 1000
let pausedMonitor = Monitor(pausedDeadlineDir)
try pausedMonitor.update(.change, .ac, at: Date(timeIntervalSince1970: 1_715_000_000),
                         continuousNanoseconds: 0, screen: "on") { pausedProps }
pausedProps["IsCharging"] = false
pausedProps["InstantAmperage"] = 0
try pausedMonitor.update(.change, .ac, at: Date(timeIntervalSince1970: 1_715_000_010),
                         continuousNanoseconds: 10_000_000_000, screen: "on") { pausedProps }
check(!pausedMonitor.measuring && pausedMonitor.publicationDueContinuous == 60_000_000_000,
      "charging pause retains the original absolute publication deadline")
try pausedMonitor.publish(at: 60_000_000_000)
check(try FileManager.default.contentsOfDirectory(atPath: pausedDeadlineDir.path).filter { $0.hasSuffix(".csv") }.count == 1,
      "paused session publishes at its original one-minute deadline")
for index in 0..<100 {
  try shortStep(1_000 + Double(index * 2), .battery)
  try shortStep(1_001 + Double(index * 2), .ac)
}
let reusableAfter = try FileManager.default.contentsOfDirectory(atPath: shortDir.path)
check(reusableAfter.filter { $0.hasSuffix(".csv") }.count == 1 && reusableAfter.count == 1,
      "repeated short sessions create no disk entries")
let backwardDir = dir.appendingPathComponent("backward-clock", isDirectory: true)
try FileManager.default.createDirectory(at: backwardDir, withIntermediateDirectories: false)
let backwardMonitor = Monitor(backwardDir)
try backwardMonitor.update(.change, .battery, at: Date(timeIntervalSince1970: 1_740_000_100),
                           continuousNanoseconds: 0, screen: "on") { props }
try backwardMonitor.update(.change, .ac, at: Date(timeIntervalSince1970: 1_740_000_000),
                           continuousNanoseconds: 60_000_000_000, screen: "on") { props }
let backwardCSV = try FileManager.default.contentsOfDirectory(at: backwardDir, includingPropertiesForKeys: nil)
  .filter { $0.pathExtension == "csv" }
let backwardData = backwardCSV.count == 1 ? try Data(contentsOf: backwardCSV[0]) : Data()
check(backwardCSV.count == 1 && !backwardData.isEmpty,
      "monotonic one-minute threshold preserves a session across a backward wall clock")

let publishCrashDir = dir.appendingPathComponent("session-publish-crash", isDirectory: true)
try FileManager.default.createDirectory(at: publishCrashDir, withIntermediateDirectories: false)
Monitor.beforeSessionPublish = { _ in throw POSIXError(.EINTR) }
let publishCrashMonitor = Monitor(publishCrashDir)
do {
  try publishCrashMonitor.update(.change, .battery, at: Date(timeIntervalSince1970: 1_760_000_000),
                                 continuousNanoseconds: 0, screen: "on") { props }
  try publishCrashMonitor.update(.tick, .battery, at: Date(timeIntervalSince1970: 1_760_000_060),
                                 continuousNanoseconds: 60_000_000_000, screen: "on") { props }
} catch {}
Monitor.beforeSessionPublish = nil
let publishCrashNames = try FileManager.default.contentsOfDirectory(atPath: publishCrashDir.path)
check(publishCrashNames.filter { $0.hasSuffix(".csv") }.isEmpty,
      "interruption before RAM-buffer publication leaves no public CSV")
let afterPublishCrash = Monitor(publishCrashDir)
try afterPublishCrash.update(.change, .battery, at: Date(timeIntervalSince1970: 1_760_000_100),
                             continuousNanoseconds: 100_000_000_000, screen: "on") { props }
check(try FileManager.default.contentsOfDirectory(atPath: publishCrashDir.path).isEmpty,
      "a restarted short session again remains only in RAM")

let stageCrashDir = dir.appendingPathComponent("session-stage-crash", isDirectory: true)
try FileManager.default.createDirectory(at: stageCrashDir, withIntermediateDirectories: false)
Monitor.afterSessionStage = { _ in throw POSIXError(.EINTR) }
func leaveStagedSession(_ folder: URL) throws {
  let monitor = Monitor(folder)
  try monitor.update(.change, .battery, at: Date(timeIntervalSince1970: 1_765_000_000),
                     continuousNanoseconds: 0, screen: "on") { props }
  try monitor.update(.tick, .battery, at: Date(timeIntervalSince1970: 1_765_000_060),
                     continuousNanoseconds: 60_000_000_000, screen: "on") { props }
}
do { try leaveStagedSession(stageCrashDir) } catch {}
Monitor.afterSessionStage = nil
let stagedNames = try FileManager.default.contentsOfDirectory(atPath: stageCrashDir.path)
check(stagedNames.count == 1 && stagedNames[0].hasPrefix(".incomplete-session-"),
      "interruption while writing leaves only an incomplete private stage")
try Monitor.reconcileOpenSessions(stageCrashDir, at: Date(timeIntervalSince1970: 1_765_000_100))
let recoveredStageNames = try FileManager.default.contentsOfDirectory(atPath: stageCrashDir.path)
check(recoveredStageNames == stagedNames,
      "startup never publishes an incomplete stage")

let commitCrashDir = dir.appendingPathComponent("session-commit-crash", isDirectory: true)
try FileManager.default.createDirectory(at: commitCrashDir, withIntermediateDirectories: false)
Monitor.afterSessionCommit = { _ in throw POSIXError(.EINTR) }
do { try leaveStagedSession(commitCrashDir) } catch {}
Monitor.afterSessionCommit = nil
let committedNames = try FileManager.default.contentsOfDirectory(atPath: commitCrashDir.path)
check(committedNames.count == 1 && committedNames[0].hasPrefix(".committed-session-"),
      "interruption after durable commit leaves one recoverable private stage")
try Monitor.reconcileOpenSessions(commitCrashDir, at: Date(timeIntervalSince1970: 1_765_000_100))
let recoveredCommittedNames = try FileManager.default.contentsOfDirectory(atPath: commitCrashDir.path)
check(recoveredCommittedNames.count == 1 && recoveredCommittedNames[0].hasSuffix(".csv")
        && !recoveredCommittedNames[0].hasPrefix("."),
      "startup publishes and reconciles only a committed one-minute session")

let staleDir = dir.appendingPathComponent("stale-public-session", isDirectory: true)
try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: false)
func leaveStalePublicSession(_ folder: URL) throws {
  let staleMonitor = Monitor(folder)
  try staleMonitor.update(.change, .battery, at: Date(timeIntervalSince1970: 1_770_000_000), screen: "on") { props }
  try staleMonitor.update(.tick, .battery, at: Date(timeIntervalSince1970: 1_770_000_060), screen: "on") { props }
}
try leaveStalePublicSession(staleDir)
let staleURL = try FileManager.default.contentsOfDirectory(at: staleDir, includingPropertiesForKeys: nil)
  .first { $0.pathExtension == "csv" }!
let staleBefore = try Data(contentsOf: staleURL)
try Monitor.reconcileOpenSessions(staleDir, at: Date(timeIntervalSince1970: 1_770_000_100))
let staleAfter = try Data(contentsOf: staleURL)
check(staleAfter.starts(with: staleBefore) && staleAfter.count > staleBefore.count
        && String(decoding: staleAfter, as: UTF8.self).contains(",stop,battery,unknown,"),
      "startup reconciliation durably terminates a stale public session")
let staleClosed = staleAfter
try Monitor.reconcileOpenSessions(staleDir, at: Date(timeIntervalSince1970: 1_770_000_200))
check(try Data(contentsOf: staleURL) == staleClosed,
      "startup reconciliation leaves an already terminal session byte-identical")
let staleOldDir = dir.appendingPathComponent("stale-old-session", isDirectory: true)
try FileManager.default.createDirectory(at: staleOldDir, withIntermediateDirectories: false)
func leaveOldStalePublicSession(_ folder: URL) throws {
  let monitor = Monitor(folder)
  try monitor.update(.change, .battery, at: Date(timeIntervalSince1970: 1_600_000_000), screen: "on") { props }
  try monitor.update(.tick, .battery, at: Date(timeIntervalSince1970: 1_600_000_120), screen: "on") { props }
}
try leaveOldStalePublicSession(staleOldDir)
let staleOldURL = try FileManager.default.contentsOfDirectory(at: staleOldDir, includingPropertiesForKeys: nil)
  .first { $0.pathExtension == "csv" }!
try Monitor.reconcileOpenSessions(staleOldDir, at: Date(timeIntervalSince1970: 1_800_000_000))
let staleOldLines = try String(contentsOf: staleOldURL, encoding: .utf8)
  .split(separator: "\n").map(String.init)
let staleOldStop = staleOldLines.last!.split(separator: ",", omittingEmptySubsequences: false)
let staleFormatter = ISO8601DateFormatter()
staleFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
let staleOldTime = staleFormatter.date(from: String(staleOldStop[0]))!
check(staleOldStop[1] == "stop" && staleOldTime.timeIntervalSince1970 == 1_600_000_000 + 45 * 86_400,
      "stale reconciliation caps a synthetic stop at the parser's 45-day span")
let staleBackDir = dir.appendingPathComponent("stale-backward-restart", isDirectory: true)
try FileManager.default.createDirectory(at: staleBackDir, withIntermediateDirectories: false)
try leaveOldStalePublicSession(staleBackDir)
let staleBackURL = try FileManager.default.contentsOfDirectory(at: staleBackDir, includingPropertiesForKeys: nil)
  .first { $0.pathExtension == "csv" }!
try Monitor.reconcileOpenSessions(staleBackDir, at: Date(timeIntervalSince1970: 1_500_000_000))
let staleBackLines = try String(contentsOf: staleBackURL, encoding: .utf8)
  .split(separator: "\n").map(String.init)
let staleBackRows = staleBackLines.map { $0.split(separator: ",", omittingEmptySubsequences: false) }
check(staleBackRows.last![1] == "stop" && staleBackRows.last![0] == staleBackRows[2][0],
      "stale reconciliation never places a synthetic stop before the last recorded row")
try step(2, .change, .battery)
try step(3, .change, .battery)
check(
  try files().isEmpty && m.measuring && reads == 1,
  "unplug: exactly one immediate RAM sample and no CSV despite duplicate notifications")
try step(62, .tick, .battery)
let initial = try files()
check(initial.count == 1, "first minute publishes the buffered session")
let first = initial[0]
let firstRow = try rows(first)[0]
check(firstRow["event"] == "start" && firstRow["source"] == "battery", "start row")
try step(80, .change, .ac)
try step(81, .change, .ac)
try step(142, .tick, .ac)
check(
  try rows(first).map { $0["event"]! } == ["start", "sample", "ac"] && !m.measuring && reads == 2,
  "minute tick then stop and no AC telemetry")
try step(150, .change, .battery)
try step(151, .change, .ac)
check(try files().count == 1, "next sub-minute discharge is removed after completion")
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
try step(210, .screen, .battery)
try step(220, .sleep, .battery)
check(!m.measuring, "sleep suspends timer")
try step(240, .tick, .battery)
try step(250, .wake, .battery)
try step(310, .tick, .battery)
let third = try files().first { $0.lastPathComponent.contains("22-16-40") }!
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
check(try files().count == 2, "unknown and UPS do not start a discharge")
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
  let beforeFiles = try files().count
  let before = reads
  try step(t + 20, .wake, pair.0)
  try step(t + 22, .change, pair.1)
  if pair.1 == .battery {
    check(try files().count == beforeFiles && reads == before,
          "wake boundary stays RAM-only without a phantom battery sample: \(pair.0) -> \(pair.1)")
    try step(t + 70, .tick, .battery)
    let file = try files().sorted { $0.path < $1.path }.last!
    let records = try rows(file)
    check(
      records.map { $0["event"]! } == ["start", "sleep", "wake", "sample"]
        && records[2]["source"] == pair.0.rawValue && reads == before + 1,
      "wake boundary, no phantom battery sample: \(pair.0) -> \(pair.1)")
    try step(t + 80, .change, .ac)
  } else {
    check(try files().count == beforeFiles && reads == before,
          "wake boundary discards a completed sub-minute RAM session: \(pair.0) -> \(pair.1)")
  }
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
check(try files().count == oldCount && m.measuring, "active AC starts its own RAM session")
try step(2001, .change, .ac)
props["CurrentCapacity"] = 100
props["UpdateTime"] = 1_700_002_060
try step(2060, .tick, .ac)
let charge = try files().sorted { $0.path < $1.path }.last!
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
let beforeSplit = try files().count
try step(2250, .change, .ac)
try step(2260, .sleep, .ac)
try step(2270, .wake, .battery)
let batteryAfterSleep = try files().sorted { $0.path < $1.path }.last!
check(
  try m.measuring && files().count == beforeSplit
    && rows(batteryAfterSleep).first?["event"] != "start",
  "unplug during sleep discards the short charge and starts battery recording in RAM")
try step(2280, .change, .ac)
check(
  try m.measuring && files().count == beforeSplit,
  "direct battery to active AC discards the short discharge and starts charge recording in RAM")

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
let thermalFiles = try files().filter { $0.lastPathComponent.hasPrefix("2027-") }.sorted { $0.path < $1.path }
check(thermalFiles.count == 1, "sub-minute thermal discharge is removed")
let acT = try rows(thermalFiles[0])
check(
  tempNames.map { acT[0][$0] } == ["32.000", "34.000", "51.000", "62.000"],
  "ignore invalid channels; mean and max")
check(
  sampleNumber == 3 && acT[0]["cpu_temp_c"] == "51.000" && acT[1]["cpu_temp_c"] == "51.500"
    && acT[1]["covered_s"] == "0.0",
  "fresh temperature on stale AC without extra energy or duplicate notifications")
check(
  acT.last?["cpu_temp_c"] == "", "empty terminal markers")
check(
  Temperatures(battery: [.nan], cpu: [80]).fields == ["", "", "80.000", "80.000"],
  "groups are independent")