import Foundation
import Darwin

@_silgen_name("__fcntl")
private func directoryFcntl(_ fd: Int32, _ command: Int32, _ path: UnsafePointer<CChar>) -> Int32

struct HistoryRetentionResult: Equatable, Codable {
  struct Item: Equatable, Codable {
    let name: String
    let inode: UInt64
    let device: Int32
    let size: Int64
    let seconds: Int
    let nanos: Int
    var modified: Double { Double(seconds) + Double(nanos) / 1e9 }
  }
  var items: [Item] = []
  var count: Int { items.count }
  var bytes: UInt64 { items.reduce(0) { $0 + UInt64($1.size) } }
}

enum HistoryRetention {
  typealias Item = HistoryRetentionResult.Item
  struct Policy: Codable, Equatable {
    let days: Int
    let approved: HistoryRetentionResult
    let id: UUID
  }
  static let config = ".history-policy.json"
#if TESTING
  static var beforeClaimUnlink: ((URL) throws -> Void)?
  static var afterClaim: ((URL) throws -> Void)?
#endif
  static func boundedDays(_ n: Int) -> Int { min(3650, max(1, n)) }

  static func policy(_ directory: URL) throws -> Policy? {
    let fd = open(directory.appendingPathComponent(config).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if fd < 0 && errno == ENOENT { return nil }
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(),
      s.st_size <= 4194304 else { throw POSIXError(.EINVAL) }
    let value = try JSONDecoder().decode(Policy.self, from: file.readToEnd() ?? Data())
    guard value.days == boundedDays(value.days) else { throw POSIXError(.EINVAL) }
    return value
  }

  static func locked<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_uid == getuid(), s.st_mode & 0o022 == 0,
      flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
    return try body()
  }

  private static let base = "timestamp_utc,event,source,display,macos_pct,raw_pct,delta_pp,remaining_mah,raw_max_mah,design_mah,voltage_v,current_ma,instant_ma,power_w,temperature_c,external,charging,cycles,registry_unix,energy_wh,covered_s"
  private static let temperatures = ",battery_temp_c,battery_temp_max_c,cpu_temp_c,cpu_temp_max_c"
  private static let charge = ",input_w,adapter_w,eta_min,full"
  private static let pattern = try! NSRegularExpression(
    pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}\.[0-9]{3}Z_[0-9A-F]{8}\.csv\z"#)

  private static func inspect(_ url: URL) -> Item? {
    let name = url.lastPathComponent
    guard pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { return nil }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
      s.st_uid == getuid(), s.st_size > 0, s.st_size <= 16777216,
      flock(fd, LOCK_SH | LOCK_NB) == 0,
      let data = try? file.read(upToCount: Int(s.st_size)), data.count == s.st_size,
      data.last == 10, let text = String(data: data, encoding: .utf8) else { return nil }
    let rows = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
    guard rows.count >= 3 else { return nil }
    let charging = rows[0].hasPrefix(base + charge)
    let header = base + (charging ? charge : "")
    guard rows[0] == header || rows[0] == header + temperatures else { return nil }
    let width = rows[0].split(separator: ",").count
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for i in 1..<rows.count {
      let fields = rows[i].split(separator: ",", omittingEmptySubsequences: false)
      guard fields.count == width, let date = formatter.date(from: String(fields[0])),
        formatter.string(from: date) == fields[0], ["ac","battery","unknown","ups"].contains(fields[2]),
        fields.dropFirst(4).allSatisfy({ $0.isEmpty || Double($0)?.isFinite == true }) else { return nil }
      if i == 1 {
        guard fields[1] == (charging ? "charge" : "start"),
          fields[0].replacingOccurrences(of: ":", with: "-") == String(name.prefix(24)) else { return nil }
      } else if i == rows.count - 1 {
        guard ["stop", "ups", charging ? "battery" : "ac"].contains(fields[1]) || (charging && fields[1] == "full") else { return nil }
      } else if !["sample","sleep","wake","screen","pause","resume"].contains(fields[1]) { return nil }
    }
    return Item(name: name, inode: s.st_ino, device: s.st_dev, size: s.st_size,
      seconds: s.st_mtimespec.tv_sec, nanos: s.st_mtimespec.tv_nsec)
  }

