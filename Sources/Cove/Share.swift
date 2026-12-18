import AppKit
import CoveCore

/// Payload carried by Share submenu items so clicking invokes the resolved `NSSharingService`
/// with the exact file URLs selected when the menu opened.
@MainActor final class ShareMenuActionPayload: NSObject {
  let service: NSSharingService
  let urls: [URL]

  init(service: NSSharingService, urls: [URL]) {
    self.service = service
    self.urls = urls
  }
}

/// Resolves macOS sharing services for local file URLs without relying on the deprecated
/// `NSSharingService.sharingServices(forItems:)`, guaranteeing AirDrop (`.sendViaAirDrop`)
/// is always available whenever `canPerform(withItems:)` succeeds.
@MainActor enum ShareServiceResolver {
  /// Ordered built-in services exposed directly in Cove's Share submenu.
  /// AirDrop is always first; additional system & third-party extensions are reachable via
  /// `NSSharingServicePicker` ("Other…").
  static let directServiceNames: [NSSharingService.Name] = [
    .sendViaAirDrop,
    .composeEmail,
    .composeMessage,
    .addToIPhoto,
  ]

  /// Normalizes local file URLs for sharing: keeps only `file://` URLs, excludes Trash items,
  /// standardizes paths, and removes duplicates while preserving order.
  static func normalizedFileURLs(from urls: [URL], isShowingTrash: Bool = false) -> [URL] {
    guard !isShowingTrash else { return [] }
    var seen = Set<String>()
    var result: [URL] = []
    result.reserveCapacity(urls.count)
    for url in urls {
      guard url.isFileURL else { continue }
      let standardized = URL(fileURLWithPath: url.standardizedFileURL.path)
      guard !DirectoryService.isPathInTrash(standardized) else { continue }
      if seen.insert(standardized.path).inserted {
        result.append(standardized)
      }
    }
    return result
  }

  /// Extracts normalized local file URLs from arbitrary `NSSharingServicePicker` items.
  static func fileURLs(from items: [Any]) -> [URL] {
    let urls: [URL] = items.compactMap { item in
      if let url = item as? URL { return url }
      if let nsurl = item as? NSURL { return nsurl as URL }
      return nil
    }
    return normalizedFileURLs(from: urls)
  }

  /// Bridges file URLs to `[NSURL]` for AppKit sharing APIs.
  static func nsURLItems(from urls: [URL]) -> [NSURL] {
    normalizedFileURLs(from: urls).map { $0 as NSURL }
  }

