import AppKit
import CoveCore
import SwiftUI

struct CardIngestPreferences: Codable, Equatable {
  var ssdRoot = "/Volumes/SSD/Photos"
  var hddRoot = "/Volumes/HDD"
  var ssdOnly = false
}

@MainActor final class CardIngestModel: ObservableObject {
  @Published var dcimPath = ""
  @Published var ssdPath: String
  @Published var hddPath: String
  @Published var ssdOnly: Bool
  @Published var eventName = ""
  @Published var mode = CardIngestMode.ingest
  @Published var candidates: [URL] = []
  @Published var progress = CardIngestProgress()
  @Published var running = false
  @Published var cancelling = false
  @Published var result: CardIngestResult?
  @Published var error: String?
  var task: Task<Void, Never>?
  private let service: CardIngestService
  private let persist: (CardIngestPreferences) -> Void
  var onRunningChanged: ((Bool) -> Void)?
  var onComplete: ((CardIngestResult) -> Void)?

  init(preferences: CardIngestPreferences = .init(), service: CardIngestService = .init(),
       persist: @escaping (CardIngestPreferences) -> Void = { preferences in
         StateStore.shared.state.cardIngest = preferences
         StateStore.shared.save()
       }) {
    ssdPath = preferences.ssdRoot; hddPath = preferences.hddRoot; ssdOnly = preferences.ssdOnly
    self.service = service; self.persist = persist
  }

  var canStart: Bool {
    !running && result == nil && CardIngestService.validEventName(eventName)
      && (mode == .hddFoldersOnly ? !hddPath.isEmpty
          : !dcimPath.isEmpty && !ssdPath.isEmpty && (ssdOnly || !hddPath.isEmpty))
  }
  var preferences: CardIngestPreferences {
    CardIngestPreferences(ssdRoot: ssdPath, hddRoot: hddPath, ssdOnly: ssdOnly)
  }
  var destinationPreview: String {
    let base = mode == .hddFoldersOnly ? hddPath + "/data" : ssdPath
    return base + "/" + (eventName.isEmpty ? L("イベント名") : eventName)
  }

  func discover() async {
    let found = await Task.detached(priority: .utility) { CardIngestService.discoverDCIM() }.value
    guard !Task.isCancelled else { return }
    candidates = found
    if dcimPath.isEmpty { dcimPath = found.first?.path ?? "" }
  }

