import Foundation

@main struct FeedTest {
  static func main() throws {
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let src = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("fixtures")
    let names = try fm.contentsOfDirectory(atPath: src.path).filter { $0.hasSuffix(".csv") }
      .sorted()
    let file = dir.appendingPathComponent(names[0])
    let all = try Data(contentsOf: src.appendingPathComponent(names[0]))
    let cut = all.count / 2
    try all.prefix(cut).write(to: file)
    try fm.createSymbolicLink(at: dir.appendingPathComponent(names[2]), withDestinationURL: file)
    try Data().write(to: dir.appendingPathComponent("foreign.csv"))
    var rows = [String: String]()
    var events = 0
    var failures = 0
    var lost = false
    let feed = Feed(dir) { items, removed, errors in
      failures += errors
      if removed.contains(names[0]) { lost = true }
      for n in removed { rows[n] = nil }
      for item in items { rows[item["name"]!] = item["csv"]! }
      events += 1
    }
    func check(_ label: String, _ pred: () -> Bool) {
      let end = Date().addingTimeInterval(3)
      while !pred() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
      guard pred() else {
        print("FAIL:", label)
        exit(1)
      }
      print("PASS:", label)
    }
    feed.start()
    check("read initial, ignore foreign and symlink") {
      rows.count == 1 && rows[names[0]]?.utf8.count == cut
    }
    let fd = try FileHandle(forWritingTo: file)
    try fd.seekToEnd()
    // Keep a writer open while new reader opens fail. Only the scratch copy is changed.
    let middle = cut + 10
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    try fd.write(contentsOf: all[cut..<middle])
    check("transient open failure detected") { failures > 0 }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    check("cached session never removed on open failure") { !lost && rows[names[0]] != nil }
    check("automatic recovery without directory mutation") { rows[names[0]]?.utf8.count == middle }
    try fd.write(contentsOf: all.suffix(from: middle))
    try fd.close()
    check("append triggers update") { rows[names[0]]?.utf8.count == all.count }
    let second = dir.appendingPathComponent(names[1])
    let incoming = dir.appendingPathComponent("staged")
    try fm.copyItem(at: src.appendingPathComponent(names[1]), to: incoming)
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: incoming.path)
    let before = failures
    try fm.moveItem(at: incoming, to: second)
    check("new file temporarily unreadable") { failures > before }
    let atFault = failures
    check("timed retry without a new event") { failures > atFault }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: second.path)
    check("discover new CSV after retry") { rows.count == 2 }
    try fm.removeItem(at: second)
    check("forget removed session") { rows.count == 1 }
    feed.stop()
    let last = events
    try fm.removeItem(at: file)
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    check("stop monitoring") { events == last }
  }
}
