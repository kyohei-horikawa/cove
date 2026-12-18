import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func transferProgressBarUpdatesCancelButtonAndHidesCleanly() async throws {
    _ = NSApplication.shared
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "cove-gui-progress-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let controller = BrowserWindowController(
      initial: tmp,
      operations: FileOperations(journalURL: tmp.appendingPathComponent("ops.jsonl")))
    defer { controller.window?.close() }

    #expect(controller.transferProgressBar.isHidden == true)
    #expect(controller.transferCancelButton.isHidden == true)

    controller.busy = true
    let session = controller.beginTransferProgress(kind: .move, itemCount: 1, firstFileName: "video.mp4")
    #expect(controller.statusNotice.isHidden == false)
    #expect(controller.transferProgressBar.isHidden == false)
    #expect(controller.transferProgressBar.isIndeterminate == true)
    #expect(controller.transferCancelButton.isHidden == false)
    #expect(controller.transferCancelButton.isEnabled == true)
    #expect(controller.transferFileLabel.stringValue == "video.mp4")

    // Single-item copying update switches to determinate bar matching phase bytes
    controller.updateTransferProgress(
      sessionID: session,
      kind: .move,
      itemIndex: 0,
      itemCount: 1,
      priorBytes: 0,
      itemBytes: 1_000_000,
      batchTotalBytes: 1_000_000,
      progress: FileTransferProgress(
        phase: .copying,
        completedBytes: 420_000,
        totalBytes: 1_000_000,
        fractionCompleted: 0.21,
        phaseFraction: 0.42,
        currentFileName: "video.mp4"))
    #expect(controller.transferProgressBar.isIndeterminate == false)
    #expect(abs(controller.transferProgressBar.doubleValue - 0.42) < 0.001)
    #expect(controller.statusLabel.stringValue.contains("42%"))
    #expect(!controller.transferBytesLabel.stringValue.isEmpty)

    // Multi-item batch update computes combined progress across items
    controller.updateTransferProgress(
      sessionID: session,
      kind: .move,
      itemIndex: 1,
      itemCount: 3,
      priorBytes: 1_000_000,
      itemBytes: 2_000_000,
      batchTotalBytes: 4_000_000,
      progress: FileTransferProgress(
        phase: .verifying,
        completedBytes: 1_000_000,
        totalBytes: 2_000_000,
        fractionCompleted: 0.75,
        phaseFraction: 0.5,
        currentFileName: "second.mp4"))
    #expect(abs(controller.transferProgressBar.doubleValue - 0.625) < 0.001)
    #expect(controller.statusLabel.stringValue.contains("(2/3)"))
    #expect(controller.transferFileLabel.stringValue == "second.mp4")

    // Clicking cancel disables button and cancels active operation task
    var cancelled = false
    let waitTask = Task {
      do { try await Task.sleep(for: .seconds(5)) } catch { cancelled = true }
    }
    controller.operationTask = waitTask
    controller.cancelCurrentOperation(nil)
    #expect(controller.transferCancelButton.isEnabled == false)
    await waitTask.value
    #expect(cancelled == true)

    // Hide resets bar & rejects stale updates from ended session
    controller.hideTransferProgress()
    controller.busy = false
    #expect(controller.transferProgressBar.isHidden == true)
    #expect(controller.transferCancelButton.isHidden == true)
    controller.updateTransferProgress(
      sessionID: session,
      kind: .move,
      itemIndex: 0,
      itemCount: 1,
      priorBytes: 0,
      itemBytes: 1_000_000,
      batchTotalBytes: 1_000_000,
      progress: FileTransferProgress(
        phase: .verifying, completedBytes: 500_000, totalBytes: 1_000_000,
        fractionCompleted: 0.75, phaseFraction: 0.5, currentFileName: "stale.mp4"))
    #expect(controller.transferFileLabel.stringValue.isEmpty)
  }
}
