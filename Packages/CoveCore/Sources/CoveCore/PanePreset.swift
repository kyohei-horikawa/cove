import Foundation

public enum PanePresetError: LocalizedError, Equatable, Sendable {
  case invalidName
  case duplicateName(String)
  case invalidFolderCount
  case invalidPath(String)
  case presetNotFound

  public var errorDescription: String? {
    switch self {
    case .invalidName:
      return "プリセット名は1〜60文字で、改行は使用できません。"
    case .duplicateName(let name):
      return "同じ名前のプリセットが存在します: \(name)"
    case .invalidFolderCount:
      return "ペイン数とフォルダ数の設定が一致しません。"
    case .invalidPath(let path):
      return "有効な絶対フォルダパスを指定してください: \(path)"
    case .presetNotFound:
      return "指定されたプリセットが見つかりません。"
    }
  }
}

/// Named pane layout and per-pane folder mapping for one-action recall.
public struct PanePreset: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var name: String
  public var layout: PaneLayout
  /// Ordered standardized absolute folder paths matching `layout.visibleIndices`.
  public var folderPaths: [String]

  private enum CodingKeys: String, CodingKey {
    case id, name, layout, folderPaths
  }

  public init(id: UUID = UUID(), name: String, layout: PaneLayout, folderPaths: [String]) {
    self.id = id
    self.name = name
    self.layout = layout
    self.folderPaths = folderPaths
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    layout = try c.decode(PaneLayout.self, forKey: .layout)
    folderPaths = (try? c.decode([String].self, forKey: .folderPaths)) ?? []
  }

  public var paneMappings: [(paneIndex: Int, path: String)] {
    Array(zip(layout.visibleIndices, folderPaths))
  }

  public var folderSummary: String {
    folderPaths.map { path in
      let name = URL(fileURLWithPath: path).lastPathComponent
      return name.isEmpty ? "/" : name
    }.joined(separator: " · ")
  }
}

/// Pure, in-memory catalog of pane presets. Never modifies user files on disk.
public struct PanePresetCatalog: Codable, Equatable, Sendable {
  public var presets: [PanePreset]

  private enum CodingKeys: String, CodingKey { case presets }

  public init(presets: [PanePreset] = []) {
    self.presets = presets
    sanitize()
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    presets = (try? c.decodeIfPresent([PanePreset].self, forKey: .presets)) ?? []
    sanitize()
  }

