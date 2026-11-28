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

  private enum CodingKeys: String, CodingKey { case id, name, color, parentID, sortOrder }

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

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    color = (try? c.decode(TagColor.self, forKey: .color)) ?? .blue
    parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
    sortOrder = (try? c.decodeIfPresent(Int.self, forKey: .sortOrder)) ?? 0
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

public enum TagFilter: Equatable, Hashable, Sendable {
  case all
  case untagged
  case tag(UUID)

  public var storageValue: String {
    switch self {
    case .all: "all"
    case .untagged: "untagged"
    case .tag(let id): "tag:\(id.uuidString)"
    }
  }

  public init?(storageValue: String) {
    switch storageValue {
    case "all":
      self = .all
    case "untagged":
      self = .untagged
    default:
      guard storageValue.hasPrefix("tag:"),
            let id = UUID(uuidString: String(storageValue.dropFirst(4)))
      else { return nil }
      self = .tag(id)
    }
  }
}

/// Snapshot of a tag filter evaluated against a catalog so background filtering stays Sendable and O(1) per entry.
public struct TagFilterMatcher: Equatable, Sendable {
  public static let all = TagFilterMatcher(filter: .all, matchingPaths: [], taggedPaths: [])

  public let filter: TagFilter
  private let matchingPaths: Set<String>
  private let taggedPaths: Set<String>

  private init(filter: TagFilter, matchingPaths: Set<String>, taggedPaths: Set<String>) {
    self.filter = filter
    self.matchingPaths = matchingPaths
    self.taggedPaths = taggedPaths
  }

  public init(filter: TagFilter, catalog: TagCatalog, includeDescendants: Bool? = nil) {
    self.filter = filter
    switch filter {
    case .all:
      self.matchingPaths = []
      self.taggedPaths = []
    case .tag(let tagID):
      self.matchingPaths = Set(catalog.paths(matching: tagID, includeDescendants: includeDescendants))
      self.taggedPaths = []
    case .untagged:
      self.matchingPaths = []
      let validIDs = Set(catalog.tags.map(\.id))
      var tagged = Set<String>()
      tagged.reserveCapacity(catalog.assignments.count)
      for (path, ids) in catalog.assignments where ids.contains(where: { validIDs.contains($0) }) {
        tagged.insert(path)
      }
      self.taggedPaths = tagged
    }
  }

  public var isActive: Bool { filter != .all }

  public func includes(_ entry: FileEntry) -> Bool {
    switch filter {
    case .all: true
    case .tag: matchingPaths.contains(entry.url.path)
    case .untagged: !taggedPaths.contains(entry.url.path)
    }
  }

  public func includes(path: String) -> Bool {
    let normalized = TagCatalog.normalizePath(path)
    switch filter {
    case .all: return true
    case .tag: return matchingPaths.contains(normalized)
    case .untagged: return !taggedPaths.contains(normalized)
    }
  }
}

public struct FolderTagSummary: Equatable, Sendable {
  public let untaggedCount: Int
  public let countsByTagID: [UUID: Int]

  public init(untaggedCount: Int = 0, countsByTagID: [UUID: Int] = [:]) {
    self.untaggedCount = untaggedCount
    self.countsByTagID = countsByTagID
  }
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

