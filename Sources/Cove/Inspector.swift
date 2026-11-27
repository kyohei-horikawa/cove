import AppKit
import CoveCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class InspectorModel: ObservableObject {
  @Published var entries: [FileEntry] = []
  @Published var entry: FileEntry?
  @Published var metadata: PhotoMetadata?
  @Published var selectionCount = 0
  @Published var loading = false
  @Published var error: String?
  @Published var preview: NSImage?
  @Published var previewLoading = false
  @Published var fixedOpenWithAppName: String?
  @Published var symlinkTarget: String?
  @Published var assignedTags: [TagItem] = []
  @Published var availableTagRows: [FlattenedTagRow] = []
  @Published var tagSelectionStates: [UUID: TagSelectionState] = [:]
  @Published var tagFullNames: [UUID: String] = [:]
  var onCopied: ((String) -> Void)?
  var onOpenTag: ((UUID) -> Void)?
  var onCreateTagAndAssign: (() -> Void)?
  private var previewRequest: ThumbnailRequest?
  private var task: Task<Void, Never>?
  private let service = MetadataService()
  var showsPhotoMetadata: Bool {
    guard selectionCount == 1, let entry, !entry.isDirectory, !entry.isSymbolicLink else { return false }
    return ThumbnailPipeline.supports(entry)
  }
  var totalFileBytes: Int64 {
    entries.reduce(Int64(0)) { $0 + ($1.isDirectory || $1.isSymbolicLink ? 0 : $1.size) }
  }
  var fileCount: Int { entries.filter { !$0.isDirectory && !$0.isSymbolicLink }.count }
  var folderCount: Int { entries.filter(\.isDirectory).count }
  var symlinkCount: Int { entries.filter(\.isSymbolicLink).count }
  var selectionBreakdown: String {
    var parts: [String] = []
    if fileCount > 0 { parts.append(L("%@ファイル", fileCount.formatted())) }
    if folderCount > 0 { parts.append(L("%@フォルダ", folderCount.formatted())) }
    if symlinkCount > 0 { parts.append(L("%@リンク", symlinkCount.formatted())) }
    return parts.joined(separator: " · ")
  }
  var commonParentPath: String? {
    guard let first = entries.first else { return nil }
    let parent = first.url.deletingLastPathComponent().path
    return entries.allSatisfy { $0.url.deletingLastPathComponent().path == parent } ? parent : nil
  }
  func refresh() {
    refreshTags()
    guard !entries.isEmpty,
          let ext = OpenWithPreferences.commonExtension(for: entries),
          let appPath = StateStore.shared.openWithPreferences.defaultApp(forExtension: ext) else {
      fixedOpenWithAppName = nil
      return
    }
    fixedOpenWithAppName = OpenWithHelper.appDisplayName(at: appPath)
  }
  private func refreshTags() {
    let store = TagStore.shared
    let allRows = store.flattenedRows(respectingExpansion: false)
    availableTagRows = allRows
    var fullNames: [UUID: String] = [:]
    for row in allRows { fullNames[row.tag.id] = store.fullPathName(of: row.tag.id) }
    tagFullNames = fullNames
    guard !entries.isEmpty else {
      assignedTags = []
      tagSelectionStates = [:]
      return
    }
    let paths = entries.map(\.url.path)
    var states: [UUID: TagSelectionState] = [:]
    for row in allRows {
      states[row.tag.id] = store.selectionState(for: row.tag.id, paths: paths)
    }
    tagSelectionStates = states
    var seen = Set<UUID>()
    var combined: [TagItem] = []
    for item in entries {
      for tag in store.tags(forPath: item.url.path) where seen.insert(tag.id).inserted {
        combined.append(tag)
      }
    }
    assignedTags = combined
  }
  func toggleTag(_ tagID: UUID) {
    let paths = entries.map(\.url.path)
    guard !paths.isEmpty else { return }
    _ = TagStore.shared.toggle(tagID: tagID, for: paths)
  }
  func removeTag(_ tagID: UUID) {
    let paths = entries.map(\.url.path)
    guard !paths.isEmpty else { return }
    _ = TagStore.shared.unassign(tagID: tagID, from: paths)
  }
  func removeAllTags() {
    let paths = entries.map(\.url.path)
    guard !paths.isEmpty else { return }
    _ = TagStore.shared.removeAllTags(from: paths)
  }
  @discardableResult func clear() -> Task<Void, Never>? {
    let previousTask = task
    task = nil
    previousTask?.cancel()
    ThumbnailPipeline.shared.cancel(previewRequest)
    previewRequest = nil
    entries = []
    entry = nil
    selectionCount = 0
    preview = nil
    previewLoading = false
    metadata = nil
    error = nil
    fixedOpenWithAppName = nil
    symlinkTarget = nil
    assignedTags = []
    tagSelectionStates = [:]
    loading = false
    return previousTask
  }
  func update(_ entries: [FileEntry]) {
    if !entries.isEmpty, entries == self.entries, entry != nil {
      refresh()
      return
    }
    clear()
    self.entries = entries
    selectionCount = entries.count
    entry = entries.first
    refresh()
    guard selectionCount == 1, let entry = entries.first else { return }
    if entry.isSymbolicLink {
      let path = entry.url.path
      task = Task { [weak self] in
        let target = await Task.detached(priority: .utility) {
          try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        }.value
        guard let self, !Task.isCancelled else { return }
        self.symlinkTarget = target
      }
      return
    }
    guard showsPhotoMetadata else { return }
    loading = true
    previewLoading = true
    previewRequest = ThumbnailPipeline.shared.request(entry, pixels: 512, urgent: true) { [weak self] image in
      self?.preview = image
      self?.previewLoading = false
      self?.previewRequest = nil
    }
    task = Task { [weak self] in
      guard let self else { return }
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
    model.onCopied?(value)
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
          VStack(alignment: .leading, spacing: 14) {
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
              if model.selectionCount > 1 {
                ZStack {
                  RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
                  Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
                }.frame(width: 48, height: 48)
              } else {
                Image(nsImage: MaterialIconTheme.shared.icon(for: entry, isLight: colorScheme == .light)).resizable()
                  .scaledToFit().frame(width: 48, height: 48)
              }
              VStack(alignment: .leading, spacing: 4) {
                Text(model.selectionCount > 1 ? L("%@項目を選択", String(model.selectionCount)) : entry.name)
                  .font(.system(size: 14, weight: .semibold))
                  .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if model.selectionCount > 1 {
                  if !model.selectionBreakdown.isEmpty {
                    Text(model.selectionBreakdown).font(.system(size: 11)).foregroundStyle(.secondary)
                  }
                } else {
                  Text(L(entry.kind)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
              }
            }.padding(.top, model.showsPhotoMetadata ? 0 : 16)
            Divider()
            if model.selectionCount > 1 {
              if model.fileCount > 0 {
                field(L("合計容量"), ByteCountFormatter.string(fromByteCount: model.totalFileBytes, countStyle: .file))
              }
              if let parent = model.commonParentPath {
                field(L("場所"), parent)
              }
              if let fixedApp = model.fixedOpenWithAppName {
                field(L("開くアプリ"), fixedApp)
              }
              tagSection()
            } else {
              if !entry.isDirectory && !entry.isSymbolicLink {
                field(L("容量"), ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
              }
              if let target = model.symlinkTarget {
                field(L("リンク先"), target)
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
              tagSection()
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
  @ViewBuilder
  private func tagSection() -> some View {
    let allRows = model.availableTagRows
    Divider()
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(L("タグ")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        Spacer()
        Menu {
          ForEach(allRows, id: \.tag.id) { row in
            let state = model.tagSelectionStates[row.tag.id] ?? .none
            Button {
              model.toggleTag(row.tag.id)
            } label: {
              let prefix = state == .all ? "✓ " : state == .mixed ? "− " : ""
              let indent = String(repeating: "   ", count: row.depth)
              Label {
                Text(indent + prefix + row.tag.name)
              } icon: {
                Image(nsImage: row.tag.color.dotImage(diameter: 8))
              }
            }
          }
          if !allRows.isEmpty { Divider() }
          Button(L("新しいタグを作成して付与…")) {
            model.onCreateTagAndAssign?()
          }
          if !model.assignedTags.isEmpty {
            Divider()
            Button(L("すべてのタグを外す")) {
              model.removeAllTags()
            }
          }
        } label: {
          Label(L("タグを追加"), systemImage: "plus")
            .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
      }
      if model.assignedTags.isEmpty {
        Text(L("タグなし")).font(.system(size: 11)).foregroundStyle(.tertiary)
      } else {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(model.assignedTags) { tag in
            let partial = model.selectionCount > 1 && model.tagSelectionStates[tag.id] == .mixed
            HStack(spacing: 6) {
              Button {
                model.onOpenTag?(tag.id)
              } label: {
                HStack(spacing: 5) {
                  Circle().fill(tag.color.swiftUIColor).frame(width: 8, height: 8)
                  Text(model.tagFullNames[tag.id] ?? tag.name)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                  if partial {
                    Text("·")
                      .font(.system(size: 11, weight: .bold))
                      .foregroundStyle(.secondary)
                  }
                }
              }
              .buttonStyle(.plain)
              Spacer(minLength: 4)
              Button {
                model.removeTag(tag.id)
              } label: {
                Image(systemName: "xmark")
                  .font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
              .help(L("タグを外す"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
              RoundedRectangle(cornerRadius: 6)
                .fill(tag.color.swiftUIColor.opacity(partial ? 0.08 : 0.14))
            )
          }
        }
      }
    }
  }
  private func field(_ title: String, _ value: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        .frame(width: 86, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      Text(value).font(.system(size: 12)).textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }.contextMenu { Button(L("コピー")) { copy(value) } }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
