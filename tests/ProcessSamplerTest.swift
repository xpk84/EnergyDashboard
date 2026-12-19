import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else {
    print("FAIL: \(message)")
    exit(1)
  }
  print("PASS: \(message)")
}

func counter(
  pid: Int32 = 42,
  start: UInt64 = 7,
  cpu: UInt64,
  rss: UInt64 = 4_096,
  name: String = "worker"
) -> ProcessCounter {
  ProcessCounter(
    pid: pid,
    startIdentity: start,
    cumulativeCPUNanoseconds: cpu,
    residentBytes: rss,
    displayName: name)
}

@main
struct ProcessSamplerTests {
  static func main() {
    if CommandLine.arguments.dropFirst() == ["--live"] {
      let sampler = ProcessSampler.live()
      _ = sampler.sample(awakeIntervalNanoseconds: nil)
      Thread.sleep(forTimeInterval: 0.1)
      let processes = sampler.sample(awakeIntervalNanoseconds: 100_000_000)
      require(!processes.isEmpty, "live non-root libproc sampling returns process counters")
      print("INFO: live sampler returned \(processes.count) delta candidates")
      return
    }

    let counterFields = Set(Mirror(reflecting: counter(cpu: 0)).children.compactMap(\.label))
    require(
      counterFields
        == [
          "pid", "startIdentity", "cumulativeCPUNanoseconds", "residentBytes", "displayName",
        ],
      "counter model contains only PID, start identity, CPU time, RSS, and short display name")

    var startupReads = [[counter(pid: 1, start: 1, cpu: 50_000_000_000, name: "startup")]]
    let startupSampler = ProcessSampler { startupReads.removeFirst() }
    require(
      startupSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).isEmpty,
      "the first sample establishes a baseline instead of reporting lifetime CPU")

    var reads = [
      [counter(cpu: 1_000_000_000)],
      [counter(cpu: 3_500_000_000)],
    ]
    let sampler = ProcessSampler { reads.removeFirst() }
    _ = sampler.sample(awakeIntervalNanoseconds: nil)
    let processes = sampler.sample(awakeIntervalNanoseconds: 1_000_000_000)
    require(
      processes == [
        LiveProcess(
          pid: 42,
          startIdentity: 7,
          displayName: "worker",
          cpuPercent: 250,
          residentBytes: 4_096)
      ],
      "CPU delta uses the injected awake interval and may exceed 100 percent")

    var reusedPIDReads = [
      [counter(pid: 88, start: 1, cpu: 1_000_000_000, name: "old")],
      [counter(pid: 88, start: 2, cpu: 3_000_000_000, name: "new")],
    ]
    let reusedPIDSampler = ProcessSampler { reusedPIDReads.removeFirst() }
    _ = reusedPIDSampler.sample(awakeIntervalNanoseconds: nil)
    require(
      reusedPIDSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).isEmpty,
      "PID reuse is baselined by PID plus process start identity")

    var unorderedReads = [
      [
        counter(pid: 9, start: 1, cpu: 1_000_000_000, name: "nine"),
        counter(pid: 3, start: 1, cpu: 1_000_000_000, name: "three"),
      ],
      [
        counter(pid: 9, start: 1, cpu: 2_000_000_000, name: "nine"),
        counter(pid: 3, start: 1, cpu: 2_000_000_000, name: "three"),
      ],
    ]
    let unorderedSampler = ProcessSampler { unorderedReads.removeFirst() }
    _ = unorderedSampler.sample(awakeIntervalNanoseconds: nil)
    require(
      unorderedSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).map(\.pid) == [3, 9],
      "sampler candidates are deterministic regardless of source enumeration order")

    var inaccessibleReads = [
      [
        counter(pid: 5, start: 1, cpu: 1_000_000_000, name: "temporarily-hidden"),
        counter(pid: 6, start: 1, cpu: 1_000_000_000, name: "visible"),
      ],
      [counter(pid: 6, start: 1, cpu: 2_000_000_000, name: "visible")],
      [
        counter(pid: 5, start: 1, cpu: 9_000_000_000, name: "temporarily-hidden"),
        counter(pid: 6, start: 1, cpu: 3_000_000_000, name: "visible"),
      ],
    ]
    let inaccessibleSampler = ProcessSampler { inaccessibleReads.removeFirst() }
    _ = inaccessibleSampler.sample(awakeIntervalNanoseconds: nil)
    require(
      inaccessibleSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).map(\.pid) == [6],
      "disappeared or inaccessible PIDs are omitted")
    require(
      inaccessibleSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).map(\.pid) == [6],
      "a PID returning after an inaccessible sample receives a fresh baseline")

    var wakeReads = [
      [counter(pid: 7, start: 1, cpu: 1_000_000_000, name: "awake")],
      [counter(pid: 7, start: 1, cpu: 2_000_000_000, name: "awake")],
      [counter(pid: 7, start: 1, cpu: 100_000_000_000, name: "awake")],
      [counter(pid: 7, start: 1, cpu: 101_000_000_000, name: "awake")],
    ]
    let wakeSampler = ProcessSampler { wakeReads.removeFirst() }
    _ = wakeSampler.sample(awakeIntervalNanoseconds: nil)
    _ = wakeSampler.sample(awakeIntervalNanoseconds: 1_000_000_000)
    require(
      wakeSampler.sample(awakeIntervalNanoseconds: nil).isEmpty,
      "wake notification produces a baseline-only sample")
    require(
      wakeSampler.sample(awakeIntervalNanoseconds: 1_000_000_000).map(\.cpuPercent) == [100],
      "the first post-wake delta excludes CPU accumulated before the wake baseline")
  }
}
