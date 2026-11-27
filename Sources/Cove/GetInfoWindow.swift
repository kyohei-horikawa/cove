import AppKit
import CoveCore
import SwiftUI

@MainActor final class GetInfoModel: ObservableObject {
  enum Content {
    case idle
    case loading(URL)
    case single(ItemInfoSnapshot)
    case multiple(entries: [FileEntry], volume: VolumeInfo?)
    case failed(URL, String)
  }

  @Published var content: Content = .idle
  @Published var metadata: PhotoMetadata?
  @Published var metadataLoading = false
  @Published var folderStats: FolderStatistics?
  @Published var folderStatsLoading = false
  @Published var folderStatsError: String?
  @Published var assignedTags: [TagItem] = []

  var onCopied: ((String) -> Void)?
  var onTitleChanged: ((String) -> Void)?

  private var targetURLs: [URL] = []
  private var targetEntries: [FileEntry] = []
  private var loadTask: Task<Void, Never>?
  private var metadataTask: Task<Void, Never>?
  private var statsTask: Task<Void, Never>?
  private let directoryService = DirectoryService()
  private let metadataService = MetadataService()

  func load(urls: [URL], entries: [FileEntry] = []) {
    cancel()
    targetURLs = urls
    targetEntries = entries
    guard let first = urls.first else {
      content = .idle
      onTitleChanged?(L("情報"))
      return
    }
    if urls.count > 1 && !entries.isEmpty {
      let multiEntries = entries
      let title = L("%@項目の情報", String(multiEntries.count))
      onTitleChanged?(title)
      refreshTags(for: multiEntries.map(\.url.path))
      content = .multiple(entries: multiEntries, volume: nil)
      let probe = first
      loadTask = Task { [weak self] in
        guard let self else { return }
        let vol = try? await directoryService.volumeInfo(at: probe)
        guard !Task.isCancelled else { return }
        self.content = .multiple(entries: multiEntries, volume: vol)
      }
      if multiEntries.contains(where: \.isDirectory) {
        loadMultiSelectionStats(for: multiEntries)
      }
      return
    }

    let fallbackTitle = first.lastPathComponent.isEmpty ? "/" : first.lastPathComponent
    onTitleChanged?(L("%@ の情報", fallbackTitle))
    content = .loading(first)
    refreshTags(for: [first.standardizedFileURL.path])
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        let snapshot = try await directoryService.itemInfo(at: first)
        guard !Task.isCancelled else { return }
        self.content = .single(snapshot)
        self.onTitleChanged?(L("%@ の情報", snapshot.name))
        self.refreshTags(for: [snapshot.url.path])
        if case .file = snapshot.kind, let entry = snapshot.entry, ThumbnailPipeline.supports(entry) {
          self.loadMetadata(for: entry.url)
        } else if case .folder = snapshot.kind {
          self.loadFolderStats(for: snapshot.url)
        }
      } catch {
        guard !Task.isCancelled else { return }
        self.content = .failed(first, errorText(error))
      }
    }
  }

  func loadVolume(at url: URL) {
    cancel()
    targetURLs = [url]
    targetEntries = []
    let fallback = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
    onTitleChanged?(L("%@ の情報", fallback))
    content = .loading(url)
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        let vol = try await directoryService.volumeInfo(at: url)
        guard !Task.isCancelled else { return }
        let snapshot = ItemInfoSnapshot(
          url: vol.mountURL,
          name: vol.name,
          kind: .volume,
          entry: nil,
          symlinkTarget: nil,
          volume: vol)
        self.targetURLs = [vol.mountURL]
        self.content = .single(snapshot)
        self.onTitleChanged?(L("%@ の情報", vol.name))
        self.refreshTags(for: [vol.mountURL.path])
      } catch {
        guard !Task.isCancelled else { return }
        self.content = .failed(url, errorText(error))
      }
    }
  }

  func reload() {
    guard !targetURLs.isEmpty else { return }
    if case .single(let snapshot) = content, snapshot.isVolumeRoot {
      loadVolume(at: snapshot.url)
    } else {
      load(urls: targetURLs, entries: targetEntries)
    }
  }

  func releaseReads(matching contains: (URL) -> Bool) -> Task<Void, Never>? {
    guard targetURLs.contains(where: contains) else { return nil }
    let reads = [loadTask, metadataTask, statsTask]
    cancel()
    return Task { for task in reads { await task?.value } }
  }

  func cancel() {
    loadTask?.cancel()
    loadTask = nil
    metadataTask?.cancel()
    metadataTask = nil
    statsTask?.cancel()
    statsTask = nil
    metadata = nil
    metadataLoading = false
    folderStats = nil
    folderStatsLoading = false
    folderStatsError = nil
  }

  private func loadMetadata(for url: URL) {
    metadataTask?.cancel()
    metadataLoading = true
    metadataTask = Task { [weak self] in
      guard let self else { return }
      let result = try? await metadataService.metadata(at: url)
      guard !Task.isCancelled else { return }
      self.metadata = result
      self.metadataLoading = false
    }
  }

  private func loadFolderStats(for url: URL) {
    statsTask?.cancel()
    folderStats = nil
    folderStatsError = nil
    folderStatsLoading = true
    statsTask = Task { [weak self] in
      guard let self else { return }
      do {
        let stats = try await directoryService.statistics(at: url)
        guard !Task.isCancelled else { return }
        self.folderStats = stats
        self.folderStatsLoading = false
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        self.folderStatsError = errorText(error)
        self.folderStatsLoading = false
      }
    }
  }

  static func deduplicatedEntriesForStats(_ entries: [FileEntry]) -> [FileEntry] {
    let folderPaths = Set(
      entries.filter { $0.isDirectory && !$0.isSymbolicLink }.map { $0.url.standardizedFileURL.path })
    guard !folderPaths.isEmpty else { return entries }
    return entries.filter { entry in
      let path = entry.url.standardizedFileURL.path
      var parent = entry.url.standardizedFileURL.deletingLastPathComponent()
      while true {
        let parentPath = parent.path
        if parentPath == path { break }
        if folderPaths.contains(parentPath) { return false }
        let next = parent.deletingLastPathComponent()
        if next.path == parentPath { break }
        parent = next
      }
      return true
    }
  }

  private func loadMultiSelectionStats(for entries: [FileEntry]) {
    statsTask?.cancel()
    folderStats = nil
    folderStatsError = nil
    folderStatsLoading = true
    let effectiveEntries = Self.deduplicatedEntriesForStats(entries)
    statsTask = Task { [weak self] in
      guard let self else { return }
      var combined = FolderStatistics()
      for entry in effectiveEntries {
        if Task.isCancelled { return }
        if entry.isSymbolicLink {
          combined.symbolicLinks += 1
        } else if entry.isDirectory {
          combined.folders += 1
          do {
            let sub = try await directoryService.statistics(at: entry.url)
            if Task.isCancelled { return }
            combined.files += sub.files
            combined.folders += sub.folders
            combined.symbolicLinks += sub.symbolicLinks
            combined.bytes += sub.bytes
            combined.inaccessible.append(contentsOf: sub.inaccessible)
            for (ext, count) in sub.countsByExtension {
              combined.countsByExtension[ext, default: 0] += count
            }
            for (ext, size) in sub.bytesByExtension {
              combined.bytesByExtension[ext, default: 0] += size
            }
          } catch is CancellationError {
            return
          } catch {
            combined.inaccessible.append(entry.url.path)
          }
        } else {
          combined.files += 1
          combined.bytes += entry.size
          let ext = entry.fileExtension.isEmpty ? "(なし)" : entry.fileExtension
          combined.countsByExtension[ext, default: 0] += 1
          combined.bytesByExtension[ext, default: 0] += entry.size
        }
      }
      guard !Task.isCancelled else { return }
      self.folderStats = combined
      self.folderStatsLoading = false
    }
  }

  private func refreshTags(for paths: [String]) {
    let store = TagStore.shared
    var seen = Set<UUID>()
    var tags: [TagItem] = []
    for path in paths {
      for tag in store.tags(forPath: path) where seen.insert(tag.id).inserted {
        tags.append(tag)
      }
    }
    assignedTags = tags
  }

  func summaryTextForCopy() -> String? {
    switch content {
    case .single(let info):
      var lines: [String] = [info.name]
      if info.isVolumeRoot, let vol = info.volume {
        lines.append("\(L("種類")): \(L("ボリューム"))")
        lines.append("\(L("フォーマット")): \(vol.format)")
        lines.append("\(L("容量")): \(Self.formatBytesWithExact(vol.totalBytes))")
        lines.append("\(L("空き領域")): \(Self.formatAvailable(vol))")
        lines.append("\(L("使用済み")): \(Self.formatUsed(vol))")
        lines.append("\(L("マウント先")): \(vol.mountURL.path)")
        if !vol.deviceNode.isEmpty { lines.append("\(L("デバイス")): \(vol.deviceNode)") }
      } else {
        lines.append("\(L("場所")): \(info.url.path)")
        if info.kind == .folder, let stats = folderStats {
          lines.append("\(L("容量")): \(Self.formatBytesWithExact(stats.bytes))")
          lines.append("\(L("項目数")): \(Self.formatFolderContents(stats))")
        } else if let entry = info.entry, !entry.isDirectory && !entry.isSymbolicLink {
          lines.append("\(L("容量")): \(Self.formatBytesWithExact(entry.size))")
        }
        if let vol = info.volume {
          lines.append("\(L("ボリューム")): \(vol.name) (\(vol.format))")
          lines.append("\(L("空き領域")): \(Self.formatAvailable(vol)) / \(Self.formatCompactBytes(vol.totalBytes))")
        }
      }
      return lines.joined(separator: "\n")
    case .multiple(let entries, let vol):
      let totalBytes = folderStats?.bytes ?? entries.reduce(Int64(0)) {
        $0 + ($1.isDirectory || $1.isSymbolicLink ? 0 : $1.size)
      }
      var lines = [
        L("%@項目を選択", String(entries.count)),
        "\(L("合計容量")): \(Self.formatBytesWithExact(totalBytes))",
      ]
      if let stats = folderStats {
        lines.append("\(L("項目数")): \(Self.formatFolderContents(stats))")
      }
      if let vol {
        lines.append("\(L("ボリューム")): \(vol.name) (\(vol.format))")
        lines.append("\(L("空き領域")): \(Self.formatAvailable(vol)) / \(Self.formatCompactBytes(vol.totalBytes))")
      }
      return lines.joined(separator: "\n")
    default:
      return nil
    }
  }

  static func formatCompactBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  static func formatExactBytes(_ bytes: Int64) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    let num = formatter.string(from: NSNumber(value: bytes)) ?? String(bytes)
    return L("%@ バイト", num)
  }

  static func formatBytesWithExact(_ bytes: Int64) -> String {
    if bytes < 1000 { return formatExactBytes(bytes) }
    return L("%@（%@）", formatCompactBytes(bytes), formatExactBytes(bytes))
  }

  static func formatAvailable(_ vol: VolumeInfo) -> String {
    let main = formatCompactBytes(vol.availableBytes)
    if vol.purgeableBytes > 0 {
      return L("%@（パージ可能: %@）", main, formatCompactBytes(vol.purgeableBytes))
    }
    return main
  }

  static func formatUsed(_ vol: VolumeInfo) -> String {
    L("%@（ディスク上 %@）", formatExactBytes(vol.usedBytes), formatCompactBytes(vol.usedBytes))
  }

  static func formatFolderContents(_ stats: FolderStatistics) -> String {
    var parts: [String] = [
      L("%@ファイル", stats.files.formatted()),
      L("%@フォルダ", stats.folders.formatted()),
    ]
    if stats.symbolicLinks > 0 {
      parts.append(L("%@リンク", stats.symbolicLinks.formatted()))
    }
    if !stats.inaccessible.isEmpty {
      parts.append(L("読取不可: %@件", stats.inaccessible.count.formatted()))
    }
    return parts.joined(separator: " · ")
  }

  static func rankedExtensions(_ stats: FolderStatistics) -> [(ext: String, count: Int, bytes: Int64)] {
    stats.countsByExtension.map { ext, count in
      (ext: ext, count: count, bytes: stats.bytesByExtension[ext] ?? 0)
    }.sorted { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      if a.count != b.count { return a.count > b.count }
      return a.ext < b.ext
    }
  }

  static func formatDate(_ date: Date) -> String {
    date.formatted(date: .long, time: .shortened)
  }

  static func connectionDescription(for vol: VolumeInfo) -> String {
    var parts: [String] = []
    if !vol.isLocal {
      parts.append(L("ネットワーク"))
    } else if vol.isInternal {
      parts.append(L("内蔵"))
    } else {
      parts.append(L("外付け"))
    }
    if vol.isRemovable { parts.append(L("取り外し可能")) }
    parts.append(vol.isReadOnly ? L("読み取り専用") : L("読み書き可能"))
    return parts.joined(separator: " · ")
  }
}

