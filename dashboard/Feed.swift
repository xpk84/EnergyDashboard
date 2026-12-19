import Foundation

final class Feed {
  let directory: URL
  let deliver: ([[String: String]], [String], Int) -> Void
  init(_ directory: URL, _ deliver: @escaping ([[String: String]], [String], Int) -> Void) {
    self.directory = directory
    self.deliver = deliver
  }
  private var versions = [String: String]()
  private var folder: DispatchSourceFileSystemObject?
  private var file: DispatchSourceFileSystemObject?
  private var pending: DispatchWorkItem?
  private var running = false
  private let pattern = try! NSRegularExpression(
    pattern: #"^\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d\.\d{3}Z_[0-9A-F]{8}\.csv\z"#)
  func start() {
    running = true
    scan()
  }
  func stop() {
    running = false
    pending?.cancel()
    pending = nil
    folder?.cancel()
    file?.cancel()
    folder = nil
    file = nil
    versions.removeAll()
  }
  private func schedule(_ delay: Double = 0.1) {
    guard running else { return }
    pending?.cancel()
    let job = DispatchWorkItem { [weak self] in self?.scan() }
    pending = job
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: job)
  }
  private func observe(_ fd: Int32) -> DispatchSourceFileSystemObject {
    let s = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .revoke, .attrib],
      queue: .main)
    s.setEventHandler { [weak self] in self?.schedule() }
    s.setCancelHandler { close(fd) }
    s.resume()
    return s
  }
  private func scan() {
    guard running else { return }
    let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard dir >= 0 else {
      deliver([], [], 1)
      schedule(5)
      return
    }
    let oldFolder = folder
    folder = observe(dir)
    oldFolder?.cancel()
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
      deliver([], [], 1)
      schedule(5)
      return
    }
    let names = entries.filter {
      pattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
    }.sorted(by: >)
    var changed = [[String: String]]()
    var next = [String: String]()
    var errors = 0
    var target: String?
    var replacement: DispatchSourceFileSystemObject?
    var retry = false
    var targetFailed = false
    func unavailable(_ name: String) {
      errors += 1
      retry = true
      if target == name { targetFailed = true }
      next[name] = versions[name]
    }
    for name in names {
      var st = stat()
      guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
        if errno != ENOENT {
          unavailable(name)
          if target == nil { target = name }
        }
        continue
      }
      guard st.st_mode & S_IFMT == S_IFREG,
        st.st_uid == getuid(), st.st_nlink == 1
      else { continue }
      let signature =
        "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
      if target == nil { target = name }
      if target != name && versions[name] == signature {
        next[name] = signature
        continue
      }
      let fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else {
        unavailable(name)
        continue
      }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      var now = stat()
      guard fstat(fd, &now) == 0, now.st_ino == st.st_ino, now.st_dev == st.st_dev,
        now.st_mode & S_IFMT == S_IFREG, now.st_nlink == 1
      else {
        unavailable(name)
        continue
      }
      // Arm before reading to avoid losing an append during initial load.
      if target == name {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        if copy >= 0 {
          replacement = observe(copy)
        } else {
          errors += 1
          retry = true
        }
      }
      if versions[name] == signature && now.st_size == st.st_size {
        next[name] = signature
        continue
      }
      guard now.st_size <= 8_000_000 else {
        errors += 1
        continue
      }
      guard let data = try? handle.read(upToCount: 8_000_001),
        data.count >= now.st_size, data.count <= 8_000_000,
        let csv = String(data: data, encoding: .utf8)
      else {
        unavailable(name)
        continue
      }
      changed.append(["name": name, "csv": csv])
      next[name] = signature
    }
    // Keep the previous watcher and cached CSV when a transient read fails.
    if let replacement {
      if let target, next[target] != nil && !targetFailed {
        let prior = file
        file = replacement
        prior?.cancel()
      } else {
        replacement.cancel()
      }
    } else if target == nil {
      file?.cancel()
      file = nil
    }
    if retry { schedule(1) }
    let removed = versions.keys.filter { next[$0] == nil }
    versions = next
    deliver(changed, removed, errors)
  }
  deinit { stop() }
}
