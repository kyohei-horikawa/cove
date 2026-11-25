import Foundation
import Testing
@testable import Cove

@Test func languagesResolveAndFallbackWithoutChangingPreferences() {
  #expect(AppLanguage.system.resolved(preferred: ["ja-JP", "en-US"]) == "ja")
  #expect(AppLanguage.system.resolved(preferred: ["en-US", "ja-JP"]) == "en")
  #expect(AppLanguage.system.resolved(preferred: ["fr-FR"]) == "en")
  #expect(AppLanguage.japanese.resolved(preferred: ["en"]) == "ja")
  #expect(AppLanguage.english.resolved(preferred: ["ja"]) == "en")
  #expect(LocalizedText.text("お気に入り", language: "en") == "Favorites")
  #expect(LocalizedText.text("お気に入り", language: "ja") == "お気に入り")
  #expect(LocalizedText.text("ペイン %@", language: "en", arguments: ["2"]) == "Pane 2")
  let path = "/写真/100% selected"
  #expect(LocalizedText.text("同名の項目が存在します。上書きしません: %@", language: "en", arguments: [path]).hasSuffix(path))
  #expect(LocalizedText.text("Untranslated custom value", language: "en") == "Untranslated custom value")
}

@Test func translationKeysAndSubstitutionCountsMatch() throws {
  func strings(_ language: String) throws -> [String: String] {
    let url = try #require(LocalizedText.resources.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
    let data = try Data(contentsOf: url)
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
  }
  let japanese = try strings("ja"), english = try strings("en")
  #expect(Set(japanese.keys) == Set(english.keys))
  #expect(english.count >= 250)
  for (key, translated) in english {
    #expect(!translated.isEmpty)
    #expect(key.components(separatedBy: "%@").count == translated.components(separatedBy: "%@").count)
  }

  // Ensure every literal L("...") call in Sources/Cove/ is translated in both Japanese and English.
  let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let sourcesDir = repoRoot.appendingPathComponent("Sources/Cove", isDirectory: true)
  let swiftFiles = try FileManager.default.contentsOfDirectory(at: sourcesDir, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "swift" }
  let regex = try NSRegularExpression(pattern: #"\bL\("((?:\\.|[^"\\])*)""#)
  var missing: [String] = []
  for file in swiftFiles {
    let text = try String(contentsOf: file, encoding: .utf8)
    let range = NSRange(text.startIndex..., in: text)
    for match in regex.matches(in: text, range: range) {
      guard let capture = Range(match.range(at: 1), in: text) else { continue }
      let raw = String(text[capture])
        .replacingOccurrences(of: "\\n", with: "\n")
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\\\", with: "\\")
      if japanese[raw] == nil || english[raw] == nil {
        missing.append("\(file.lastPathComponent): \(raw)")
      }
    }
  }
  #expect(missing.isEmpty, "Missing translations: \(missing)")
}