  public static func validateName(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 60,
          trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "\0\n\r")) == nil
    else { throw PanePresetError.invalidName }
    return trimmed
  }

  public static func normalizeAbsolutePath(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/"), !trimmed.contains("\0") else { return nil }
    return URL(fileURLWithPath: trimmed).standardizedFileURL.path
  }

  public static func validateFolderPaths(_ rawPaths: [String], layout: PaneLayout) throws -> [String] {
    guard rawPaths.count == layout.paneCount else {
      throw PanePresetError.invalidFolderCount
    }
    var normalized: [String] = []
    normalized.reserveCapacity(rawPaths.count)
    for raw in rawPaths {
      guard let clean = normalizeAbsolutePath(raw) else {
        throw PanePresetError.invalidPath(raw)
      }
      normalized.append(clean)
    }
    return normalized
  }

  private mutating func sanitize() {
    var seenIDs = Set<UUID>()
    var cleaned: [PanePreset] = []
    cleaned.reserveCapacity(presets.count)
    for item in presets {
      guard seenIDs.insert(item.id).inserted else { continue }
      guard let cleanName = try? Self.validateName(item.name),
            let cleanPaths = try? Self.validateFolderPaths(item.folderPaths, layout: item.layout)
      else { continue }
      cleaned.append(PanePreset(id: item.id, name: cleanName, layout: item.layout, folderPaths: cleanPaths))
    }
    presets = cleaned
  }

  public func preset(id: UUID) -> PanePreset? {
    presets.first { $0.id == id }
  }

  @discardableResult
  public mutating func createPreset(
    name: String, layout: PaneLayout, folderPaths: [String]
  ) throws -> PanePreset {
    let cleanName = try Self.validateName(name)
    try ensureUniqueName(cleanName, excluding: nil)
    let cleanPaths = try Self.validateFolderPaths(folderPaths, layout: layout)
    let preset = PanePreset(name: cleanName, layout: layout, folderPaths: cleanPaths)
    presets.append(preset)
    return preset
  }

  @discardableResult
  public mutating func updatePreset(
    id: UUID, name: String, layout: PaneLayout, folderPaths: [String]
  ) throws -> PanePreset {
    guard let index = presets.firstIndex(where: { $0.id == id }) else {
      throw PanePresetError.presetNotFound
    }
    let cleanName = try Self.validateName(name)
    try ensureUniqueName(cleanName, excluding: id)
    let cleanPaths = try Self.validateFolderPaths(folderPaths, layout: layout)
    let updated = PanePreset(id: id, name: cleanName, layout: layout, folderPaths: cleanPaths)
    presets[index] = updated
    return updated
  }

  @discardableResult
  public mutating func duplicatePreset(id: UUID) throws -> PanePreset {
    guard let index = presets.firstIndex(where: { $0.id == id }) else {
      throw PanePresetError.presetNotFound
    }
    let source = presets[index]
    let copyName = nextAvailableName(basedOn: source.name)
    let duplicate = PanePreset(name: copyName, layout: source.layout, folderPaths: source.folderPaths)
    presets.insert(duplicate, at: index + 1)
    return duplicate
  }

  @discardableResult
  public mutating func deletePreset(id: UUID) -> Bool {
    let before = presets.count
    presets.removeAll { $0.id == id }
    return presets.count != before
  }

  @discardableResult
  public mutating func movePreset(id: UUID, by delta: Int) -> Bool {
    guard delta != 0, let index = presets.firstIndex(where: { $0.id == id }) else { return false }
    let destination = min(max(0, index + delta), presets.count - 1)
    guard destination != index else { return false }
    let item = presets.remove(at: index)
    presets.insert(item, at: destination)
    return true
  }

  /// Remaps preset folder paths when a folder is renamed or undone inside Cove.
  @discardableResult
  public mutating func migratePath(
    from rawOld: String, to rawNew: String, includeDescendants: Bool = true
  ) -> Bool {
    guard let oldPath = Self.normalizeAbsolutePath(rawOld),
          let newPath = Self.normalizeAbsolutePath(rawNew),
          oldPath != newPath
    else { return false }
    let prefix = oldPath == "/" ? "/" : oldPath + "/"
    var changed = false
    for i in presets.indices {
      var paths = presets[i].folderPaths
      for j in paths.indices {
        let current = paths[j]
        if current == oldPath {
          paths[j] = newPath
          changed = true
        } else if includeDescendants && current.hasPrefix(prefix) {
          let rel = String(current.dropFirst(prefix.count))
          let dest = newPath == "/" ? "/" + rel : newPath + "/" + rel
          if let normalized = Self.normalizeAbsolutePath(dest) {
            paths[j] = normalized
            changed = true
          }
        }
      }
      presets[i].folderPaths = paths
    }
    return changed
  }

  private func ensureUniqueName(_ name: String, excluding excludedID: UUID?) throws {
    let clash = presets.contains {
      $0.id != excludedID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
    }
    if clash { throw PanePresetError.duplicateName(name) }
  }

  private func nextAvailableName(basedOn base: String) -> String {
    let trimmedBase = String(base.prefix(54))
    for n in 2...999 {
      let candidate = "\(trimmedBase) \(n)"
      if !presets.contains(where: { $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) {
        return candidate
      }
    }
    return String((trimmedBase + " " + UUID().uuidString.prefix(4)).prefix(60))
  }
}
