import ArgumentParser
import CoveCore
import Foundation

@main struct CoveCLI: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "cove-files", abstract: "Coveの読み取り専用ファイルツール",
    subcommands: [List.self, Stats.self, Metadata.self, Hash.self, Thumbnail.self])
  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "フォルダ一覧（JSON）")
    @Argument var path: String = "."
    @Flag(name: .shortAndLong) var all = false
    @Option var search: String = ""
    @Flag var regex = false
    mutating func run() async throws {
      let service = DirectoryService()
      let entries = try await service.entries(at: url(path), includingHidden: all)
      emit(try await service.search(in: entries, query: search, regularExpression: regex))
    }
  }
  struct Stats: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "フォルダ容量・形式別統計（symlinkは追跡しない）")
    @Argument var path: String = "."
    mutating func run() async throws {
      emit(try await DirectoryService().statistics(at: url(path)))
    }
  }
  struct Metadata: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "ImageIO EXIF（撮影日と作成日は区別）")
    @Argument var path: String
    mutating func run() async throws { emit(try await MetadataService().metadata(at: url(path))) }
  }
  struct Hash: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "通常ファイルのSHA-256")
    @Argument var path: String
    mutating func run() async throws {
      let location = url(path)
      let digest = try await Task.detached { try FileIntegrity.sha256(at: location) }.value
      print(digest)
    }
  }
  struct Thumbnail: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "サムネイルPoC。RAWは埋め込み画像のみ。出力の上書き禁止")
    @Argument var path: String
    @Option var output: String
    @Option var pixels: Int = 512
    mutating func run() async throws {
      guard let data = try await MetadataService().thumbnailPNG(at: url(path), maxPixelSize: pixels)
      else { throw ValidationError("取得可能なサムネイルがありません（RAWフルデコードは行いません）。") }
      try data.write(to: url(output), options: .withoutOverwriting)
      print("\(data.count) bytes → \(output)")
    }
  }
}
private func url(_ path: String) -> URL {
  URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL
}
private func emit<T: Encodable>(_ value: T) {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  encoder.dateEncodingStrategy = .iso8601
  do { print(String(decoding: try encoder.encode(value), as: UTF8.self)) } catch {
    fputs("JSON encoding failed\n", stderr)
  }
}
