import AppKit
import CoveCore

struct MaterialIconManifest: Codable, Sendable {
  let source: String
  let version: String
  let license: String
  let defaultFile: String
  let defaultFolder: String
  let fileNames: [String: String]
  let fileExtensions: [String: String]
  let folderNames: [String: String]
  let lightFileNames: [String: String]
  let lightFileExtensions: [String: String]
  let lightFolderNames: [String: String]

  /// Resolve a Material Icon Theme icon ID using file/folder names and multi-dot extensions.
  func iconName(fileName: String, isDirectory: Bool, isLight: Bool) -> String {
    let lowered = fileName.lowercased()
    if isDirectory {
      if isLight, let light = lightFolderNames[lowered] { return light }
      if let matched = folderNames[lowered] { return matched }
      return defaultFolder
    }
    if isLight, let light = lightFileNames[lowered] { return light }
    if let matched = fileNames[lowered] { return matched }
    // Check compound extensions from longest to shortest (e.g. "spec.ts" before "ts"),
    // ignoring a leading dot on dotfiles such as ".gitignore".
    var searchStart = lowered.startIndex
    if lowered.hasPrefix("."), searchStart < lowered.endIndex {
      searchStart = lowered.index(after: searchStart)
    }
    while searchStart < lowered.endIndex,
          let dot = lowered[searchStart...].firstIndex(of: ".") {
      let extStart = lowered.index(after: dot)
      if extStart < lowered.endIndex {
        let candidate = String(lowered[extStart...])
        if isLight, let light = lightFileExtensions[candidate] { return light }
        if let matched = fileExtensions[candidate] { return matched }
      }
      searchStart = extStart
    }
    return defaultFile
  }

  var referencedIconIDs: Set<String> {
    var ids: Set<String> = [defaultFile, defaultFolder]
    for map in [fileNames, fileExtensions, folderNames,
                lightFileNames, lightFileExtensions, lightFolderNames] {
      ids.formUnion(map.values)
    }
    return ids
  }
}

@MainActor final class MaterialIconTheme {
  static let shared = MaterialIconTheme()

  let directoryURL: URL?
  let manifest: MaterialIconManifest?
  private var cache: [String: NSImage] = [:]

  init(bundle: Bundle = LocalizedText.resources) {
    let dir = bundle.url(forResource: "MaterialIcons", withExtension: nil)
    directoryURL = dir
    if let url = dir?.appendingPathComponent("manifest.json"),
       let data = try? Data(contentsOf: url),
       let decoded = try? JSONDecoder().decode(MaterialIconManifest.self, from: data) {
      manifest = decoded
    } else {
      manifest = nil
    }
  }

  func iconName(for entry: FileEntry, isLight: Bool) -> String? {
    // Keep native macOS bundle icons for application packages.
    if entry.isDirectory && entry.fileExtension == "app" { return nil }
    guard let manifest else { return nil }
    let id = manifest.iconName(fileName: entry.name, isDirectory: entry.isDirectory, isLight: isLight)
    // Let macOS supply the default folder icon, including Finder custom icons.
    if entry.isDirectory && id == manifest.defaultFolder { return nil }
    return id
  }

  func image(named id: String) -> NSImage? {
    if let cached = cache[id] { return cached }
    guard let url = directoryURL?.appendingPathComponent("icons", isDirectory: true)
      .appendingPathComponent(id + ".png"),
      let image = NSImage(contentsOf: url) else { return nil }
    cache[id] = image
    return image
  }

  func icon(for entry: FileEntry, isLight: Bool) -> NSImage {
    if let id = iconName(for: entry, isLight: isLight), let image = image(named: id) {
      return image
    }
    return NSWorkspace.shared.icon(forFile: entry.url.path)
  }

  func icon(for entry: FileEntry, appearance: NSAppearance?) -> NSImage {
    let resolved = appearance ?? NSApp?.effectiveAppearance
    let isLight = resolved?.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
    return icon(for: entry, isLight: isLight)
  }
}
