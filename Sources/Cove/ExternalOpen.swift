import AppKit
import Carbon
import CoveCore

struct ExternalOpenRequest {
  var urls: [URL]
  var revealing = false
}

extension BrowserWindowController {
  func enqueueExternalOpen(_ request: ExternalOpenRequest) {
    guard !request.urls.isEmpty else { return }
    externalOpenQueue.append(request)
    processExternalOpens()
  }
  func processExternalOpens() {
    guard !busy, !externalOpening, !externalOpenQueue.isEmpty else { return }
    let request = externalOpenQueue.removeFirst()
    externalOpening = true
    Task { [weak self] in
      guard let self else { return }
      defer { externalOpening = false; processExternalOpens() }
      do {
        let locations = try await DirectoryService().openLocations(for: request.urls, revealing: request.revealing)
        if busy { externalOpenQueue.insert(request, at: 0); return }
        for location in locations { activePane.openLocation(location) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(activePane.fileView)
        saveState()
      } catch { showError(error) }
    }
  }
}

@MainActor enum FileViewerEvents {
  static func urls(from descriptor: NSAppleEventDescriptor) -> [URL] {
    if descriptor.descriptorType == typeAEList {
      guard descriptor.numberOfItems > 0 else { return [] }
      return (1...descriptor.numberOfItems).flatMap { index in
        descriptor.atIndex(index).map { urls(from: $0) } ?? []
      }
    }
    guard [typeFileURL, typeAlias, typeFSRef].contains(descriptor.descriptorType) else { return [] }
    if descriptor.descriptorType == typeFileURL {
      guard let raw = String(data: descriptor.data, encoding: .utf8),
        URL(string: raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0")))?.isFileURL == true else { return [] }
    }
    guard let url = descriptor.fileURLValue, url.isFileURL else { return [] }
    return [url]
  }
}
