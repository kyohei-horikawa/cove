import Darwin
import Foundation

/// A single confirmed user-visible app and/or process holding a mounted volume open.
/// Intentionally contains no file paths or document names.
public struct VolumeBusyEntry: Equatable, Hashable, Sendable {
  public let appName: String?
  public let processName: String?

  public init(appName: String?, processName: String?) {
    self.appName = Self.sanitize(appName)
    self.processName = Self.sanitize(processName)
  }

  /// Whether this entry carries at least one displayable identifier.
  public var isValid: Bool {
    appName != nil || processName != nil
  }

  private static func sanitize(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // Never leak filesystem paths in case a caller passes one.
    if trimmed.contains("/") {
      let leaf = URL(fileURLWithPath: trimmed).lastPathComponent
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return leaf.isEmpty || leaf == "/" ? nil : leaf
    }
    return trimmed
  }
}

/// Snapshot of a running macOS application (captured on the caller side from NSWorkspace)
/// so volume inspection remains AppKit-free, Sendable, and unit-testable.
public struct RunningAppSnapshot: Equatable, Sendable {
  public let pid: Int32
  public let localizedName: String
  public let isRegularApp: Bool
  public let bundlePath: String?

  public init(pid: Int32, localizedName: String, isRegularApp: Bool, bundlePath: String? = nil) {
    self.pid = pid
    self.localizedName = localizedName
    self.isRegularApp = isRegularApp
    self.bundlePath = bundlePath
  }
}

/// Best-effort, single-volume, time-bounded inspector for processes holding a mounted volume open.
/// Uses normal-user `libproc` APIs only (no sudo, no extra TCC permissions, no forced unmount/kill,
/// and never reads or returns open file paths or document names).
public enum VolumeBusyProcessInspector {
  public static let defaultTimeout: Duration = .milliseconds(800)

  /// Raw process metadata discovered for a matched PID (internal/testable representation).
  public struct MatchedProcess: Equatable, Sendable {
    public let pid: Int32
    public let parentPID: Int32
    public let processName: String
    public let executablePath: String?

    public init(pid: Int32, parentPID: Int32, processName: String, executablePath: String?) {
      self.pid = pid
      self.parentPID = parentPID
      self.processName = processName
      self.executablePath = executablePath
    }
  }

  /// Inspects a single mounted volume asynchronously without blocking the caller's thread.
  /// Returns an empty list if `volumeURL` is `/`, a symlink, not a mount root, inaccessible, or times out.
  public static func inspect(
    volumeURL: URL,
    timeout: Duration = defaultTimeout,
    runningApps: [RunningAppSnapshot] = []
  ) async -> [VolumeBusyEntry] {
    guard volumeURL.isFileURL else { return [] }
    let normalized = URL(fileURLWithPath: volumeURL.standardizedFileURL.path)
    guard normalized.path != "/" else { return [] }

    let clampedTimeout = timeout < .milliseconds(50) ? .milliseconds(50) : timeout
    let deadline = ContinuousClock.now + clampedTimeout

    let scanTask = Task.detached(priority: .userInitiated) {
      Self.inspectSync(volumeURL: normalized, deadline: deadline, runningApps: runningApps)
    }

    return await withTaskGroup(of: [VolumeBusyEntry]?.self) { group in
      group.addTask {
        await scanTask.value
      }
      group.addTask {
        try? await Task.sleep(for: clampedTimeout)
        return nil
      }
      let first = await group.next() ?? nil
      scanTask.cancel()
      group.cancelAll()
      return first ?? []
    }
  }

  /// Synchronous bounded scan of a single mounted volume's `st_dev` via `libproc`.
  public static func inspectSync(
    volumeURL: URL,
    deadline: ContinuousClock.Instant,
    runningApps: [RunningAppSnapshot] = []
  ) -> [VolumeBusyEntry] {
    guard let targetDev = validatedVolumeDeviceID(for: volumeURL) else { return [] }
    let pids = listAllPIDs()
    guard !pids.isEmpty else { return [] }

    var matched: [MatchedProcess] = []
    var seenPIDs = Set<Int32>()

    for pid in pids {
      if Task.isCancelled || ContinuousClock.now >= deadline { break }
      guard pid > 0, seenPIDs.insert(pid).inserted else { continue }
      guard processHoldsDevice(pid: pid, targetDev: targetDev, deadline: deadline) else { continue }
      if let info = readProcessMetadata(pid: pid) {
        matched.append(info)
      }
    }

    return resolveEntries(
      matched: matched,
      runningApps: runningApps,
      parentLookup: { pid in readParentPID(pid: pid) },
      bundleNameLookup: { path in localizedAppName(atBundlePath: path) }
    )
  }