  static func preview(directory: URL, days: Int?, now: Date = Date()) throws -> HistoryRetentionResult {
    let cutoff = days.map { now.timeIntervalSince1970 - Double(boundedDays($0)) * 86400 } ?? .infinity
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    return HistoryRetentionResult(items: names.sorted().compactMap { name in
      guard let item = inspect(directory.appendingPathComponent(name)), item.modified < cutoff else { return nil }
      return item
    })
  }

  static func recoverClaims(directory: URL) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasPrefix(".retiring-") }
    for name in names {
      let box = directory.appendingPathComponent(name)
      let boxFD = open(box.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard boxFD >= 0 else { throw POSIXError(.EIO) }
      var boxInfo = stat()
      guard fstat(boxFD, &boxInfo) == 0, boxInfo.st_mode & (S_IFMT | 0o777) == S_IFDIR | 0o700,
        boxInfo.st_uid == getuid() else { close(boxFD); throw POSIXError(.EIO) }
      let children = try FileManager.default.contentsOfDirectory(atPath: box.path)
      guard children.count <= 1 else { close(boxFD); throw POSIXError(.EIO) }
      if let child = children.first {
        let fd = openat(boxFD, child, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { close(boxFD); throw POSIXError(.EIO) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
          opened.st_uid == getuid(), opened.st_nlink == 1,
          ftruncate(fd, 0) == 0, fsync(fd) == 0 else {
          close(fd); close(boxFD); throw POSIXError(.EIO)
        }
        var named = stat()
        guard fstatat(boxFD, child, &named, AT_SYMLINK_NOFOLLOW) == 0,
          named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else {
          close(fd); close(boxFD); throw POSIXError(.EIO)
        }
#if TESTING
        try beforeClaimUnlink?(box.appendingPathComponent(child))
#endif
        guard fstatat(boxFD, child, &named, AT_SYMLINK_NOFOLLOW) == 0,
          named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else {
          close(fd); close(boxFD); throw POSIXError(.EIO)
        }
        let removed = child.withCString { directoryFcntl(boxFD, 57, $0) }
        guard removed == 0 else { close(fd); close(boxFD); throw POSIXError(.EIO) }
        close(fd)
      }
      close(boxFD)
      guard rmdir(box.path) == 0 else { throw POSIXError(.EIO) }
    }
  }

  // Claim the directory entry first. Never unlink the public archive pathname.
  static func cleanup(directory: URL, approved: HistoryRetentionResult) throws -> HistoryRetentionResult {
    try recoverClaims(directory: directory)
    var result = HistoryRetentionResult()
    for item in approved.items {
      guard !item.name.contains("/"), !item.name.contains("\0") else { continue }
      let original = directory.appendingPathComponent(item.name)
      guard inspect(original) == item else { continue }
      let box = directory.appendingPathComponent(".retiring-" + UUID().uuidString)
      guard mkdir(box.path, 0o700) == 0 else { throw POSIXError(.EIO) }
      let claimed = box.appendingPathComponent(item.name)
      guard renamex_np(original.path, claimed.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EIO) }
#if TESTING
      try afterClaim?(claimed)
#endif
      let fd = open(claimed.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw POSIXError(.EIO) }
      var opened = stat()
      guard fstat(fd, &opened) == 0, opened.st_dev == item.device, opened.st_ino == item.inode,
        opened.st_size == item.size, opened.st_uid == getuid(), opened.st_nlink == 1,
        ftruncate(fd, 0) == 0, fsync(fd) == 0 else {
        close(fd)
        guard renamex_np(claimed.path, original.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(.EEXIST) }
        throw POSIXError(.EIO)
      }
      let boxFD = open(box.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      var named = stat()
      guard boxFD >= 0, fstatat(boxFD, item.name, &named, AT_SYMLINK_NOFOLLOW) == 0,
        named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else {
        if boxFD >= 0 { close(boxFD) }
        close(fd)
        throw POSIXError(.EIO)
      }
#if TESTING
      try beforeClaimUnlink?(claimed)
#endif
      guard fstatat(boxFD, item.name, &named, AT_SYMLINK_NOFOLLOW) == 0,
        named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else {
        close(boxFD); close(fd); throw POSIXError(.EIO)
      }
      let removed = item.name.withCString { directoryFcntl(boxFD, 57, $0) }
      guard removed == 0 else { close(boxFD); close(fd); throw POSIXError(.EIO) }
      close(boxFD)
      close(fd)
      guard rmdir(box.path) == 0 else { throw POSIXError(.EIO) }
      result.items.append(item)
    }
    return result
  }
}