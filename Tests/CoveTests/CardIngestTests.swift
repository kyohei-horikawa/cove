import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test func cardIngestPreferencesRoundTripAndOldStateRemainCompatible() throws {
  var state = SavedState()
  state.cardIngest = .init(ssdRoot: "/Volumes/Travel/Photos", hddRoot: "/Volumes/Archive", ssdOnly: true)
  let restored = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
  #expect(restored.cardIngest == state.cardIngest)
  let legacy = try JSONDecoder().decode(SavedState.self, from: Data(#"{"panes":[],"dualPane":true,"favorites":[],"recent":[],"inspectorVisible":true}"#.utf8))
  #expect(legacy.cardIngest == nil)
}

@Test @MainActor func cardIngestFormValidatesModesAndRestoresSavedPaths() {
  let preferences = CardIngestPreferences(ssdRoot: "/Volumes/Travel/Photos", hddRoot: "/Volumes/Archive", ssdOnly: true)
  let model = CardIngestModel(preferences: preferences, persist: { _ in })
  #expect(model.preferences == preferences)
  #expect(!model.canStart)
  model.eventName = "261113 Event Tokyo"
  #expect(!model.canStart)
  model.dcimPath = "/Volumes/Card/DCIM"
  #expect(model.canStart)
  #expect(model.destinationPreview == "/Volumes/Travel/Photos/261113 Event Tokyo")
  model.eventName = "../escape"
  #expect(!model.canStart)
  model.eventName = "Event"
  model.mode = .hddFoldersOnly
  model.dcimPath = ""; model.ssdPath = ""
  #expect(model.canStart)
  #expect(model.destinationPreview == "/Volumes/Archive/data/Event")
  model.hddPath = ""
  #expect(!model.canStart)
}

@Test @MainActor func cardIngestModelRunsShowsResultAndPersistsPreferences() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("cove-ingest-ui-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  let dcim = root.appendingPathComponent("card/DCIM/100MSDCF")
  try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
  try Data([1, 2, 3]).write(to: dcim.appendingPathComponent("A.ARW"))
  var saved: CardIngestPreferences?
  var states: [Bool] = []
  var opened: URL?
  let model = CardIngestModel(service: .init(mountValidator: { _ in }), persist: { saved = $0 })
  model.dcimPath = dcim.deletingLastPathComponent().path
  model.ssdPath = root.appendingPathComponent("ssd/Photos").path
  model.ssdOnly = true; model.eventName = "Event"
  model.onRunningChanged = { states.append($0) }
  model.onComplete = { opened = $0.destination }
  model.start()
  #expect(model.running)
  #expect(!model.canStart)
  await model.task?.value
  #expect(!model.running && model.error == nil)
  #expect(model.result?.copied == 1 && model.result?.skipped == 0)
  #expect(model.progress == CardIngestProgress(copied: 1, skipped: 0, total: 1))
  #expect(opened?.path == model.ssdPath + "/Event")
  #expect(states == [true, false])
  #expect(saved == model.preferences)
}

@Test @MainActor func cardIngestModelMountErrorCanBeRetriedAndHDDModeDoesNotOpenSSD() async throws {
  let model = CardIngestModel(service: .init(mountValidator: { path in
    throw CardIngestError.unmounted(path.path)
  }), persist: { _ in })
  model.mode = .hddFoldersOnly; model.eventName = "Event"; model.hddPath = "/Volumes/Archive"
  var completionCalled = false
  model.onComplete = { _ in completionCalled = true }
  model.start()
  await model.task?.value
  #expect(model.error != nil && model.result == nil && !model.running)
  #expect(model.canStart && !completionCalled)
}

extension SharedStoreTests {
  @Test @MainActor func cardIngestSheetAndToolbarExposeActionWithoutWritingPhotos() throws {
    _ = NSApplication.shared
    let store = StateStore.shared
    let old = store.state
    defer { store.state = old }
    store.state = SavedState()
    let controller = BrowserWindowController(initial: FileManager.default.temporaryDirectory)
    controller.restoringWorkspace = true
    defer {
      controller.panes.forEach { $0.teardown() }
      controller.window?.close()
    }
    let toolbar = try #require(controller.window?.toolbar)
    #expect(controller.toolbarDefaultItemIdentifiers(toolbar).contains(.init("ingest")))
    let item = try #require(controller.toolbar(toolbar, itemForItemIdentifier: .init("ingest"), willBeInsertedIntoToolbar: false))
    #expect(item.action == #selector(BrowserWindowController.showCardIngest(_:)))
    controller.busy = true
    #expect(!controller.validateToolbarItem(item))
    controller.busy = false
    let sheet = CardIngestSheetController(model: CardIngestModel(persist: { _ in }))
    let content = try #require(sheet.window?.contentView)
    #expect(content.fittingSize.width >= 600)
    #expect(!sheet.model.running && !sheet.model.canStart)
  }
}


extension SharedStoreTests {
  @Test @MainActor func cardIngestSheetRendersInBothLanguagesAndModes() throws {
    _ = NSApplication.shared
    let previous = StateStore.shared.state.language
    defer { StateStore.shared.state.language = previous }
    for language in ["ja", "en"] {
      StateStore.shared.state.language = language
      for mode in CardIngestMode.allCases {
        let model = CardIngestModel(persist: { _ in })
        model.mode = mode
        model.eventName = "261113 Event Tokyo"
        let controller = CardIngestSheetController(model: model)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: language == "ja" ? .aqua : .darkAqua)
        let content = try #require(window.contentView)
        let size = content.fittingSize
        window.setContentSize(size)
        content.layoutSubtreeIfNeeded()
        #expect(size.width >= 600 && size.height >= 250 && size.height < 700)
        if let directory = ProcessInfo.processInfo.environment["COVE_INGEST_SNAPSHOT_DIR"] {
          let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
          content.cacheDisplay(in: content.bounds, to: bitmap)
          let data = try #require(bitmap.representation(using: .png, properties: [:]))
          let folder = URL(fileURLWithPath: directory)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          try data.write(to: folder.appendingPathComponent("ingest-\(language)-\(mode.rawValue).png"))
        }
      }
    }
  }
}

@Test @MainActor func cardIngestModelCancellationAllowsRetryAndHDDFoldersCompleteWithoutSSDDestination() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-ingest-modes-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  let model = CardIngestModel(service: .init(mountValidator: { _ in }), persist: { _ in })
  model.mode = .hddFoldersOnly; model.hddPath = root.appendingPathComponent("hdd").path
  model.eventName = "Event"
  model.start(); model.cancel()
  await model.task?.value
  #expect(model.error != nil && model.result == nil && !model.running && !model.cancelling)
  #expect(model.canStart)
  var completed = false
  model.onComplete = { result in
    #expect(result.destination == nil && result.folders.count == 3)
    completed = true
  }
  model.start()
  await model.task?.value
  #expect(completed && model.error == nil && model.result?.copied == 0)
}
