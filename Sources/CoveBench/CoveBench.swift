import CoveCore
import Darwin
import Foundation

struct Measurement: Codable, Sendable {
  let operation: String
  let cache: String
  let seconds: Double
  let cpuSeconds: Double
  let residentBytesAfter: UInt64
}
func cpuSeconds() -> Double {
  var value = rusage()
  getrusage(RUSAGE_SELF, &value)
  return Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec) + Double(
    value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1_000_000
}
func residentBytes() -> UInt64 {
  var info = mach_task_basic_info()
  var count = mach_msg_type_number_t(
    MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
  let result = withUnsafeMutablePointer(to: &info) { ptr in
    ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}
func measure<T: Sendable>(_ name: String, cache: String, work: @Sendable () async throws -> T)
  async rethrows -> (T, Measurement)
{
  let start = ContinuousClock.now
  let cpu = cpuSeconds()
  let result = try await work()
  let duration = start.duration(to: .now).components
  return (
    result,
    Measurement(
      operation: name, cache: cache,
      seconds: Double(duration.seconds) + Double(duration.attoseconds) / 1e18,
      cpuSeconds: cpuSeconds() - cpu, residentBytesAfter: residentBytes())
  )
}
@main struct CoveBench {
  static func main() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-bench-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    var measurements: [Measurement] = []
    let service = DirectoryService()
    for count in [1_000, 10_000, 100_000] {
      let folder = root.appendingPathComponent("files-\(count)")
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      for i in 0..<count {
        let name = String(format: "DSC%06d.%@", i, i % 2 == 0 ? "ARW" : "JPG")
        guard
          autoreleasepool(invoking: {
            fm.createFile(
              atPath: folder.appendingPathComponent(name).path, contents: Data([UInt8(i % 256)]))
          })
        else { throw CoveError.io("fixture generation failed") }
      }
      // Generation has already populated the OS cache. This is NOT a physical cold disk test.
      let (entries, first) = try await measure(
        "list-\(count)", cache: "first-call/no-app-cache/OS-uncontrolled"
      ) { try await service.entries(at: folder) }
      guard entries.count == count else { throw CoveError.io("listing count mismatch") }
      measurements.append(first)
      let (_, warm) = try await measure(
        "list-\(count)", cache: "repeat/no-app-cache/OS-uncontrolled"
      ) { try await service.entries(at: folder) }
      measurements.append(warm)
      let (_, search) = try await measure("name-search-\(count)", cache: "in-memory-snapshot") {
        try await service.search(in: entries, query: "001")
      }
      measurements.append(search)
      let (stats, statTime) = try await measure(
        "folder-statistics-\(count)", cache: "OS-uncontrolled"
      ) { try await service.statistics(at: folder) }
      guard stats.files == count && stats.bytes == count else {
        throw CoveError.io("statistics mismatch")
      }
      measurements.append(statTime)
    }
    let source = root.appendingPathComponent("payload-256MiB.bin")
    guard fm.createFile(atPath: source.path, contents: nil) else {
      throw CoveError.io("fixture creation failed")
    }
    let writer = try FileHandle(forWritingTo: source)
    // Non-sparse synthetic bytes. APFS may clone the subsequent copy; SHA rereads all content.
    for i in 0..<256 {
      try autoreleasepool {
        try writer.write(contentsOf: Data(repeating: UInt8(i), count: 1_048_576))
      }
    }
    try writer.synchronize()
    try writer.close()
    for label in ["first-call", "repeat"] {
      let (_, hashTime) = try await measure("sha256-256MiB", cache: label + "/OS-uncontrolled") {
        try await Task.detached { try FileIntegrity.sha256(at: source) }.value
      }
      measurements.append(hashTime)
    }
    let ops = FileOperations(journalURL: root.appendingPathComponent("audit/log.jsonl"))
    let (_, copyTime) = try await measure(
      "verified-copy-256MiB", cache: "OS-uncontrolled/APFS-clone-possible/three-manifest-reads"
    ) { try await ops.copy(source, to: root.appendingPathComponent("copy.bin")) }
    measurements.append(copyTime)
    struct Report: Codable {
      let date: String
      let os: String
      let cores: Int
      let memoryBytes: UInt64
      let note: String
      let measurements: [Measurement]
    }
    let report = Report(
      date: ISO8601DateFormatter().string(from: Date()),
      os: ProcessInfo.processInfo.operatingSystemVersionString,
      cores: ProcessInfo.processInfo.processorCount,
      memoryBytes: ProcessInfo.processInfo.physicalMemory,
      note:
        "Core API microbenchmark, release build. OS page cache uncontrolled. RAW suffix fixtures are one-byte synthetic files, not valid photos. UI paint/ARW/EXIF/4 panes not measured. RSS is process snapshot, not peak allocation. CPU seconds are process-wide user+system time.",
      measurements: measurements)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(report), as: UTF8.self))
  }
}
