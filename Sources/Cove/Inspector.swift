import AppKit
import CoveCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class InspectorModel: ObservableObject {
  @Published var entry: FileEntry?
  @Published var metadata: PhotoMetadata?
  @Published var selectionCount = 0
  @Published var loading = false
  @Published var error: String?
  @Published var preview: NSImage?
  @Published var previewLoading = false
  @Published var fixedOpenWithAppName: String?
  private var previewRequest: ThumbnailRequest?
  private var task: Task<Void, Never>?
  private let service = MetadataService()
  var showsPhotoMetadata: Bool {
    guard selectionCount == 1, let entry, !entry.isDirectory, !entry.isSymbolicLink else { return false }
    return ThumbnailPipeline.supports(entry)
  }
  func refresh() {
    guard selectionCount == 1, let entry, !entry.isDirectory,
          let appPath = StateStore.shared.openWithPreferences.defaultApp(forExtension: entry.fileExtension) else {
      fixedOpenWithAppName = nil
      return
    }
    fixedOpenWithAppName = OpenWithHelper.appDisplayName(at: appPath)
  }
  func update(_ entries: [FileEntry]) {
    task?.cancel()
    ThumbnailPipeline.shared.cancel(previewRequest)
    previewRequest = nil
    preview = nil
    previewLoading = false
    metadata = nil
    error = nil
    selectionCount = entries.count
    entry = entries.first
    refresh()
    guard let entry = entries.first, showsPhotoMetadata
    else {
      loading = false
      return
    }
    loading = true
    previewLoading = true
    previewRequest = ThumbnailPipeline.shared.request(entry, pixels: 512, urgent: true) { [weak self] image in
      self?.preview = image
      self?.previewLoading = false
      self?.previewRequest = nil
    }
    task = Task {
      do {
        let result = try await service.metadata(at: entry.url)
        guard !Task.isCancelled else { return }
        metadata = result
        loading = false
      } catch {
        guard !Task.isCancelled else { return }
        self.error = errorText(error)
        loading = false
      }
    }
  }
}
struct InspectorView: View {
  @ObservedObject var model: InspectorModel
  @Environment(\.colorScheme) private var colorScheme
  private func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(L("情報")).font(.headline)
        Spacer()
        Image(systemName: "info.circle").foregroundStyle(.secondary)
      }.padding(16)
      Divider()
      if let entry = model.entry {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            if model.showsPhotoMetadata {
              ZStack {
                Color(nsColor: .controlBackgroundColor)
                if let preview = model.preview {
                  Image(nsImage: preview).resizable().scaledToFit().padding(4)
                } else {
                  VStack(spacing: 8) {
                    Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text(model.previewLoading ? L("プレビューを読み込み中") : L("プレビューなし"))
                      .font(.system(size: 11)).foregroundStyle(.secondary)
                  }
                }
              }.frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 6)).padding(.top, 16)
            }
            HStack(alignment: .center, spacing: 12) {
              Image(nsImage: MaterialIconTheme.shared.icon(for: entry, isLight: colorScheme == .light)).resizable()
                .scaledToFit().frame(width: 48, height: 48)
              VStack(alignment: .leading, spacing: 4) {
                Text(model.selectionCount > 1 ? L("%@項目を選択", String(model.selectionCount)) : entry.name)
                  .font(.system(size: 14, weight: .semibold))
                  .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if model.selectionCount == 1 {
                  Text(L(entry.kind)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
              }
            }.padding(.top, model.showsPhotoMetadata ? 0 : 16)
            Divider()
            if !entry.isDirectory {
              field(L("容量"), ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
            }
            if let modified = entry.modified {
              field(L("更新日時"), modified.formatted(date: .numeric, time: .shortened))
            }
            if let created = entry.created {
              field(L("作成日時"), created.formatted(date: .numeric, time: .shortened))
            }
            field(L("場所"), entry.url.deletingLastPathComponent().path)
            if let fixedApp = model.fixedOpenWithAppName {
              field(L("開くアプリ"), fixedApp)
            }
            if model.showsPhotoMetadata {
              Divider()
              Text(L("撮影情報")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
              if model.loading { ProgressView().controlSize(.small) }
              if let error = model.error { Text(error).foregroundStyle(.red) }
              ForEach(model.metadata?.fields ?? []) { field(L($0.label), L($0.value)) }
              if let m = model.metadata, m.captureDate != nil {
                Menu(L("撮影日時をコピー")) {
                  Button("YYMMDD") { if let s = m.formattedCaptureDate("yyMMdd") { copy(s) } }
                  Button("YYYY-MM-DD") {
                    if let s = m.formattedCaptureDate("yyyy-MM-dd") { copy(s) }
                  }
                  Button("YYYY/MM/DD HH:mm:ss") {
                    if let s = m.formattedCaptureDate("yyyy/MM/dd HH:mm:ss") { copy(s) }
                  }
                }
              }
            }
          }.padding(.horizontal, 16).padding(.bottom, 24).frame(
            maxWidth: .infinity, alignment: .leading)
        }
      } else {
        Spacer()
        VStack(spacing: 12) {
          Image(systemName: "doc.text.magnifyingglass").font(.system(size: 32)).foregroundStyle(
            .tertiary)
          Text(L("項目を選択")).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
        Spacer()
      }
    }.frame(minWidth: 220, idealWidth: 260, maxWidth: .infinity, maxHeight: .infinity).background(
      Color(nsColor: .windowBackgroundColor))
  }
  private func field(_ title: String, _ value: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        .frame(width: 64, alignment: .leading)
      Text(value).font(.system(size: 12)).textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }.contextMenu { Button(L("コピー")) { copy(value) } }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