  /// Returns the AirDrop sharing service if it can perform on `urls`.
  static func airDropService(
    for urls: [URL],
    serviceProvider: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) }
  ) -> NSSharingService? {
    let items = nsURLItems(from: urls)
    guard !items.isEmpty,
          let service = serviceProvider(.sendViaAirDrop),
          service.canPerform(withItems: items)
    else { return nil }
    return service
  }

  /// Fast menu-validation check for AirDrop availability. Samples up to 32 URLs when the
  /// selection is very large so menu opening remains responsive on the main thread.
  static func canPerformAirDrop(
    for urls: [URL],
    serviceProvider: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) }
  ) -> Bool {
    let normalized = normalizedFileURLs(from: urls)
    guard !normalized.isEmpty else { return false }
    let sample = normalized.count <= 32 ? normalized : Array(normalized.prefix(32))
    return airDropService(for: sample, serviceProvider: serviceProvider) != nil
  }

  /// Returns performable direct sharing services in deterministic order with AirDrop first.
  static func directServices(
    for urls: [URL],
    serviceProvider: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) }
  ) -> [NSSharingService] {
    let items = nsURLItems(from: urls)
    guard !items.isEmpty else { return [] }
    var services: [NSSharingService] = []
    for name in directServiceNames {
      guard let service = serviceProvider(name), service.canPerform(withItems: items) else { continue }
      if !services.contains(where: { isSameService($0, service) }) {
        services.append(service)
      }
    }
    return services
  }

  /// Ensures AirDrop is present at the top of `NSSharingServicePicker`'s proposed services
  /// whenever `.sendViaAirDrop` can perform on the items.
  static func mergedPickerServices(
    proposed: [NSSharingService],
    for items: [Any],
    serviceProvider: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) }
  ) -> [NSSharingService] {
    let urls = fileURLs(from: items)
    let nsItems: [Any] = urls.isEmpty ? items : (urls as [NSURL])
    guard !nsItems.isEmpty,
          let airDrop = serviceProvider(.sendViaAirDrop),
          airDrop.canPerform(withItems: nsItems)
    else { return proposed }
    if proposed.contains(where: { isAirDrop($0, reference: airDrop) }) {
      return proposed
    }
    return [airDrop] + proposed
  }

  static func isAirDrop(
    _ service: NSSharingService,
    reference: NSSharingService? = NSSharingService(named: .sendViaAirDrop)
  ) -> Bool {
    if let reference, isSameService(service, reference) { return true }
    return service.title.localizedCaseInsensitiveCompare("AirDrop") == .orderedSame
      || service.menuItemTitle.localizedCaseInsensitiveCompare("AirDrop") == .orderedSame
  }

  static func isSameService(_ lhs: NSSharingService, _ rhs: NSSharingService) -> Bool {
    lhs === rhs || lhs.isEqual(rhs)
  }

  static func displayTitle(for service: NSSharingService) -> String {
    if !service.menuItemTitle.isEmpty { return service.menuItemTitle }
    return service.title
  }

  static func menuIcon(for service: NSSharingService) -> NSImage {
    let icon = (service.image.copy() as? NSImage) ?? service.image
    icon.size = NSSize(width: 16, height: 16)
    return icon
  }

  static func airDropMenuIcon() -> NSImage? {
    if let service = NSSharingService(named: .sendViaAirDrop) {
      return menuIcon(for: service)
    }
    let fallback = NSImage(systemSymbolName: "airplayaudio", accessibilityDescription: "AirDrop")
    fallback?.size = NSSize(width: 16, height: 16)
    return fallback
  }

  /// Populates a Share submenu with direct services (AirDrop first) and an "Other…" picker entry.
  static func populateShareMenu(
    _ menu: NSMenu,
    urls: [URL],
    target: AnyObject?,
    serviceAction: Selector,
    pickerAction: Selector,
    serviceProvider: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) }
  ) {
    menu.removeAllItems()
    let normalized = normalizedFileURLs(from: urls)
    guard !normalized.isEmpty else {
      let empty = NSMenuItem(title: L("項目を選択"), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.addItem(empty)
      return
    }
    let services = directServices(for: normalized, serviceProvider: serviceProvider)
    for service in services {
      let item = NSMenuItem(title: displayTitle(for: service), action: serviceAction, keyEquivalent: "")
      item.target = target
      item.image = menuIcon(for: service)
      item.representedObject = ShareMenuActionPayload(service: service, urls: normalized)
      menu.addItem(item)
    }
    if !services.isEmpty {
      menu.addItem(.separator())
    }
    let more = NSMenuItem(title: L("その他…"), action: pickerAction, keyEquivalent: "")
    more.target = target
    menu.addItem(more)
  }

  static func isUserCancellation(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    let nsError = error as NSError
    return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
  }
}

/// Retains active sharing pickers/services and bridges `NSSharingServicePickerDelegate`
/// and `NSSharingServiceDelegate` callbacks back to `BrowserWindowController`.
@MainActor final class ShareCoordinator: NSObject, @preconcurrency NSSharingServicePickerDelegate,
  NSSharingServiceDelegate
{
  weak var owner: BrowserWindowController?
  private var activePicker: NSSharingServicePicker?
  private var activeService: NSSharingService?
  var onPerformService: ((NSSharingService, [NSURL]) -> Void)?

  init(owner: BrowserWindowController? = nil) {
    self.owner = owner
  }

  @discardableResult
  func presentPicker(for urls: [URL], relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge = .minY) -> Bool {
    let items = ShareServiceResolver.nsURLItems(from: urls)
    guard !items.isEmpty else { return false }
    let picker = NSSharingServicePicker(items: items)
    picker.delegate = self
    activePicker = picker
    picker.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    return true
  }

  @discardableResult
  func performAirDrop(for urls: [URL]) -> Bool {
    guard let service = ShareServiceResolver.airDropService(for: urls) else {
      owner?.status(L("AirDropはこの項目では利用できません"))
      NSSound.beep()
      return false
    }
    return perform(service: service, with: urls)
  }

  @discardableResult
  func perform(service: NSSharingService, with urls: [URL]) -> Bool {
    let items = ShareServiceResolver.nsURLItems(from: urls)
    guard !items.isEmpty, service.canPerform(withItems: items) else {
      owner?.status(L("共有できる項目がありません"))
      NSSound.beep()
      return false
    }
    service.delegate = self
    activeService = service
    if let onPerformService {
      onPerformService(service, items)
    } else {
      service.perform(withItems: items)
    }
    return true
  }

  // MARK: - NSSharingServicePickerDelegate

  func sharingServicePicker(
    _ sharingServicePicker: NSSharingServicePicker,
    sharingServicesForItems items: [Any],
    proposedSharingServices proposedServices: [NSSharingService]
  ) -> [NSSharingService] {
    ShareServiceResolver.mergedPickerServices(proposed: proposedServices, for: items)
  }

  func sharingServicePicker(
    _ sharingServicePicker: NSSharingServicePicker,
    delegateFor sharingService: NSSharingService
  ) -> (any NSSharingServiceDelegate)? {
    self
  }

  func sharingServicePicker(
    _ sharingServicePicker: NSSharingServicePicker,
    didChoose service: NSSharingService?
  ) {
    if activePicker === sharingServicePicker {
      activePicker = nil
    }
    if let service {
      activeService = service
    }
  }

  // MARK: - NSSharingServiceDelegate

  func sharingService(
    _ sharingService: NSSharingService,
    sourceWindowForShareItems items: [Any],
    sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
  ) -> NSWindow? {
    owner?.window
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    if activeService === sharingService { activeService = nil }
    owner?.status(
      ShareServiceResolver.isAirDrop(sharingService) ? L("AirDropで共有しました") : L("共有しました"))
  }

  func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
    if activeService === sharingService { activeService = nil }
    guard !ShareServiceResolver.isUserCancellation(error) else { return }
    owner?.showError(error)
  }
}

