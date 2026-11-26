import Foundation

public enum TagColor: String, CaseIterable, Codable, Sendable {
  case red, orange, yellow, green, blue, purple, pink, gray
}

public struct TagItem: Identifiable, Hashable, Codable, Sendable {
  public var id: UUID
  public var name: String
  public var color: TagColor
  public var parentID: UUID?
  public var sortOrder: Int

  public init(
    id: UUID = UUID(), name: String, color: TagColor = .blue,
    parentID: UUID? = nil, sortOrder: Int = 0
  ) {
    self.id = id
    self.name = name
    self.color = color
    self.parentID = parentID
    self.sortOrder = sortOrder
  }
}

public struct FlattenedTagRow: Equatable, Sendable {
  public let tag: TagItem
  public let depth: Int
  public let hasChildren: Bool
  public let isExpanded: Bool
  public let itemCount: Int
}

public enum TagSelectionState: Equatable, Sendable {
  case none, mixed, all
}

public enum TagError: LocalizedError, Equatable, Sendable {
  case invalidName
  case duplicateName(String)
  case tagNotFound
  case invalidParent

  public var errorDescription: String? {
    switch self {
    case .invalidName:
      return "タグ名は1〜60文字で、/ や改行は使用できません。"
    case .duplicateName(let name):
      return "同じ階層に同名のタグが存在します: \(name)"
    case .tagNotFound:
      return "指定されたタグが見つかりません。"
    case .invalidParent:
      return "自分自身または子孫タグの下へ移動できません。"
    }
  }
}

/// Pure, in-memory hierarchical tag catalog. Never mutates user files on disk.
public struct TagCatalog: Codable, Equatable, Sendable {
  public var tags: [TagItem]
  /// Standardized absolute path -> ordered unique tag IDs.
  public var assignments: [String: [UUID]]
  public var expandedTagIDs: [UUID]
  public var includeSubtagItems: Bool

  public init(
    tags: [TagItem] = [],
    assignments: [String: [UUID]] = [:],
    expandedTagIDs: [UUID] = [],
    includeSubtagItems: Bool = true
  ) {
    self.tags = tags
    self.assignments = assignments
    self.expandedTagIDs = expandedTagIDs
    self.includeSubtagItems = includeSubtagItems
  }

  public static func normalizePath(_ raw: String) -> String {
    URL(fileURLWithPath: raw).standardizedFileURL.path
  }

