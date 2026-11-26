import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test @MainActor func materialIconAssetsAndLicenseAreBundledAndComplete() throws {
  let theme = MaterialIconTheme()
  let directory = try #require(theme.directoryURL)
  let manifest = try #require(theme.manifest)
  #expect(manifest.source == "material-icon-theme")
  #expect(manifest.license == "MIT")

  let licenseURL = directory.appendingPathComponent("LICENSE")
  let licenseText = try String(contentsOf: licenseURL, encoding: .utf8)
  #expect(licenseText.contains("The MIT License (MIT)"))
  #expect(licenseText.contains("Material Extensions"))

  let iconsDir = directory.appendingPathComponent("icons", isDirectory: true)
  let referenced = manifest.referencedIconIDs
  #expect(referenced.count >= 800)
  for id in referenced {
    let png = iconsDir.appendingPathComponent(id + ".png")
    #expect(FileManager.default.fileExists(atPath: png.path), "Missing icon PNG: \(id)")
  }

  for sample in [manifest.defaultFile, manifest.defaultFolder, "swift", "image", "folder-src", "bun_light"] {
    let image = try #require(theme.image(named: sample))
    #expect(image.size.width > 0 && image.size.height > 0)
  }
}

@Test @MainActor func materialIconManifestResolvesFilesFoldersCompoundExtensionsAndAppearance() throws {
  let manifest = try #require(MaterialIconTheme().manifest)

  // File names (case-insensitive)
  #expect(manifest.iconName(fileName: "package.json", isDirectory: false, isLight: false) == "nodejs")
  #expect(manifest.iconName(fileName: "Dockerfile", isDirectory: false, isLight: false) == "docker")
  #expect(manifest.iconName(fileName: ".gitignore", isDirectory: false, isLight: false) == "git")
  #expect(manifest.iconName(fileName: "README.md", isDirectory: false, isLight: false) == "readme")
  #expect(manifest.iconName(fileName: "Makefile", isDirectory: false, isLight: false) == "makefile")

  // Compound extensions take precedence over shorter extensions
  #expect(manifest.iconName(fileName: "types.d.ts", isDirectory: false, isLight: false) == "typescript-def")
  #expect(manifest.iconName(fileName: "app.spec.ts", isDirectory: false, isLight: false) == "test-ts")
  #expect(manifest.iconName(fileName: "main.ts", isDirectory: false, isLight: false) == "typescript")

  // Extensions including photo/RAW/video/XMP and fallback
  #expect(manifest.iconName(fileName: "Package.swift", isDirectory: false, isLight: false) == "swift")
  #expect(manifest.iconName(fileName: "DSC00001.ARW", isDirectory: false, isLight: false) == "image")
  #expect(manifest.iconName(fileName: "photo.JPG", isDirectory: false, isLight: false) == "image")
  #expect(manifest.iconName(fileName: "clip.MP4", isDirectory: false, isLight: false) == "video")
  #expect(manifest.iconName(fileName: "DSC00001.xmp", isDirectory: false, isLight: false) == "xml")
  #expect(manifest.iconName(fileName: "unknown.coveext", isDirectory: false, isLight: false) == "file")

  // Folder names and fallback
  #expect(manifest.iconName(fileName: "Sources", isDirectory: true, isLight: false) == "folder-src")
  #expect(manifest.iconName(fileName: "Tests", isDirectory: true, isLight: false) == "folder-test")
  #expect(manifest.iconName(fileName: "docs", isDirectory: true, isLight: false) == "folder-docs")
  #expect(manifest.iconName(fileName: "scripts", isDirectory: true, isLight: false) == "folder-scripts")
  #expect(manifest.iconName(fileName: "images", isDirectory: true, isLight: false) == "folder-images")
  #expect(manifest.iconName(fileName: "video", isDirectory: true, isLight: false) == "folder-video")
  #expect(manifest.iconName(fileName: "export", isDirectory: true, isLight: false) == "folder-export")
  #expect(manifest.iconName(fileName: "CustomEventFolder", isDirectory: true, isLight: false) == "folder")

  // Light appearance overrides
  #expect(manifest.iconName(fileName: ".bun-version", isDirectory: false, isLight: true) == "bun_light")
  #expect(manifest.iconName(fileName: ".bun-version", isDirectory: false, isLight: false) == "bun")
  #expect(manifest.iconName(fileName: "poster.ai", isDirectory: false, isLight: true) == "adobe-illustrator_light")
  #expect(manifest.iconName(fileName: "-idea", isDirectory: true, isLight: true) == "folder-intellij_light")
}

