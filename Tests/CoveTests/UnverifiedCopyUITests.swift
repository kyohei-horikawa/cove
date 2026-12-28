import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test @MainActor func copyVerificationPreferenceDefaultsOnAndSurvivesStateRoundTrip() throws {
  let legacy = Data(
    #"{"panes":[],"dualPane":true,"favorites":[],"recent":[],"inspectorVisible":true}"#.utf8)
  let decodedLegacy = try JSONDecoder().decode(SavedState.self, from: legacy)
  #expect(decodedLegacy.verifyCopies == nil)
  #expect(decodedLegacy.verifiesCopies)

  var state = SavedState()
  #expect(state.verifiesCopies)
  state.verifyCopies = false
  let roundTripped = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
  #expect(roundTripped.verifyCopies == false)
  #expect(!roundTripped.verifiesCopies)

  #expect(LocalizedText.text("照合なしでコピー中", language: "ja") == "照合なしでコピー中")
  #expect(LocalizedText.text("照合なしでコピー中", language: "en") == "Copying without verification")
  #expect(LocalizedText.text("コピーを照合", language: "en") == "Verify Copies")
  #expect(
    LocalizedText.text("照合なしでコピーしました。移動元は残しています。", language: "en")
      == "Copied without verification. The source was kept.")
}

@Test @MainActor func unverifiedCopyStatusReachesFullProgressWithoutVerifyingPhase() throws {
  let originalVerify = StateStore.shared.state.verifyCopies
  let originalLanguage = StateStore.shared.state.language
  defer {
    StateStore.shared.state.verifyCopies = originalVerify
    StateStore.shared.state.language = originalLanguage
  }
  StateStore.shared.state.language = "ja"

  let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
    "cove-unverified-ui-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tmp) }
  let controller = BrowserWindowController(
    initial: tmp,
    operations: FileOperations(journalURL: tmp.appendingPathComponent("ops.jsonl")))
  controller.restoringWorkspace = true
  defer { controller.window?.close() }

  StateStore.shared.state.verifyCopies = nil
  let item = NSMenuItem(
    title: "copy-verify",
    action: #selector(BrowserWindowController.toggleCopyVerification(_:)),
    keyEquivalent: "")
  _ = controller.validateMenuItem(item)
  #expect(item.state == .on)

  controller.toggleCopyVerification(nil)
  #expect(StateStore.shared.state.verifyCopies == false)
  #expect(controller.statusLabel.stringValue == "照合なしのコピーに切り替えました。移動元は削除しません。")
  _ = controller.validateMenuItem(item)
  #expect(item.state == .off)

  controller.busy = true
  let session = controller.beginTransferProgress(
    kind: .unverifiedCopy, itemCount: 1, firstFileName: "archive.bin")
  #expect(controller.statusLabel.stringValue.contains("照合なしでコピー中"))

  controller.updateTransferProgress(
    sessionID: session,
    kind: .unverifiedCopy,
    itemIndex: 0,
    itemCount: 1,
    priorBytes: 0,
    itemBytes: 1_000,
    batchTotalBytes: 1_000,
    progress: FileTransferProgress(
      phase: .copying,
      completedBytes: 1_000,
      totalBytes: 1_000,
      fractionCompleted: 1,
      phaseFraction: 1,
      currentFileName: "archive.bin"))
  #expect(controller.statusLabel.stringValue.contains("照合なしでコピー中"))
  #expect(controller.statusLabel.stringValue.contains("100%"))
  #expect(!controller.statusLabel.stringValue.contains("検証中"))
  #expect(abs(controller.transferProgressBar.doubleValue - 1) < 0.001)

  controller.updateTransferProgress(
    sessionID: session,
    kind: .copy,
    itemIndex: 0,
    itemCount: 1,
    priorBytes: 0,
    itemBytes: 1_000,
    batchTotalBytes: 1_000,
    progress: FileTransferProgress(
      phase: .verifying,
      completedBytes: 1_000,
      totalBytes: 1_000,
      fractionCompleted: 1,
      phaseFraction: 1,
      currentFileName: "archive.bin"))
  #expect(controller.statusLabel.stringValue.contains("検証中"))
}