  private enum CodingKeys: String, CodingKey {
    case tags, assignments, expandedTagIDs, includeSubtagItems
  }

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
    sanitize()
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    tags = (try? c.decodeIfPresent([TagItem].self, forKey: .tags)) ?? []
    assignments = (try? c.decodeIfPresent([String: [UUID]].self, forKey: .assignments)) ?? [:]
    expandedTagIDs = (try? c.decodeIfPresent([UUID].self, forKey: .expandedTagIDs)) ?? []
    includeSubtagItems = (try? c.decodeIfPresent(Bool.self, forKey: .includeSubtagItems)) ?? true
    sanitize()
  }

  private mutating func sanitize() {
    var seenTags = Set<UUID>()
    var dedupedTags: [TagItem] = []
    dedupedTags.reserveCapacity(tags.count)
    for item in tags where seenTags.insert(item.id).inserted {
      dedupedTags.append(item)
    }
    var parentMap = Dictionary(uniqueKeysWithValues: dedupedTags.map { ($0.id, $0.parentID) })
    for i in dedupedTags.indices {
      if let pid = dedupedTags[i].parentID, !seenTags.contains(pid) {
        dedupedTags[i].parentID = nil
        parentMap[dedupedTags[i].id] = nil
      }
    }
    for i in dedupedTags.indices {
      var visited: Set<UUID> = [dedupedTags[i].id]
      var cursor = dedupedTags[i].parentID
      while let cid = cursor {
        if !visited.insert(cid).inserted {
          dedupedTags[i].parentID = nil
          parentMap[dedupedTags[i].id] = nil
          break
        }
        cursor = parentMap[cid] ?? nil
      }
    }
    tags = dedupedTags

    var seenExpanded = Set<UUID>()
    expandedTagIDs = expandedTagIDs.filter { seenTags.contains($0) && seenExpanded.insert($0).inserted }

    var cleaned: [String: [UUID]] = [:]
    cleaned.reserveCapacity(assignments.count)
    for key in assignments.keys.sorted() {
      guard let normalized = Self.validAbsolutePath(key), let rawIDs = assignments[key] else { continue }
      var merged = cleaned[normalized] ?? []
      for id in rawIDs where seenTags.contains(id) && !merged.contains(id) {
        merged.append(id)
      }
      if !merged.isEmpty { cleaned[normalized] = merged }
    }
    assignments = cleaned
  }

  public static func normalizePath(_ raw: String) -> String {
    URL(fileURLWithPath: raw).standardizedFileURL.path
  }

  public static func validAbsolutePath(_ raw: String) -> String? {
    guard raw.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: raw).standardizedFileURL.path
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

  /// Returns `id` and all recursive descendant IDs (cycle-safe), or empty if `id` does not exist.
  public func subtreeIDs(of id: UUID) -> Set<UUID> {
    guard tag(id: id) != nil else { return [] }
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

  private mutating func nextSortOrder(under parentID: UUID?, excluding excludedID: UUID?) -> Int {
    let siblings = children(of: parentID).filter { $0.id != excludedID }
    guard let maxOrder = siblings.map(\.sortOrder).max() else { return 0 }
    if maxOrder < Int.max { return maxOrder + 1 }
    // Renumber siblings sequentially to avoid Int.max overflow.
    for (order, sibling) in siblings.enumerated() {
      if let idx = tags.firstIndex(where: { $0.id == sibling.id }) {
        tags[idx].sortOrder = order
      }
    }
    return siblings.count
  }

  @discardableResult
  public mutating func createTag(name: String, color: TagColor, parentID: UUID? = nil) throws -> TagItem {
    let clean = try Self.validateName(name)
    if let parentID, tag(id: parentID) == nil { throw TagError.invalidParent }
    try ensureUniqueSiblingName(clean, parentID: parentID, excluding: nil)
    let nextOrder = nextSortOrder(under: parentID, excluding: nil)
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
      let nextOrder = nextSortOrder(under: parentID, excluding: id)
      tags[index].parentID = parentID
      tags[index].sortOrder = nextOrder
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
    guard !removed.isEmpty else { return 0 }
    let before = tags.count
    tags.removeAll { removed.contains($0.id) }
    expandedTagIDs.removeAll { removed.contains($0) }
    var cleaned: [String: [UUID]] = [:]
    cleaned.reserveCapacity(assignments.count)
    for (path, ids) in assignments {
      let remaining = ids.filter { !removed.contains($0) }
      if !remaining.isEmpty { cleaned[path] = remaining }
    }
    assignments = cleaned
    return before - tags.count
  }

  public mutating func setExpanded(_ expanded: Bool, for id: UUID) {
    if expanded {
      if tag(id: id) != nil && !expandedTagIDs.contains(id) { expandedTagIDs.append(id) }
    } else {
      expandedTagIDs.removeAll { $0 == id }
    }
  }

  public mutating func expandAll() {
    let parents = Set(tags.compactMap(\.parentID))
    expandedTagIDs = tags.filter { parents.contains($0.id) }.map(\.id)
  }

  public mutating func collapseAll() {
    expandedTagIDs = []
  }

  @discardableResult
  public mutating func assign(tagID: UUID, to rawPaths: [String]) -> Int {
    guard tag(id: tagID) != nil else { return 0 }
    var added = 0
    for raw in rawPaths {
      guard let path = Self.validAbsolutePath(raw) else { continue }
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
      guard let path = Self.validAbsolutePath(raw) else { continue }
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
      guard let path = Self.validAbsolutePath(raw) else { continue }
      if assignments.removeValue(forKey: path) != nil { cleared += 1 }
    }
    return cleared
  }

  public func tagIDs(for rawPath: String) -> [UUID] {
    guard let path = Self.validAbsolutePath(rawPath) else { return [] }
    let validIDs = Set(tags.map(\.id))
    return (assignments[path] ?? []).filter { validIDs.contains($0) }
  }

  public func tags(for rawPath: String) -> [TagItem] {
    guard let path = Self.validAbsolutePath(rawPath) else { return [] }
    let byID = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return (assignments[path] ?? []).compactMap { byID[$0] }
  }

  public func selectionState(for tagID: UUID, paths rawPaths: [String]) -> TagSelectionState {
    guard !rawPaths.isEmpty, tag(id: tagID) != nil else { return .none }
    var matched = 0
    for raw in rawPaths {
      guard let path = Self.validAbsolutePath(raw) else { continue }
      if assignments[path]?.contains(tagID) == true { matched += 1 }
    }
    if matched == 0 { return .none }
    return matched == rawPaths.count ? .all : .mixed
  }

  public func paths(matching tagID: UUID, includeDescendants: Bool? = nil) -> [String] {
    guard tag(id: tagID) != nil else { return [] }
    let useSubtree = includeDescendants ?? includeSubtagItems
    let targetIDs: Set<UUID> = useSubtree ? subtreeIDs(of: tagID) : [tagID]
    return assignments.compactMap { path, ids in
      ids.contains(where: { targetIDs.contains($0) }) ? path : nil
    }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  public func itemCount(for tagID: UUID, includeDescendants: Bool? = nil) -> Int {
    guard tag(id: tagID) != nil else { return 0 }
    let useSubtree = includeDescendants ?? includeSubtagItems
    let targetIDs: Set<UUID> = useSubtree ? subtreeIDs(of: tagID) : [tagID]
    var count = 0
    for ids in assignments.values {
      if ids.contains(where: { targetIDs.contains($0) }) { count += 1 }
    }
    return count
  }

  /// Summarizes tag and untagged counts for a folder's already-normalized entry paths.
  public func folderTagSummary(
    forNormalizedPaths paths: [String],
    untaggedCandidatePaths: [String]? = nil,
    includeDescendants: Bool? = nil
  ) -> FolderTagSummary {
    let useSubtree = includeDescendants ?? includeSubtagItems
    let validIDs = Set(tags.map(\.id))
    let parentByID = Dictionary(tags.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
    var countsByTagID: [UUID: Int] = [:]
    var untaggedCount = 0
    var seen = Set<String>()
    seen.reserveCapacity(paths.count)
    for path in paths where seen.insert(path).inserted {
      let assigned = (assignments[path] ?? []).filter { validIDs.contains($0) }
      if assigned.isEmpty {
        if untaggedCandidatePaths == nil { untaggedCount += 1 }
        continue
      }
      var matched = Set<UUID>()
      for id in assigned {
        matched.insert(id)
        if useSubtree {
          var cursor = parentByID[id] ?? nil
          while let parent = cursor, matched.insert(parent).inserted {
            cursor = parentByID[parent] ?? nil
          }
        }
      }
      for id in matched {
        countsByTagID[id, default: 0] += 1
      }
    }
    if let candidates = untaggedCandidatePaths {
      var seenCandidates = Set<String>()
      seenCandidates.reserveCapacity(candidates.count)
      for path in candidates where seenCandidates.insert(path).inserted {
        let hasTag = assignments[path]?.contains(where: { validIDs.contains($0) }) == true
        if !hasTag { untaggedCount += 1 }
      }
    }
    return FolderTagSummary(untaggedCount: untaggedCount, countsByTagID: countsByTagID)
  }

  public func flattenedRows(respectingExpansion: Bool = true) -> [FlattenedTagRow] {
    var childrenByParent: [UUID?: [TagItem]] = [:]
    for item in tags {
      childrenByParent[item.parentID, default: []].append(item)
    }
    for key in childrenByParent.keys {
      childrenByParent[key]?.sort { a, b in
        if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
      }
    }

    var directPaths: [UUID: Set<String>] = [:]
    for (path, ids) in assignments {
      for id in ids { directPaths[id, default: []].insert(path) }
    }

    var subtreePathsCache: [UUID: Set<String>] = [:]
    var countingVisited = Set<UUID>()
    func resolvedPaths(for id: UUID) -> Set<String> {
      if let cached = subtreePathsCache[id] { return cached }
      guard countingVisited.insert(id).inserted else { return directPaths[id] ?? [] }
      var combined = directPaths[id] ?? []
      if includeSubtagItems {
        for child in childrenByParent[id] ?? [] {
          combined.formUnion(resolvedPaths(for: child.id))
        }
      }
      subtreePathsCache[id] = combined
      return combined
    }

    let expanded = Set(expandedTagIDs)
    var rows: [FlattenedTagRow] = []
    var visited: Set<UUID> = []

    func walk(parentID: UUID?, depth: Int) {
      for item in childrenByParent[parentID] ?? [] {
        guard visited.insert(item.id).inserted else { continue }
        let kids = childrenByParent[item.id] ?? []
        let hasKids = !kids.isEmpty
        let isExpanded = hasKids && (!respectingExpansion || expanded.contains(item.id))
        rows.append(FlattenedTagRow(
          tag: item, depth: depth, hasChildren: hasKids,
          isExpanded: isExpanded, itemCount: resolvedPaths(for: item.id).count))
        if isExpanded {
          walk(parentID: item.id, depth: depth + 1)
        }
      }
    }
    walk(parentID: nil, depth: 0)
    return rows
  }

  /// Remaps tags when a file or folder is renamed or moved inside Cove.
  public mutating func migratePath(
    from rawOld: String, to rawNew: String, includeDescendants: Bool = true
  ) {
    guard let oldPath = Self.validAbsolutePath(rawOld),
          let newPath = Self.validAbsolutePath(rawNew),
          oldPath != newPath
    else { return }
    let prefix = oldPath == "/" ? "/" : oldPath + "/"
    var untouched: [String: [UUID]] = [:]
    var migrated: [(String, [UUID])] = []
    untouched.reserveCapacity(assignments.count)
    for key in assignments.keys.sorted() {
      guard let ids = assignments[key], let path = Self.validAbsolutePath(key) else { continue }
      if path == oldPath {
        migrated.append((newPath, ids))
      } else if includeDescendants && path.hasPrefix(prefix) {
        let relative = String(path.dropFirst(prefix.count))
        let destination = newPath == "/" ? "/" + relative : newPath + "/" + relative
        migrated.append((Self.normalizePath(destination), ids))
      } else {
        untouched[path] = ids
      }
    }
    for (targetPath, ids) in migrated {
      untouched[targetPath] = ids
    }
    assignments = untouched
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
      var seen = Set<String>()
      entries.reserveCapacity(paths.count)
      for raw in paths {
        try Task.checkCancellation()
        guard let normalized = TagCatalog.validAbsolutePath(raw) else {
          missing.append(raw)
          continue
        }
        guard seen.insert(normalized).inserted else { continue }
        let url = URL(fileURLWithPath: normalized)
        do {
          entries.append(try FileEntry(url: url))
        } catch {
          missing.append(normalized)
        }
      }
      entries.sort { a, b in
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let nameOrder = autoreleasepool { a.name.localizedStandardCompare(b.name) }
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return autoreleasepool { a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending }
      }
      return TaggedEntriesSnapshot(entries: entries, missingPaths: missing)
    }
  }
}
