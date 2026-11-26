import AppKit
import CoveCore
import Foundation

/// Builds the localized Eject "in use" alert body without exposing file paths or document names.
@MainActor
enum VolumeEjectAlert {
  static let maxDisplayedEntries = 5

  /// Captures a Sendable snapshot of running applications on the main actor.
  static func captureRunningApps() -> [RunningAppSnapshot] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard app.processIdentifier > 0, let name = app.localizedName, !name.isEmpty else { return nil }
      return RunningAppSnapshot(
        pid: app.processIdentifier,
        localizedName: name,
        isRegularApp: app.activationPolicy == .regular,
        bundlePath: app.bundleURL?.standardizedFileURL.path
      )
    }
  }

  /// Formats a single busy entry as app name, app + process name, or process name only.
  static func formatEntry(_ entry: VolumeBusyEntry) -> String? {
    switch (entry.appName, entry.processName) {
    case let (app?, proc?) where app.caseInsensitiveCompare(proc) != .orderedSame:
      return L("%@（%@）", app, proc)
    case let (app?, _):
      return app
    case let (nil, proc?):
      return proc
    case (nil, nil):
      return nil
    }
  }

  /// Returns the alert informativeText, falling back to the generic guidance when nothing was confirmed.
  static func informativeText(for entries: [VolumeBusyEntry], maxDisplayed: Int = maxDisplayedEntries) -> String {
    let labels = entries.compactMap(formatEntry)
    guard !labels.isEmpty else {
      return L("このドライブは使用中です。ファイル操作の完了を待ち、開いている書類やこのドライブを使用するターミナルを閉じてから、もう一度取り出してください。")
    }

    let limit = max(1, maxDisplayed)
    let shown = labels.prefix(limit)
    var lines = shown.map { L("・%@", $0) }
    let remaining = labels.count - shown.count
    if remaining > 0 {
      lines.append(L("・ほか %@件", String(remaining)))
    }

    let header = L("以下のアプリまたはプロセスがこのドライブを使用中です。終了または閉じてから、もう一度取り出してください。")
    return header + "\n\n" + lines.joined(separator: "\n")
  }
}
