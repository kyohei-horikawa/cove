import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CoveCore

private func writeThumbnailFixture(_ url: URL, red: CGFloat) throws {
  let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8,
    bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(CGColor(red: red, green: 0.2, blue: 1 - red, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 128, height: 96))
  let image = try #require(context.makeImage())
  let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  #expect(CGImageDestinationFinalize(destination))
}

@Test func thumbnailDiskCacheInvalidatesAndKeepsSourceUntouched() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = f.root.appendingPathComponent("写真 日本語.jpg")
  let cacheDirectory = f.root.appendingPathComponent("cache")
  try writeThumbnailFixture(source, red: 1)
  let original = try Data(contentsOf: source)
  let cache = ThumbnailCache(directory: cacheDirectory)
  let first = try #require(try await cache.thumbnailPNG(at: source, maxPixelSize: 64))
  let imageSource = try #require(CGImageSourceCreateWithData(first as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
  #expect(image.width <= 64 && image.height <= 64)
  #expect(try Data(contentsOf: source) == original)
  let restarted = ThumbnailCache(directory: cacheDirectory)
  #expect(try await restarted.thumbnailPNG(at: source, maxPixelSize: 64) == first)
  try writeThumbnailFixture(source, red: 0)
  try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: source.path)
  let second = try #require(try await cache.thumbnailPNG(at: source, maxPixelSize: 64))
  #expect(second != first)
}

@Test func thumbnailCacheBoundsAndUnsupportedInputs() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let a = f.root.appendingPathComponent("a.jpg")
  let b = f.root.appendingPathComponent("b.jpg")
  let raw = f.root.appendingPathComponent("no-embedded.ARW")
  let link = f.root.appendingPathComponent("link.jpg")
  try writeThumbnailFixture(a, red: 1)
  try writeThumbnailFixture(b, red: 0)
  try Data("Unsupported RAW without an embedded preview".utf8).write(to: raw)
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
  let directory = f.root.appendingPathComponent("cache")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  let unrelated = try f.write("cache/keep.png", "Not a Cove cache entry")
  let protectedData = try Data(contentsOf: unrelated)
  let cache = ThumbnailCache(directory: directory, byteLimit: 1024 * 1024, entryLimit: 1)
  #expect(try await cache.thumbnailPNG(at: a, maxPixelSize: 64) != nil)
  #expect(try await cache.thumbnailPNG(at: b, maxPixelSize: 64) != nil)
  #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
  #expect(try Data(contentsOf: unrelated) == protectedData)
  #expect(try await cache.thumbnailPNG(at: link, maxPixelSize: 64) == nil)
  // Unsupported RAW input must keep its placeholder rather than fail the whole directory.
  #expect(try await cache.thumbnailPNG(at: raw, maxPixelSize: 64) == nil)
  let tinyDirectory = f.root.appendingPathComponent("tiny-cache")
  let tiny = ThumbnailCache(directory: tinyDirectory, byteLimit: 1)
  #expect(try await tiny.thumbnailPNG(at: a, maxPixelSize: 64) != nil)
  #expect(try FileManager.default.contentsOfDirectory(atPath: tinyDirectory.path).isEmpty)
  await #expect(throws: (any Error).self) {
    try await cache.thumbnailPNG(at: a, maxPixelSize: 4096)
  }
}
