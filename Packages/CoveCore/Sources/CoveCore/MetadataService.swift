import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor MetadataService: MetadataReading, ThumbnailProviding {
  public init() {}
  private static func isRegularNonSymlink(_ url: URL) -> Bool {
    guard let values = try? URL(fileURLWithPath: url.path).resourceValues(
      forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return false }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }
  public func metadata(at url: URL) throws -> PhotoMetadata {
    try Task.checkCancellation()
    guard
      Self.isRegularNonSymlink(url),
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
    let rawDate = (exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let date = rawDate.flatMap { $0.isEmpty ? nil : $0 }
    add("撮影日時（EXIF）", date)
    add("カメラ", tiff[kCGImagePropertyTIFFModel as String])
    add("レンズ", exif[kCGImagePropertyExifLensModel as String])
    add("焦点距離 (mm)", Self.formatDecimal(exif[kCGImagePropertyExifFocalLength as String], maxFractionDigits: 1))
    add("F値", Self.formatDecimal(exif[kCGImagePropertyExifFNumber as String], maxFractionDigits: 1))
    if let exposure = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
      exposure.isFinite && exposure > 0
    {
      add("シャッター", Self.formatExposure(exposure))
    }
    if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], !iso.isEmpty {
      add("ISO", iso.map(\.stringValue).joined(separator: ", "))
    }
    add("露出補正 (EV)", Self.formatDecimal(exif[kCGImagePropertyExifExposureBiasValue as String], maxFractionDigits: 1, signed: true))
    if let w = p[kCGImagePropertyPixelWidth as String] as? Int,
      let h = p[kCGImagePropertyPixelHeight as String] as? Int
    {
      add("画像サイズ", "\(w) × \(h)")
      add("画素数", String(format: "%.1f MP", Double(w) * Double(h) / 1_000_000))
    }
    if let type = CGImageSourceGetType(source) { add("画像形式", type as String) }
    if date == nil { fields.append(MetadataField("撮影日時（EXIF）", "記録なし / 未対応")) }
    return PhotoMetadata(fields: fields, captureDate: date)
  }
  static func formatDecimal(_ raw: Any?, maxFractionDigits: Int = 1, signed: Bool = false) -> String? {
    guard let number = raw as? NSNumber else { return raw.map { String(describing: $0) } }
    let value = number.doubleValue
    guard value.isFinite else { return nil }
    let scale = pow(10.0, Double(maxFractionDigits))
    let scaled = value * scale
    let rounded: Double
    if scaled.isFinite {
      rounded = scaled.rounded() / scale
    } else {
      rounded = value
    }
    guard rounded.isFinite else { return nil }
    if rounded == 0 { return "0" }
    let absValue = abs(rounded)
    let prefix = rounded < 0 ? "-" : (signed ? "+" : "")
    if absValue == absValue.rounded(), let integer = Int(exactly: absValue) {
      return prefix + String(integer)
    }
    var formatted = String(format: "%.\(maxFractionDigits)f", absValue)
    while formatted.contains(".") && formatted.hasSuffix("0") { formatted.removeLast() }
    if formatted.hasSuffix(".") { formatted.removeLast() }
    return prefix + formatted
  }
  static func formatExposure(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds > 0 else { return "0 s" }
    if seconds <= 0.5 {
      let reciprocal = (1 / seconds).rounded()
      if reciprocal.isFinite, let denominator = Int(exactly: reciprocal), denominator >= 1 {
        return "1/\(denominator) s"
      }
      return String(format: "%.2g s", seconds)
    }
    return (formatDecimal(seconds, maxFractionDigits: 2) ?? String(format: "%.2g", seconds)) + " s"
  }
  /// RAW paths never permit creation from a full image. Missing embedded previews return nil.
  public func thumbnailPNG(at url: URL, maxPixelSize: Int = 512) throws -> Data? {
    try Task.checkCancellation()
    guard (32...2048).contains(maxPixelSize) else {
      throw CoveError.unsupported("サムネイルサイズは32〜2048pxです。")
    }
    guard
      Self.isRegularNonSymlink(url),
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
    let sourceType = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
    let raw = FileKindFilter.rawExtensions.contains(url.pathExtension.lowercased())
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