  public static func validateName(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 60,
          trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/\0\n\r")) == nil else {
      throw TagError.invalidName
    }
    return trimmed
  }

  public func tag(id: UUID) -> TagItem? {
    tags.first { $0.id == id }
  }

  public func children(of parentID: UUID?) -> [TagItem] {
    tags.filter { $0.parentID == parentID }.sorted { a, b in
      if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }

  public func hasChildren(_ id: UUID) -> Bool {
    tags.contains { $0.parentID == id }
  }

  /// Returns `id` and all recursive descendant IDs (cycle-safe).
  public func subtreeIDs(of id: UUID) -> Set<UUID> {
    var result: Set<UUID> = []
    var stack: [UUID] = [id]
    while let current = stack.popLast() {
      guard result.insert(current).inserted else { continue }
      for child in tags where child.parentID == current {
        stack.append(child.id)
      }
    }
    return result
  }

  /// Returns root-to-tag chain (including `id` itself), cycle-safe.
  public func lineage(of id: UUID) -> [TagItem] {
    var chain: [TagItem] = []
    var visited: Set<UUID> = []
    var currentID: UUID? = id
    while let cid = currentID, visited.insert(cid).inserted, let item = tag(id: cid) {
      chain.append(item)
      currentID = item.parentID
    }
    return chain.reversed()
  }

  public func fullPathName(of id: UUID, separator: String = " / ") -> String {
    lineage(of: id).map(\.name).joined(separator: separator)
  }

  public func canMove(tagID: UUID, toParent newParentID: UUID?) -> Bool {
    guard tag(id: tagID) != nil else { return false }
    guard let newParentID else { return true }
    guard tag(id: newParentID) != nil else { return false }
    return !subtreeIDs(of: tagID).contains(newParentID)
  }

  @discardableResult
  public mutating func createTag(name: String, color: TagColor, parentID: UUID? = nil) throws -> TagItem {
    let clean = try Self.validateName(name)
    if let parentID, tag(id: parentID) == nil { throw TagError.invalidParent }
    try ensureUniqueSiblingName(clean, parentID: parentID, excluding: nil)
    let nextOrder = (children(of: parentID).map(\.sortOrder).max() ?? -1) + 1
    let item = TagItem(name: clean, color: color, parentID: parentID, sortOrder: nextOrder)
    tags.append(item)
    if let parentID, !expandedTagIDs.contains(parentID) {
      expandedTagIDs.append(parentID)
    }
    return item
  }

  public mutating func updateTag(id: UUID, name: String, color: TagColor, parentID: UUID?) throws {
    guard let index = tags.firstIndex(where: { $0.id == id }) else { throw TagError.tagNotFound }
    let clean = try Self.validateName(name)
    guard canMove(tagID: id, toParent: parentID) else { throw TagError.invalidParent }
    try ensureUniqueSiblingName(clean, parentID: parentID, excluding: id)
    let parentChanged = tags[index].parentID != parentID
    tags[index].name = clean
    tags[index].color = color
    if parentChanged {
      tags[index].parentID = parentID
      tags[index].sortOrder = (children(of: parentID).filter { $0.id != id }.map(\.sortOrder).max() ?? -1) + 1
      if let parentID, !expandedTagIDs.contains(parentID) {
        expandedTagIDs.append(parentID)
      }
    }
  }

  public mutating func renameTag(id: UUID, to name: String) throws {
    guard let existing = tag(id: id) else { throw TagError.tagNotFound }
    try updateTag(id: id, name: name, color: existing.color, parentID: existing.parentID)
  }

  public mutating func recolorTag(id: UUID, to color: TagColor) throws {
    guard let index = tags.firstIndex(where: { $0.id == id }) else { throw TagError.tagNotFound }
    tags[index].color = color
  }

  public mutating func moveTag(id: UUID, toParent parentID: UUID?) throws {
    guard let existing = tag(id: id) else { throw TagError.tagNotFound }
    try updateTag(id: id, name: existing.name, color: existing.color, parentID: parentID)
  }

  /// Removes the tag and all of its descendant tags, stripping their references from assignments.
  @discardableResult
  public mutating func deleteTag(id: UUID) -> Int {
    let removed = subtreeIDs(of: id)
    tags.removeAll { removed.contains($0.id) }
    expandedTagIDs.removeAll { removed.contains($0) }
    var cleaned: [String: [UUID]] = [:]
    cleaned.reserveCapacity(assignments.count)
    for (path, ids) in assignments {
      let remaining = ids.filter { !removed.contains($0) }
      if !remaining.isEmpty { cleaned[path] = remaining }
    }
    assignments = cleaned
    return removed.count
  }

  public mutating func setExpanded(_ expanded: Bool, for id: UUID) {
    if expanded {
      if !expandedTagIDs.contains(id) { expandedTagIDs.append(id) }
    } else {
      expandedTagIDs.removeAll { $0 == id }
    }
  }

  public mutating func expandAll() {
    expandedTagIDs = tags.filter { hasChildren($0.id) }.map(\.id)
  }

  public mutating func collapseAll() {
    expandedTagIDs = []
  }

  @discardableResult
  public mutating func assign(tagID: UUID, to rawPaths: [String]) -> Int {
    guard tag(id: tagID) != nil else { return 0 }
    var added = 0
    for raw in rawPaths {
      let path = Self.normalizePath(raw)
      var current = assignments[path] ?? []
      if !current.contains(tagID) {
        current.append(tagID)
        assignments[path] = current
        added += 1
      }
    }
    return added
  }

  @discardableResult
  public mutating func unassign(tagID: UUID, from rawPaths: [String]) -> Int {
    var removed = 0
    for raw in rawPaths {
      let path = Self.normalizePath(raw)
      guard var current = assignments[path] else { continue }
      let before = current.count
      current.removeAll { $0 == tagID }
      if current.count != before {
        removed += 1
        if current.isEmpty { assignments.removeValue(forKey: path) }
        else { assignments[path] = current }
      }
    }
    return removed
  }

  @discardableResult
  public mutating func removeAllTags(from rawPaths: [String]) -> Int {
    var cleared = 0
    for raw in rawPaths {
      let path = Self.normalizePath(raw)
      if assignments.removeValue(forKey: path) != nil { cleared += 1 }
    }
    return cleared
  }

  public func tagIDs(for rawPath: String) -> [UUID] {
    let validIDs = Set(tags.map(\.id))
    return (assignments[Self.normalizePath(rawPath)] ?? []).filter { validIDs.contains($0) }
  }

  public func tags(for rawPath: String) -> [TagItem] {
    let byID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
    return (assignments[Self.normalizePath(rawPath)] ?? []).compactMap { byID[$0] }
  }

  public func selectionState(for tagID: UUID, paths rawPaths: [String]) -> TagSelectionState {
    guard !rawPaths.isEmpty else { return .none }
    var matched = 0
    for raw in rawPaths {
      let path = Self.normalizePath(raw)
      if assignments[path]?.contains(tagID) == true { matched += 1 }
    }
    if matched == 0 { return .none }
    return matched == rawPaths.count ? .all : .mixed
  }

  public func paths(matching tagID: UUID, includeDescendants: Bool? = nil) -> [String] {
    let useSubtree = includeDescendants ?? includeSubtagItems
    let targetIDs: Set<UUID> = useSubtree ? subtreeIDs(of: tagID) : [tagID]
    return assignments.compactMap { path, ids in
      ids.contains(where: { targetIDs.contains($0) }) ? path : nil
    }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  public func itemCount(for tagID: UUID, includeDescendants: Bool? = nil) -> Int {
    let useSubtree = includeDescendants ?? includeSubtagItems
    let targetIDs: Set<UUID> = useSubtree ? subtreeIDs(of: tagID) : [tagID]
    var count = 0
    for ids in assignments.values {
      if ids.contains(where: { targetIDs.contains($0) }) { count += 1 }
    }
    return count
  }

  public func flattenedRows(respectingExpansion: Bool = true) -> [FlattenedTagRow] {
    let expanded = Set(expandedTagIDs)
    var rows: [FlattenedTagRow] = []
    var visited: Set<UUID> = []

    func walk(parentID: UUID?, depth: Int) {
      for item in children(of: parentID) {
        guard visited.insert(item.id).inserted else { continue }
        let kids = children(of: item.id)
        let hasKids = !kids.isEmpty
        let isExpanded = hasKids && (!respectingExpansion || expanded.contains(item.id))
        rows.append(FlattenedTagRow(
          tag: item, depth: depth, hasChildren: hasKids,
          isExpanded: isExpanded, itemCount: itemCount(for: item.id)))
        if isExpanded {
          walk(parentID: item.id, depth: depth + 1)
        }
      }
    }
    walk(parentID: nil, depth: 0)
    return rows
  }

  /// Remaps tags when a file or folder is renamed or moved inside Cove.
  public mutating func migratePath(from rawOld: String, to rawNew: String) {
    let oldPath = Self.normalizePath(rawOld)
    let newPath = Self.normalizePath(rawNew)
    guard oldPath != newPath else { return }
    let prefix = oldPath == "/" ? "/" : oldPath + "/"
    var updated: [String: [UUID]] = [:]
    updated.reserveCapacity(assignments.count)
    for (path, ids) in assignments {
      let targetPath: String
      if path == oldPath {
        targetPath = newPath
      } else if path.hasPrefix(prefix) {
        let suffix = String(path.dropFirst(oldPath.count))
        targetPath = Self.normalizePath(newPath + suffix)
      } else {
        targetPath = path
      }
      var merged = updated[targetPath] ?? []
      for id in ids where !merged.contains(id) { merged.append(id) }
      updated[targetPath] = merged
    }
    assignments = updated
  }

  private func ensureUniqueSiblingName(_ name: String, parentID: UUID?, excluding excludedID: UUID?) throws {
    let clash = tags.contains {
      $0.parentID == parentID && $0.id != excludedID
        && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
    }
    if clash { throw TagError.duplicateName(name) }
  }
}

public struct TaggedEntriesSnapshot: Sendable {
  public let entries: [FileEntry]
  public let missingPaths: [String]
  public init(entries: [FileEntry], missingPaths: [String]) {
    self.entries = entries
    self.missingPaths = missingPaths
  }
}

extension DirectoryService {
  /// Resolve tagged file/folder paths off the UI thread; missing or unmounted paths are reported cleanly.
  public func taggedEntries(forPaths paths: [String]) throws -> TaggedEntriesSnapshot {
    try autoreleasepool {
      var entries: [FileEntry] = []
      var missing: [String] = []
      entries.reserveCapacity(paths.count)
      for path in paths {
        try Task.checkCancellation()
        let url = URL(fileURLWithPath: path)
        do {
          entries.append(try FileEntry(url: url))
        } catch {
          missing.append(path)
        }
      }
      entries.sort { a, b in
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return autoreleasepool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
      }
      return TaggedEntriesSnapshot(entries: entries, missingPaths: missing)
    }
  }
}