@MainActor final class GetInfoWindow: NSPanel {
  override func cancelOperation(_ sender: Any?) {
    close()
  }
}

@MainActor final class GetInfoWindowController: NSWindowController, NSWindowDelegate {
  let model = GetInfoModel()
  var onClose: (() -> Void)?

  init() {
    let panel = GetInfoWindow(
      contentRect: NSRect(x: 0, y: 0, width: 364, height: 500),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false)
    panel.title = L("情報")
    panel.minSize = NSSize(width: 320, height: 340)
    panel.maxSize = NSSize(width: 560, height: 900)
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = false
    super.init(window: panel)
    panel.delegate = self
    let hosting = NSHostingController(rootView: GetInfoView(model: model))
    panel.contentViewController = hosting
    model.onTitleChanged = { [weak panel] title in
      panel?.title = title
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func present(relativeTo parent: NSWindow?, urls: [URL], entries: [FileEntry] = []) {
    model.load(urls: urls, entries: entries)
    showRelativeTo(parent)
  }

  func presentVolume(relativeTo parent: NSWindow?, at url: URL) {
    model.loadVolume(at: url)
    showRelativeTo(parent)
  }

  private func showRelativeTo(_ parent: NSWindow?) {
    if let window, !window.isVisible {
      if let parent {
        let screen = parent.screen?.visibleFrame ?? parent.frame
        let x = max(screen.minX + 16, min(parent.frame.maxX - window.frame.width - 24, screen.maxX - window.frame.width - 16))
        let y = max(screen.minY + 16, min(parent.frame.maxY - window.frame.height - 60, screen.maxY - window.frame.height - 16))
        window.setFrameOrigin(NSPoint(x: x, y: y))
      } else {
        window.center()
      }
    }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    model.cancel()
    onClose?()
  }
}

private struct GetInfoView: View {
  @ObservedObject var model: GetInfoModel
  @Environment(\.colorScheme) private var colorScheme

  private func copyText(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    model.onCopied?(value)
  }

  private func usageColor(for fraction: Double) -> Color {
    if fraction >= 0.95 { return .red }
    if fraction >= 0.85 { return .orange }
    return .accentColor
  }

  var body: some View {
    VStack(spacing: 0) {
      switch model.content {
      case .idle:
        Spacer()
        Text(L("項目を選択")).foregroundStyle(.secondary)
        Spacer()

      case .loading(let url):
        Spacer()
        VStack(spacing: 10) {
          ProgressView().controlSize(.regular)
          Text(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent)
            .font(.system(size: 13, weight: .medium))
          Text(L("読み込み中…")).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Spacer()

      case .failed(let url, let message):
        Spacer()
        VStack(spacing: 10) {
          Image(systemName: "exclamationmark.triangle")
            .font(.system(size: 28)).foregroundStyle(.secondary)
          Text(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent)
            .font(.system(size: 13, weight: .semibold))
          Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).padding(.horizontal, 20)
        }
        Spacer()

      case .single(let info):
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            singleHeader(info)
            Divider()
            if info.isVolumeRoot, let vol = info.volume {
              volumeUsageCard(vol)
              sectionHeader(L("一般"))
              VStack(alignment: .leading, spacing: 7) {
                row(L("種類"), L("ボリューム"))
                if let created = vol.created {
                  row(L("作成日時"), GetInfoModel.formatDate(created))
                }
                if let modified = vol.modified {
                  row(L("更新日時"), GetInfoModel.formatDate(modified))
                }
                row(L("フォーマット"), formatLabel(vol))
                row(L("容量"), GetInfoModel.formatBytesWithExact(vol.totalBytes))
                row(L("空き領域"), GetInfoModel.formatAvailable(vol))
                row(L("使用済み"), GetInfoModel.formatUsed(vol))
              }
              Divider()
              sectionHeader(L("ボリューム詳細"))
              VStack(alignment: .leading, spacing: 7) {
                row(L("マウント先"), vol.mountURL.path)
                if !vol.deviceNode.isEmpty {
                  row(L("デバイス"), vol.deviceNode)
                }
                row(L("接続"), GetInfoModel.connectionDescription(for: vol))
                if !vol.fileSystemType.isEmpty {
                  row(L("ファイルシステム"), vol.fileSystemType)
                }
              }
            } else {
              sectionHeader(L("一般"))
              VStack(alignment: .leading, spacing: 7) {
                row(L("種類"), itemKindLabel(info))
                if info.kind == .folder {
                  folderSizeRows()
                } else if let entry = info.entry, !entry.isDirectory && !entry.isSymbolicLink {
                  row(L("容量"), GetInfoModel.formatBytesWithExact(entry.size))
                }
                if let target = info.symlinkTarget {
                  row(L("リンク先"), target)
                }
                row(L("場所"), info.url.deletingLastPathComponent().path)
                if let created = info.entry?.created {
                  row(L("作成日時"), GetInfoModel.formatDate(created))
                }
                if let modified = info.entry?.modified {
                  row(L("更新日時"), GetInfoModel.formatDate(modified))
                }
              }
              if info.kind == .folder, let stats = model.folderStats {
                extensionBreakdownSection(stats)
              }
              if !model.assignedTags.isEmpty {
                Divider()
                sectionHeader(L("タグ"))
                tagChips()
              }
              if let meta = model.metadata, !meta.fields.isEmpty {
                Divider()
                sectionHeader(L("撮影情報"))
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(meta.fields) { f in
                    row(L(f.label), L(f.value))
                  }
                }
              } else if model.metadataLoading {
                Divider()
                ProgressView().controlSize(.small)
              }
              if let vol = info.volume {
                Divider()
                HStack {
                  sectionHeader(L("ディスク（ボリューム）"))
                  Spacer()
                  Button(L("詳細を表示")) {
                    model.loadVolume(at: vol.mountURL)
                  }
                  .buttonStyle(.link)
                  .font(.system(size: 11))
                }
                volumeUsageCard(vol)
                VStack(alignment: .leading, spacing: 6) {
                  row(L("ボリューム"), vol.name)
                  row(L("フォーマット"), formatLabel(vol))
                  row(L("マウント先"), vol.mountURL.path)
                }
              }
            }
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

      case .multiple(let entries, let vol):
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
              ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))
                Image(systemName: "square.stack.3d.up")
                  .font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary)
              }.frame(width: 48, height: 48)
              VStack(alignment: .leading, spacing: 4) {
                Text(L("%@項目を選択", String(entries.count)))
                  .font(.system(size: 15, weight: .semibold))
                Text(multiBreakdown(entries)).font(.system(size: 11)).foregroundStyle(.secondary)
              }
              Spacer()
              actionButtons()
            }
            Divider()
            let directFileBytes = entries.reduce(Int64(0)) {
              $0 + ($1.isDirectory || $1.isSymbolicLink ? 0 : $1.size)
            }
            sectionHeader(L("一般"))
            VStack(alignment: .leading, spacing: 7) {
              if model.folderStatsLoading {
                loadingRow(L("合計容量"))
              } else if let stats = model.folderStats {
                row(L("合計容量"), GetInfoModel.formatBytesWithExact(stats.bytes))
                row(L("項目数"), GetInfoModel.formatFolderContents(stats))
              } else {
                row(L("合計容量"), GetInfoModel.formatBytesWithExact(directFileBytes))
              }
              if let first = entries.first,
                 entries.allSatisfy({ $0.url.deletingLastPathComponent().path == first.url.deletingLastPathComponent().path })
              {
                row(L("場所"), first.url.deletingLastPathComponent().path)
              }
            }
            if let stats = model.folderStats {
              extensionBreakdownSection(stats)
            }
            if let vol {
              Divider()
              HStack {
                sectionHeader(L("ディスク（ボリューム）"))
                Spacer()
                Button(L("詳細を表示")) { model.loadVolume(at: vol.mountURL) }
                  .buttonStyle(.link).font(.system(size: 11))
              }
              volumeUsageCard(vol)
              VStack(alignment: .leading, spacing: 6) {
                row(L("ボリューム"), vol.name)
                row(L("フォーマット"), formatLabel(vol))
                row(L("マウント先"), vol.mountURL.path)
              }
            }
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .frame(minWidth: 320, minHeight: 340, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder
  private func folderSizeRows() -> some View {
    if model.folderStatsLoading {
      loadingRow(L("容量"))
    } else if let stats = model.folderStats {
      row(L("容量"), GetInfoModel.formatBytesWithExact(stats.bytes))
      row(L("項目数"), GetInfoModel.formatFolderContents(stats))
    } else if let err = model.folderStatsError {
      row(L("容量"), err)
    }
  }

  private func loadingRow(_ label: String) -> some View {
    HStack(alignment: .center, spacing: 10) {
      Text(label)
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .frame(width: 96, alignment: .trailing)
      HStack(spacing: 6) {
        ProgressView().controlSize(.mini)
        Text(L("計算中…")).font(.system(size: 12)).foregroundStyle(.secondary)
      }
      Spacer()
    }
  }

  @ViewBuilder
  private func extensionBreakdownSection(_ stats: FolderStatistics) -> some View {
    let ranked = GetInfoModel.rankedExtensions(stats)
    if !ranked.isEmpty {
      Divider()
      sectionHeader(L("形式別"))
      VStack(alignment: .leading, spacing: 5) {
        ForEach(Array(ranked.prefix(6)), id: \.ext) { item in
          let label = item.ext == "(なし)" ? L("(なし)") : item.ext.uppercased()
          row(label, "\(item.count.formatted()) (\(GetInfoModel.formatCompactBytes(item.bytes)))")
        }
        if ranked.count > 6 {
          HStack(spacing: 10) {
            Spacer().frame(width: 96)
            Text(L("他 %@形式", String(ranked.count - 6)))
              .font(.system(size: 11))
              .foregroundStyle(.tertiary)
          }
        }
      }
    }
  }

  private func singleHeader(_ info: ItemInfoSnapshot) -> some View {
    HStack(alignment: .center, spacing: 12) {
      Image(nsImage: iconForInfo(info))
        .resizable()
        .scaledToFit()
        .frame(width: 48, height: 48)
      VStack(alignment: .leading, spacing: 3) {
        Text(info.name)
          .font(.system(size: 15, weight: .semibold))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if info.isVolumeRoot, let vol = info.volume {
          Text("\(vol.format) · \(GetInfoModel.formatCompactBytes(vol.totalBytes))")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        } else if info.kind == .folder, let stats = model.folderStats {
          Text("\(GetInfoModel.formatCompactBytes(stats.bytes)) · \(GetInfoModel.formatFolderContents(stats))")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        } else if let modified = info.entry?.modified {
          Text("\(L("更新日時")): \(modified.formatted(date: .abbreviated, time: .shortened))")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 4)
      actionButtons()
    }
  }

  private func actionButtons() -> some View {
    HStack(spacing: 4) {
      Button {
        if let text = model.summaryTextForCopy() { copyText(text) }
      } label: {
        Image(systemName: "doc.on.doc")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .help(L("情報をコピー"))
      .accessibilityLabel(L("情報をコピー"))

      Button {
        model.reload()
      } label: {
        Image(systemName: "arrow.clockwise")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .help(L("再読み込み"))
      .accessibilityLabel(L("再読み込み"))
    }
  }

  private func volumeUsageCard(_ vol: VolumeInfo) -> some View {
    let pct = Int((vol.usedFraction * 100).rounded())
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(L("使用状況"))
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
        Spacer()
        Text(L("%@%% 使用中", String(pct)))
          .font(.system(size: 11, weight: .medium).monospacedDigit())
          .foregroundStyle(usageColor(for: vol.usedFraction))
      }
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 4)
            .fill(Color(nsColor: .separatorColor).opacity(0.35))
          RoundedRectangle(cornerRadius: 4)
            .fill(usageColor(for: vol.usedFraction))
            .frame(width: max(vol.usedFraction > 0 ? 4 : 0, geo.size.width * vol.usedFraction))
        }
      }
      .frame(height: 8)
      HStack {
        Text(L("使用済み: %@", GetInfoModel.formatCompactBytes(vol.usedBytes)))
          .font(.system(size: 11).monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer()
        Text(L("空き: %@", GetInfoModel.formatCompactBytes(vol.availableBytes)))
          .font(.system(size: 11, weight: .medium).monospacedDigit())
          .foregroundStyle(.primary)
      }
    }
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(Color(nsColor: .controlBackgroundColor))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
    )
  }

  private func tagChips() -> some View {
    VStack(alignment: .leading, spacing: 5) {
      ForEach(model.assignedTags) { tag in
        HStack(spacing: 6) {
          Circle().fill(tag.color.swiftUIColor).frame(width: 8, height: 8)
          Text(TagStore.shared.fullPathName(of: tag.id))
            .font(.system(size: 11.5))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(tag.color.swiftUIColor.opacity(0.14)))
      }
    }
  }

  private func sectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 11.5, weight: .semibold))
      .foregroundStyle(.secondary)
  }

  private func row(_ label: String, _ value: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(label)
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .frame(width: 96, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
      Text(value)
        .font(.system(size: 12).monospacedDigit())
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contextMenu {
      Button(L("コピー")) { copyText(value) }
    }
  }

  private func iconForInfo(_ info: ItemInfoSnapshot) -> NSImage {
    if info.isVolumeRoot {
      return NSWorkspace.shared.icon(forFile: info.url.path)
    }
    if let entry = info.entry {
      return MaterialIconTheme.shared.icon(for: entry, isLight: colorScheme == .light)
    }
    return NSWorkspace.shared.icon(forFile: info.url.path)
  }

  private func itemKindLabel(_ info: ItemInfoSnapshot) -> String {
    switch info.kind {
    case .volume: return L("ボリューム")
    case .folder: return L("フォルダ")
    case .symbolicLink: return L("リンク")
    case .file:
      let kind = info.entry?.kind ?? ""
      return kind.isEmpty ? L("ファイル") : L(kind)
    }
  }

  private func formatLabel(_ vol: VolumeInfo) -> String {
    if vol.supportsCaseSensitiveNames == true && !vol.format.localizedCaseInsensitiveContains("case-sensitive")
      && !vol.format.contains("大文字")
    {
      return "\(vol.format)（\(L("大文字/小文字を区別"))）"
    }
    return vol.format
  }

  private func multiBreakdown(_ entries: [FileEntry]) -> String {
    let files = entries.filter { !$0.isDirectory && !$0.isSymbolicLink }.count
    let folders = entries.filter(\.isDirectory).count
    let links = entries.filter(\.isSymbolicLink).count
    var parts: [String] = []
    if files > 0 { parts.append(L("%@ファイル", files.formatted())) }
    if folders > 0 { parts.append(L("%@フォルダ", folders.formatted())) }
    if links > 0 { parts.append(L("%@リンク", links.formatted())) }
    return parts.joined(separator: " · ")
  }
}