@Test @MainActor func materialIconHandlesAppBundlesSymlinksAndPreservesPhotoThumbnails() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-icon-test-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let appBundle = root.appendingPathComponent("Demo.app", isDirectory: true)
  try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
  let danglingLink = root.appendingPathComponent("broken.swift")
  try FileManager.default.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: "/nonexistent/cove-target")
  let photo = root.appendingPathComponent("sample.jpg")
  try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: photo)

  let theme = MaterialIconTheme()
  let appEntry = try FileEntry(url: appBundle)
  let linkEntry = try FileEntry(url: danglingLink)
  let photoEntry = try FileEntry(url: photo)

  // Application packages keep native macOS icons; dangling symlinks resolve by name without following targets.
  #expect(theme.iconName(for: appEntry, isLight: true) == nil)
  #expect(theme.iconName(for: linkEntry, isLight: false) == "swift")
  #expect(theme.iconName(for: photoEntry, isLight: false) == "image")

  // Photo thumbnail support remains enabled alongside Material Icon fallback.
  #expect(ThumbnailPipeline.supports(photoEntry))
  let view = ThumbnailImageView()
  view.configure(photoEntry, automaticallyLoad: false)
  #expect(view.image != nil)
}

@Test @MainActor func ordinaryFoldersUseNativeIconsAndNamedFoldersKeepMaterialIcons() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-folder-icon-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }

  let ordinary = root.appendingPathComponent("261115 fromis_9 Tokyo", isDirectory: true)
  let named = root.appendingPathComponent("idea", isDirectory: true)
  for url in [ordinary, named] {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  let theme = MaterialIconTheme()
  let ordinaryEntry = try FileEntry(url: ordinary)
  let namedEntry = try FileEntry(url: named)
  for isLight in [true, false] {
    #expect(theme.iconName(for: ordinaryEntry, isLight: isLight) == nil)
    let icon = theme.icon(for: ordinaryEntry, isLight: isLight)
    #expect(icon.tiffRepresentation == NSWorkspace.shared.icon(forFile: ordinary.path).tiffRepresentation)
  }
  #expect(theme.icon(for: namedEntry, isLight: true) === theme.image(named: "folder-intellij_light"))
  #expect(theme.icon(for: namedEntry, isLight: false) === theme.image(named: "folder-intellij"))

  let customIcon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
    NSColor.systemOrange.setFill()
    rect.fill()
    return true
  }
  let nativeDefault = NSWorkspace.shared.icon(forFile: ordinary.path).tiffRepresentation
  try #require(NSWorkspace.shared.setIcon(customIcon, forFile: ordinary.path))
  let nativeCustom = try #require(NSWorkspace.shared.icon(forFile: ordinary.path).tiffRepresentation)
  #expect(nativeCustom != nativeDefault)
  #expect(theme.icon(for: ordinaryEntry, isLight: true).tiffRepresentation == nativeCustom)
}

@Test @MainActor func photoThumbnailReplacesMaterialFallbackWhileNonPhotosKeepMaterialIcon() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-thumb-render-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  // Synthesize a valid 40x20 PNG so ThumbnailPipeline produces a real non-square thumbnail distinct from 128x128 icon.
  let bitmap = try #require(NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  NSColor.systemOrange.setFill()
  NSRect(x: 0, y: 0, width: 40, height: 20).fill()
  NSGraphicsContext.restoreGraphicsState()
  let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
  let photoURL = root.appendingPathComponent("wide_sample.png")
  try pngData.write(to: photoURL)

  let swiftURL = root.appendingPathComponent("Main.swift")
  try Data("print(1)\n".utf8).write(to: swiftURL)

  let photoEntry = try FileEntry(url: photoURL)
  let swiftEntry = try FileEntry(url: swiftURL)

  let loaded: NSImage? = await withCheckedContinuation { continuation in
    ThumbnailPipeline.shared.request(photoEntry, pixels: 96, urgent: true) { image in
      continuation.resume(returning: image)
    }
  }
  let thumbnail = try #require(loaded)
  #expect(thumbnail.size.width > thumbnail.size.height)

  let swiftIcon = MaterialIconTheme.shared.icon(for: swiftEntry, isLight: false)
  #expect(swiftIcon === MaterialIconTheme.shared.image(named: "swift"))
}
