import Foundation

extension DirectoryService {
  /// Enumerate one directory only; never walk links or decode file contents.
  public func completePath(_ rawInput: String, relativeTo base: URL) throws -> [String] {
    try Task.checkCancellation()
    let noNewlines = rawInput.trimmingCharacters(in: .newlines)
    if noNewlines.trimmingCharacters(in: .whitespaces) == "~" { return ["~/"] }
    let strippedLeading = String(noNewlines.drop(while: { $0 == " " || $0 == "\t" }))
    let input =
      (strippedLeading.hasPrefix("/") || strippedLeading.hasPrefix("~/"))
      ? strippedLeading : noNewlines
    let prefix: String
    let fragment: String
    if let slash = input.lastIndex(of: "/") {
      prefix = String(input[...slash])
      fragment = String(input[input.index(after: slash)...])
    } else {
      prefix = ""
      fragment = input
    }
    let expanded = NSString(string: prefix.isEmpty ? "." : prefix).expandingTildeInPath
    let parent = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded, isDirectory: true)
      : base.appendingPathComponent(expanded, isDirectory: true)
    let children = try FileManager.default.contentsOfDirectory(at: parent,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
    var names: [String] = []
    for child in children {
      try Task.checkCancellation()
      let name = child.lastPathComponent
      guard fragment.hasPrefix(".") || !name.hasPrefix("."),
        name.range(of: fragment, options: [.anchored, .caseInsensitive]) != nil || fragment.isEmpty,
        let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        values.isDirectory == true, values.isSymbolicLink != true else { continue }
      names.append(name)
    }
    return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { prefix + $0 + "/" }
  }
}