  /// Pure resolution, deduplication, and deterministic sorting of matched processes into display entries.
  public static func resolveEntries(
    matched: [MatchedProcess],
    runningApps: [RunningAppSnapshot],
    parentLookup: (Int32) -> Int32?,
    bundleNameLookup: (String) -> String?
  ) -> [VolumeBusyEntry] {
    let appsByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0) })
    let appsByBundlePath: [String: RunningAppSnapshot] = Dictionary(
      runningApps.compactMap { app in
        guard let bp = app.bundlePath, !bp.isEmpty else { return nil }
        return (URL(fileURLWithPath: bp).standardizedFileURL.path, app)
      },
      uniquingKeysWith: { first, _ in first }
    )

    var resolved: [VolumeBusyEntry] = []
    for proc in matched {
      let entry = resolveSingle(
        proc: proc,
        appsByPID: appsByPID,
        appsByBundlePath: appsByBundlePath,
        parentLookup: parentLookup,
        bundleNameLookup: bundleNameLookup
      )
      if entry.isValid {
        resolved.append(entry)
      }
    }

    // Deduplicate while preserving best specificity:
    // If an app already appears with no subprocess (main app itself), keep it;
    // deduplicate identical (appName, processName) pairs case-insensitively.
    var seenKeys = Set<String>()
    var unique: [VolumeBusyEntry] = []
    for entry in resolved {
      let key = "\((entry.appName ?? "").lowercased())\u{0}\((entry.processName ?? "").lowercased())"
      if seenKeys.insert(key).inserted {
        unique.append(entry)
      }
    }

    return unique.sorted { lhs, rhs in
      let lhsHasApp = lhs.appName != nil
      let rhsHasApp = rhs.appName != nil
      if lhsHasApp != rhsHasApp { return lhsHasApp }
      let lhsPrimary = (lhs.appName ?? lhs.processName ?? "").localizedCaseInsensitiveCompare(
        rhs.appName ?? rhs.processName ?? "")
      if lhsPrimary != .orderedSame { return lhsPrimary == .orderedAscending }
      let lhsSub = lhs.processName ?? ""
      let rhsSub = rhs.processName ?? ""
      if lhsSub.isEmpty != rhsSub.isEmpty { return lhsSub.isEmpty }
      return lhsSub.localizedCaseInsensitiveCompare(rhsSub) == .orderedAscending
    }
  }

  private static func resolveSingle(
    proc: MatchedProcess,
    appsByPID: [Int32: RunningAppSnapshot],
    appsByBundlePath: [String: RunningAppSnapshot],
    parentLookup: (Int32) -> Int32?,
    bundleNameLookup: (String) -> String?
  ) -> VolumeBusyEntry {
    // 1. Direct match in running applications (the process itself is the app).
    if let app = appsByPID[proc.pid] {
      // Check if it's a helper nested inside an outer .app bundle (e.g. Electron/Chromium helper).
      if let execPath = proc.executablePath,
         let outerBundle = outermostAppBundlePath(forExecutablePath: execPath),
         let appBundle = app.bundlePath.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }),
         outerBundle != appBundle
      {
        let outerName = appsByBundlePath[outerBundle]?.localizedName ?? bundleNameLookup(outerBundle)
        if let outerName, !outerName.isEmpty {
          let sub = namesEffectivelyEqual(outerName, proc.processName) ? nil : proc.processName
          return VolumeBusyEntry(appName: outerName, processName: sub)
        }
      }
      return VolumeBusyEntry(appName: app.localizedName, processName: nil)
    }

    // 2. Executable resides inside an outer `.app` bundle (e.g. XPC service or helper binary).
    if let execPath = proc.executablePath,
       let outerBundle = outermostAppBundlePath(forExecutablePath: execPath)
    {
      let bundleAppName = appsByBundlePath[outerBundle]?.localizedName ?? bundleNameLookup(outerBundle)
      if let bundleAppName, !bundleAppName.isEmpty {
        let isMainExecutable = isMainAppExecutable(executablePath: execPath, bundlePath: outerBundle)
        let sub = (isMainExecutable || namesEffectivelyEqual(bundleAppName, proc.processName))
          ? nil
          : proc.processName
        return VolumeBusyEntry(appName: bundleAppName, processName: sub)
      }
    }

    // 3. Walk parent PID chain to find an enclosing regular GUI app (e.g. Terminal / Ghostty / VS Code).
    var currentPID = proc.parentPID
    var visited = Set<Int32>([proc.pid])
    for _ in 0..<12 {
      guard currentPID > 1, visited.insert(currentPID).inserted else { break }
      if let ancestorApp = appsByPID[currentPID], ancestorApp.isRegularApp {
        let sub = namesEffectivelyEqual(ancestorApp.localizedName, proc.processName)
          ? nil
          : proc.processName
        return VolumeBusyEntry(appName: ancestorApp.localizedName, processName: sub)
      }
      guard let nextParent = parentLookup(currentPID) else { break }
      currentPID = nextParent
    }

    // 4. Standalone CLI / background process with no confirmed GUI app owner.
    return VolumeBusyEntry(appName: nil, processName: proc.processName)
  }

  private static func namesEffectivelyEqual(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespacesAndNewlines)
      .caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
  }

  /// Extracts the outermost `.app` bundle path containing `executablePath`, if any.
  public static func outermostAppBundlePath(forExecutablePath executablePath: String) -> String? {
    let std = URL(fileURLWithPath: executablePath).standardizedFileURL.path
    let components = std.split(separator: "/", omittingEmptySubsequences: true)
    var built = ""
    for comp in components {
      built += "/" + comp
      if comp.hasSuffix(".app") {
        return built
      }
    }
    return nil
  }

  private static func isMainAppExecutable(executablePath: String, bundlePath: String) -> Bool {
    let stdExec = URL(fileURLWithPath: executablePath).standardizedFileURL.path
    let prefix = bundlePath + "/Contents/MacOS/"
    guard stdExec.hasPrefix(prefix) else { return false }
    let remainder = stdExec.dropFirst(prefix.count)
    return !remainder.contains("/")
  }

  private static func localizedAppName(atBundlePath bundlePath: String) -> String? {
    let url = URL(fileURLWithPath: bundlePath)
    if let bundle = Bundle(url: url) {
      if let display = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
        return display
      }
      if let name = bundle.localizedInfoDictionary?["CFBundleName"] as? String, !name.isEmpty {
        return name
      }
      if let display = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
        return display
      }
      if let name = bundle.infoDictionary?["CFBundleName"] as? String, !name.isEmpty {
        return name
      }
    }
    let fallback = url.deletingPathExtension().lastPathComponent
    return fallback.isEmpty ? nil : fallback
  }

  // MARK: - Low-level libproc / Darwin helpers (single-volume st_dev matching only)

  /// Validates that `volumeURL` is a non-root, non-symlink mounted volume root and returns its `st_dev`.
  static func validatedVolumeDeviceID(for volumeURL: URL) -> UInt32? {
    guard volumeURL.isFileURL else { return nil }
    let mountPath = volumeURL.standardizedFileURL.path
    guard mountPath != "/" else { return nil }

    var st = stat()
    let lstatOK = mountPath.withCString { lstat($0, &st) == 0 }
    guard lstatOK else { return nil }
    // Never follow a symlink.
    guard (st.st_mode & S_IFMT) != S_IFLNK else { return nil }

    var sfs = statfs()
    let statfsOK = mountPath.withCString { statfs($0, &sfs) == 0 }
    guard statfsOK else { return nil }

    let actualMountPoint = withUnsafePointer(to: sfs.f_mntonname) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
    }
    let normalizedActual = URL(fileURLWithPath: actualMountPoint).standardizedFileURL.path
    guard normalizedActual == mountPath else { return nil }

    let dev = UInt32(bitPattern: st.st_dev)
    return dev == 0 ? nil : dev
  }

  private static func listAllPIDs() -> [Int32] {
    let estimatedBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
    guard estimatedBytes > 0 else { return [] }
    let capacity = Int(estimatedBytes) / MemoryLayout<pid_t>.size + 64
    var pids = [pid_t](repeating: 0, count: capacity)
    let actualBytes = proc_listpids(
      UInt32(PROC_ALL_PIDS), 0, &pids, Int32(capacity * MemoryLayout<pid_t>.size))
    guard actualBytes > 0 else { return [] }
    let count = min(capacity, Int(actualBytes) / MemoryLayout<pid_t>.size)
    return Array(pids.prefix(count))
  }

  private static func processHoldsDevice(
    pid: Int32,
    targetDev: UInt32,
    deadline: ContinuousClock.Instant
  ) -> Bool {
    // 1. Check current working directory and root directory.
    var vpi = proc_vnodepathinfo()
    let vpiSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, vpiSize) == vpiSize {
      if matchesDevice(vpi.pvi_cdir.vip_vi.vi_stat, targetDev: targetDev)
        || matchesDevice(vpi.pvi_rdir.vip_vi.vi_stat, targetDev: targetDev)
      {
        return true
      }
    }

    // 2. Check open vnode file descriptors (never reading vip_path).
    let fdBytesEstimate = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    if fdBytesEstimate > 0 {
      let maxFDs = 4096
      let fdCountEst = min(maxFDs, Int(fdBytesEstimate) / MemoryLayout<proc_fdinfo>.size + 16)
      var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCountEst)
      let fdBytes = proc_pidinfo(
        pid, PROC_PIDLISTFDS, 0, &fds, Int32(fdCountEst * MemoryLayout<proc_fdinfo>.size))
      if fdBytes > 0 {
        let count = min(fdCountEst, Int(fdBytes) / MemoryLayout<proc_fdinfo>.size)
        var fvpi = vnode_fdinfowithpath()
        let fvpiSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for i in 0..<count {
          if i & 63 == 0 && (Task.isCancelled || ContinuousClock.now >= deadline) {
            return false
          }
          if fds[i].proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            let ret = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &fvpi, fvpiSize)
            if ret == fvpiSize && matchesDevice(fvpi.pvip.vip_vi.vi_stat, targetDev: targetDev) {
              return true
            }
          }
        }
      }
    }

    // 3. Check memory-mapped vnodes (executables, shared libraries, mmap'd files).
    var address: UInt64 = 0
    var rpi = proc_regionwithpathinfo()
    let rpiSize = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
    let maxRegions = 512
    for i in 0..<maxRegions {
      if i & 63 == 0 && (Task.isCancelled || ContinuousClock.now >= deadline) {
        return false
      }
      let ret = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &rpi, rpiSize)
      if ret != rpiSize { break }
      if matchesDevice(rpi.prp_vip.vip_vi.vi_stat, targetDev: targetDev) {
        return true
      }
      let nextAddress = rpi.prp_prinfo.pri_address &+ rpi.prp_prinfo.pri_size
      if nextAddress <= address { break }
      address = nextAddress
    }

    return false
  }

  private static func matchesDevice(_ statInfo: vinfo_stat, targetDev: UInt32) -> Bool {
    statInfo.vst_dev == targetDev && statInfo.vst_ino != 0
  }

  private static func readParentPID(pid: Int32) -> Int32? {
    var bsd = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
    return Int32(bsd.pbi_ppid)
  }

  private static func readProcessMetadata(pid: Int32) -> MatchedProcess? {
    var bsd = proc_bsdinfo()
    let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
    let hasBSD = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize

    var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
    let execPath: String? = pathLen > 0
      ? String(decoding: pathBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
      : nil

    var name = ""
    if let execPath, !execPath.isEmpty {
      name = URL(fileURLWithPath: execPath).lastPathComponent
    }
    if name.isEmpty && hasBSD {
      name = withUnsafePointer(to: bsd.pbi_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(2 * MAXCOMLEN)) { String(cString: $0) }
      }
    }
    if name.isEmpty && hasBSD {
      name = withUnsafePointer(to: bsd.pbi_comm) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
      }
    }
    guard !name.isEmpty else { return nil }

    let ppid = hasBSD ? Int32(bsd.pbi_ppid) : 0
    return MatchedProcess(pid: pid, parentPID: ppid, processName: name, executablePath: execPath)
  }
}