  func start() {
    guard canStart else { return }
    persist(preferences)
    error = nil; result = nil; progress = .init(); running = true; cancelling = false
    onRunningChanged?(true)
    let request = CardIngestRequest(
      dcim: URL(fileURLWithPath: dcimPath), ssdRoot: URL(fileURLWithPath: ssdPath),
      hddRoot: URL(fileURLWithPath: hddPath), eventName: eventName, ssdOnly: ssdOnly, mode: mode)
    task = Task { [weak self, service] in
      guard let self else { return }
      defer { running = false; cancelling = false; onRunningChanged?(false) }
      do {
        let completed = try await service.run(request) { [weak self] value in
          await self?.updateProgress(value)
        }
        result = completed
        onComplete?(completed)
      } catch is CancellationError {
        error = L("取り込みを中止しました。再実行すると検証済みの写真をスキップして続行します。")
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
  private func updateProgress(_ value: CardIngestProgress) { progress = value }
  func cancel() { cancelling = true; task?.cancel() }
}

struct CardIngestView: View {
  @ObservedObject var model: CardIngestModel
  var chooseFolder: (ReferenceWritableKeyPath<CardIngestModel, String>) -> Void
  var dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(L("カード取り込み"), systemImage: "sdcard")
        .font(.title2.weight(.semibold))
      VStack(alignment: .leading, spacing: 12) {
        Picker(L("操作"), selection: $model.mode) {
          Text(L("SSDへ取り込み")).tag(CardIngestMode.ingest)
          Text(L("HDDフォルダのみ作成")).tag(CardIngestMode.hddFoldersOnly)
        }.pickerStyle(.segmented)
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
          if model.mode == .ingest {
            pathRow(L("カードのDCIM"), path: $model.dcimPath, keyPath: \.dcimPath)
            GridRow {
              Color.clear.frame(width: 1, height: 1)
              HStack {
                if !model.candidates.isEmpty {
                  Menu(L("検出したカードを選択")) {
                    ForEach(model.candidates, id: \.path) { url in
                      Button(url.path) { model.dcimPath = url.path }
                    }
                  }.fixedSize()
                }
                Spacer()
                Button(L("再検出")) { Task { await model.discover() } }
              }
            }
            pathRow(L("SSD保存先"), path: $model.ssdPath, keyPath: \.ssdPath)
          }
          if model.mode == .hddFoldersOnly || !model.ssdOnly {
            pathRow(L("HDDルート"), path: $model.hddPath, keyPath: \.hddPath)
          }
          GridRow {
            Text(L("イベント名"))
            TextField("261113 fromis_9 Tokyo", text: $model.eventName)
              .textFieldStyle(.roundedBorder).accessibilityLabel(L("イベント名"))
          }
        }
        if model.mode == .ingest {
          Toggle(L("SSDのみ（HDDフォルダを作成しない）"), isOn: $model.ssdOnly)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(model.destinationPreview).lineLimit(2).textSelection(.enabled)
          if model.mode == .hddFoldersOnly || !model.ssdOnly {
            Text(L("HDD: data / developped / developp-logo にイベントフォルダを作成"))
          }
          if model.mode == .ingest {
            Text(L("ARWのみコピーし、全バイトを照合します。カードの写真は保持されます。"))
          }
        }.font(.caption).foregroundStyle(.secondary)
      }.disabled(model.running || model.result != nil)
      Divider()
      if model.running {
        if model.progress.total == 0 {
          ProgressView().controlSize(.small)
          Text(L("フォルダと写真を確認しています…")).font(.caption)
        } else {
          ProgressView(value: Double(model.progress.copied + model.progress.skipped), total: Double(model.progress.total))
          Text(L("コピー %@枚・スキップ %@枚 / 全 %@枚", String(model.progress.copied),
                 String(model.progress.skipped), String(model.progress.total))).font(.callout.monospacedDigit())
          Text(model.progress.currentFile ?? " ").font(.caption).lineLimit(1).truncationMode(.middle)
        }
      }
      if let result = model.result {
        Label(model.mode == .hddFoldersOnly ? L("HDDの3フォルダを作成しました")
              : L("完了：コピー %@枚・スキップ %@枚", String(result.copied), String(result.skipped)),
              systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      }
      if let error = model.error {
        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
      }
      HStack {
        Spacer()
        if model.running {
          Button(model.cancelling ? L("中止しています…") : L("中止")) { model.cancel() }
            .disabled(model.cancelling).keyboardShortcut(.cancelAction)
        } else {
          Button(model.result == nil ? L("キャンセル") : L("閉じる"), action: dismiss)
            .keyboardShortcut(.cancelAction)
          if model.result == nil {
            Button(model.mode == .hddFoldersOnly ? L("HDDフォルダを作成") : L("取り込む")) { model.start() }
              .keyboardShortcut(.defaultAction).disabled(!model.canStart)
          }
        }
      }
    }
    .padding(24).frame(width: 600)
    .background(Color(nsColor: .windowBackgroundColor))
    .task { await model.discover() }
  }

  private func pathRow(_ title: String, path: Binding<String>,
                       keyPath: ReferenceWritableKeyPath<CardIngestModel, String>) -> some View {
    GridRow {
      Text(title)
      HStack {
        TextField(title, text: path).textFieldStyle(.roundedBorder).accessibilityLabel(title)
        Button(L("選択…")) { chooseFolder(keyPath) }
      }
    }
  }
}

@MainActor final class CardIngestSheetController: NSWindowController {
  let model: CardIngestModel
  init(model: CardIngestModel) {
    self.model = model
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 648, height: 450),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.title = L("カード取り込み")
    super.init(window: window)
    window.contentViewController = NSHostingController(rootView: CardIngestView(model: model,
      chooseFolder: { [weak self] keyPath in self?.chooseFolder(keyPath) },
      dismiss: { [weak self] in self?.dismiss() }))
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  func dismiss() {
    guard !model.running, let window else { return }
    window.sheetParent?.endSheet(window)
  }
  private func chooseFolder(_ keyPath: ReferenceWritableKeyPath<CardIngestModel, String>) {
    guard let window, !model.running else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK, let url = panel.url else { return }
      self?.model[keyPath: keyPath] = url.path
    }
  }
}

extension BrowserWindowController {
  @objc func showCardIngest(_ sender: Any?) {
    guard !busy, let window, window.attachedSheet == nil else { return }
    let model = CardIngestModel(preferences: StateStore.shared.state.cardIngest ?? .init())
    model.onRunningChanged = { [weak self] running in
      guard let self else { return }
      busy = running
      status(running ? L("カード取り込み") : statusLabel.stringValue)
      updateToolbar()
    }
    model.onComplete = { [weak self] result in
      guard let self else { return }
      if let destination = result.destination { activePane.navigate(destination) }
      status(result.destination == nil ? L("HDDの3フォルダを作成しました")
             : L("完了：コピー %@枚・スキップ %@枚", String(result.copied), String(result.skipped)))
    }
    let controller = CardIngestSheetController(model: model)
    cardIngestController = controller
    if let sheet = controller.window {
      window.beginSheet(sheet) { [weak self] _ in self?.cardIngestController = nil }
    }
  }
}
