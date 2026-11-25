import AppKit
import CoveCore
import SwiftUI

@MainActor final class InspectorModel: ObservableObject {
  @Published var entry: FileEntry?
  @Published var metadata: PhotoMetadata?
  @Published var selectionCount = 0
  @Published var loading = false
  @Published var error: String?
  private var task: Task<Void, Never>?
  private let service = MetadataService()
  func update(_ entries: [FileEntry]) {
    task?.cancel()
    metadata = nil
    error = nil
    selectionCount = entries.count
    entry = entries.first
    guard let entry = entries.first, entries.count == 1, !entry.isDirectory, !entry.isSymbolicLink
    else {
      loading = false
      return
    }
    loading = true
    task = Task {
      do {
        let result = try await service.metadata(at: entry.url)
        guard !Task.isCancelled else { return }
        metadata = result
        loading = false
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
        loading = false
      }
    }
  }
}
struct InspectorView: View {
  @ObservedObject var model: InspectorModel
  private func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("情報").font(.headline)
        Spacer()
        Image(systemName: "info.circle").foregroundStyle(.secondary)
      }.padding(16)
      Divider()
      if let entry = model.entry {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            HStack {
              Spacer()
              Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path)).resizable()
                .scaledToFit().frame(width: 76, height: 76)
              Spacer()
            }.padding(.top, 20)
            Text(model.selectionCount > 1 ? "\(model.selectionCount)項目を選択" : entry.name).font(
              .system(size: 15, weight: .semibold)
            ).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            field("種類", entry.kind)
            if !entry.isDirectory {
              field("容量", ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
            }
            if let modified = entry.modified {
              field("更新日時", modified.formatted(date: .numeric, time: .shortened))
            }
            if let created = entry.created {
              field("作成日時", created.formatted(date: .numeric, time: .shortened))
            }
            field("場所", entry.url.deletingLastPathComponent().path)
            if model.selectionCount == 1 {
              Divider()
              Text("写真メタデータ").font(.subheadline).foregroundStyle(.secondary)
              if model.loading { ProgressView().controlSize(.small) }
              if let error = model.error { Text(error).foregroundStyle(.red) }
              ForEach(model.metadata?.fields ?? []) { field($0.label, $0.value) }
              if let m = model.metadata, m.captureDate != nil {
                Menu("撮影日時をコピー") {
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
          Text("項目を選択").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
        Spacer()
      }
    }.frame(minWidth: 220, idealWidth: 260, maxWidth: .infinity, maxHeight: .infinity).background(
      Color(nsColor: .controlBackgroundColor))
  }
  private func field(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
      Text(value).font(.system(size: 12)).textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true)
    }.contextMenu { Button("コピー") { copy(value) } }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