extension BrowserWindowController {
  func getInfoTargets() -> (urls: [URL], entries: [FileEntry]) {
    if window?.firstResponder === sidebar.table,
       sidebar.rows.indices.contains(sidebar.table.selectedRow)
    {
      let row = sidebar.rows[sidebar.table.selectedRow]
      if let sidebarURL = row.url {
        return ([sidebarURL], [])
      }
      if row.isTrash {
        return ([DirectoryService.homeTrashURL()], [])
      }
    }
    let selected = activePane.selection
    if !selected.isEmpty {
      return (selected.map(\.url), selected)
    }
    if activePane.isShowingTrash {
      return ([DirectoryService.homeTrashURL()], [])
    }
    if !activePane.isShowingTag {
      return ([activePane.url], [])
    }
    return ([], [])
  }

  private func ensureGetInfoController() -> GetInfoWindowController {
    if let existing = getInfoController { return existing }
    let controller = GetInfoWindowController()
    controller.model.onCopied = { [weak self] _ in self?.status(L("コピーしました")) }
    controller.onClose = { [weak self, weak controller] in
      if self?.getInfoController === controller {
        self?.getInfoController = nil
      }
    }
    getInfoController = controller
    return controller
  }

  @objc func showGetInfo(_ sender: Any?) {
    let targets = getInfoTargets()
    guard !targets.urls.isEmpty else { NSSound.beep(); return }
    ensureGetInfoController().present(relativeTo: window, urls: targets.urls, entries: targets.entries)
  }

  func showGetInfo(for url: URL) {
    ensureGetInfoController().present(relativeTo: window, urls: [url], entries: [])
  }

  @objc func showCurrentVolumeInfo(_ sender: Any?) {
    guard !activePane.isShowingTag else { NSSound.beep(); return }
    let probe = activePane.isShowingTrash ? DirectoryService.homeTrashURL() : activePane.url
    ensureGetInfoController().presentVolume(relativeTo: window, at: probe)
  }
}
