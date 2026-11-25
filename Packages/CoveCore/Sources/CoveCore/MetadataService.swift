import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor MetadataService: MetadataReading, ThumbnailProviding {
  public init() {}
  public func metadata(at url: URL) throws -> PhotoMetadata {
    try Task.checkCancellation()
    guard
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let p = CGImageSourceCopyPropertiesAtIndex(
        source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [String: Any]
    else {
      return PhotoMetadata(fields: [MetadataField("メタデータ", "ImageIOで取得できません")], captureDate: nil)
    }
    let exif = p[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    var fields: [MetadataField] = []
    func add(_ label: String, _ value: Any?) {
      if let value { fields.append(MetadataField(label, String(describing: value))) }
    }
    let date = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
    add("撮影日時（EXIF）", date)
    add("カメラ", tiff[kCGImagePropertyTIFFModel as String])
    add("レンズ", exif[kCGImagePropertyExifLensModel as String])
    add("焦点距離 (mm)", exif[kCGImagePropertyExifFocalLength as String])
    add("F値", exif[kCGImagePropertyExifFNumber as String])
    if let exposure = exif[kCGImagePropertyExifExposureTime as String] as? Double {
      add(
        "シャッター",
        exposure > 0 && exposure < 1 ? "1/\(Int((1 / exposure).rounded())) s" : "\(exposure) s")
    }
    if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber] {
      add("ISO", iso.map(\.stringValue).joined(separator: ", "))
    }
    add("露出補正 (EV)", exif[kCGImagePropertyExifExposureBiasValue as String])
    if let w = p[kCGImagePropertyPixelWidth as String] as? Int,
      let h = p[kCGImagePropertyPixelHeight as String] as? Int
    {
      add("画像サイズ", "\(w) × \(h)")
      add("画素数", String(format: "%.1f MP", Double(w * h) / 1_000_000))
    }
    if let type = CGImageSourceGetType(source) { add("画像形式", type as String) }
    if date == nil { fields.append(MetadataField("撮影日時（EXIF）", "記録なし / 未対応")) }
    return PhotoMetadata(fields: fields, captureDate: date)
  }
  /// RAW paths never permit creation from a full image. Missing embedded previews return nil.
  public func thumbnailPNG(at url: URL, maxPixelSize: Int = 512) throws -> Data? {
    try Task.checkCancellation()
    guard (32...2048).contains(maxPixelSize) else {
      throw CoveError.unsupported("サムネイルサイズは32〜2048pxです。")
    }
    guard
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
    let sourceType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
    let raw = ["arw", "cr2", "cr3", "dng", "raf", "nef"].contains(url.pathExtension.lowercased())
      || sourceType?.conforms(to: .rawImage) == true
    var options: [CFString: Any] = [
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCache: false,
    ]
    options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = !raw
    options[kCGImageSourceCreateThumbnailFromImageAlways] = false
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }
    let output = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? output as Data : nil
  }
}