/// Populates the Share submenu for both the File menu and per-pane right-click context menus.
@MainActor final class ShareMenuDelegate: NSObject, NSMenuDelegate {
  weak var owner: BrowserWindowController?
  weak var pane: PaneController?

  init(owner: BrowserWindowController? = nil, pane: PaneController? = nil) {
    self.owner = owner
    self.pane = pane
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    let targetOwner = pane?.owner ?? owner
    let targetPane = pane ?? targetOwner?.activePane
    guard let targetOwner, let targetPane else {
      menu.removeAllItems()
      return
    }
    let urls: [URL]
    if pane != nil || targetOwner.window?.isKeyWindow == true {
      urls = ShareServiceResolver.normalizedFileURLs(
        from: targetPane.topLevelSelection.map(\.url),
        isShowingTrash: targetPane.isShowingTrash)
    } else {
      urls = []
    }
    ShareServiceResolver.populateShareMenu(
      menu,
      urls: urls,
      target: targetOwner,
      serviceAction: #selector(BrowserWindowController.performSharingServiceFromMenu(_:)),
      pickerAction: #selector(BrowserWindowController.shareSelected(_:)))
  }
}

extension BrowserWindowController {
  var shareableSelectionURLs: [URL] {
    ShareServiceResolver.normalizedFileURLs(
      from: activePane.topLevelSelection.map(\.url),
      isShowingTrash: activePane.isShowingTrash)
  }

  func sharePickerAnchor(for sender: Any?) -> (view: NSView, rect: NSRect)? {
    if let view = sender as? NSView, view.window === window {
      return (view, view.bounds)
    }
    let pane = activePane
    if pane.viewMode == .list {
      let table = pane.table
      if let row = table.selectedRowIndexes.first {
        let rowRect = table.rect(ofRow: row)
        let visible = rowRect.intersection(table.visibleRect)
        if !visible.isEmpty {
          return (table, visible)
        }
      }
      let fallback = NSRect(x: table.visibleRect.midX, y: table.visibleRect.midY, width: 1, height: 1)
      return (table, fallback)
    }
    let grid = pane.grid
    if let first = grid.selectionIndexPaths.sorted().first,
       let attrs = grid.layoutAttributesForItem(at: first) {
      let visible = attrs.frame.intersection(grid.visibleRect)
      if !visible.isEmpty {
        return (grid, visible)
      }
    }
    let fallback = NSRect(x: grid.visibleRect.midX, y: grid.visibleRect.midY, width: 1, height: 1)
    return (grid, fallback)
  }

  @objc func shareSelected(_ sender: Any?) {
    let urls = shareableSelectionURLs
    guard !urls.isEmpty, let anchor = sharePickerAnchor(for: sender) else {
      NSSound.beep()
      return
    }
    let rect = anchor.rect
    let view = anchor.view
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          _ = self.shareCoordinator.presentPicker(for: urls, relativeTo: rect, of: view, preferredEdge: .minY)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    _ = shareCoordinator.presentPicker(for: urls, relativeTo: rect, of: view, preferredEdge: .minY)
  }

  @objc func shareSelectedViaAirDrop(_ sender: Any?) {
    let urls = shareableSelectionURLs
    guard !urls.isEmpty else {
      NSSound.beep()
      return
    }
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          _ = self.shareCoordinator.performAirDrop(for: urls)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    _ = shareCoordinator.performAirDrop(for: urls)
  }

  @objc func performSharingServiceFromMenu(_ sender: NSMenuItem) {
    guard let payload = sender.representedObject as? ShareMenuActionPayload else { return }
    let urls = payload.urls
    let service = payload.service
    guard !urls.isEmpty else { return }
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          _ = self.shareCoordinator.perform(service: service, with: urls)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    _ = shareCoordinator.perform(service: service, with: urls)
  }
}
