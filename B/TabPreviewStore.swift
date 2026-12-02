import Combine
import UIKit
import WebKit

/// Small memory snapshots backed by bounded, local image files.
@MainActor
final class TabPreviewStore: ObservableObject {
  @Published private(set) var image: UIImage?
  private var requestedTab: BrowserTab?
  private let images = NSCache<NSUUID, Entry>()
  private let disk: TabPreviewDiskCache
  private var diskRead: DispatchWorkItem?
  private var diskReadToken = UUID()
  private var pending: [UUID: (token: UUID, url: URL)] = [:]

  private final class Entry {
    let image: UIImage
    let url: URL
    let capturedAt: TimeInterval
    init(image: UIImage, url: URL, capturedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
      self.image = image
      self.url = url
      self.capturedAt = capturedAt
    }
  }

  init() {
    let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("TabPreviews", isDirectory: true)
    disk = TabPreviewDiskCache(directory: directory)
    images.countLimit = 12
    images.totalCostLimit = 12 * 1024 * 1024
  }

  func show(_ tab: BrowserTab?) {
    cancelDiskRead()
    requestedTab = tab
    guard let tab else { image = nil; return }
    if let entry = images.object(forKey: tab.id as NSUUID), entry.url == tab.url {
      image = entry.image
    } else {
      image = nil
      let token = diskReadToken
      diskRead = disk.load(id: tab.id, url: tab.url) { [weak self] result in
        DispatchQueue.main.async {
          guard let self, self.diskReadToken == token,
                self.requestedTab?.id == tab.id, self.requestedTab?.url == tab.url,
                let result else { return }
          let restored = UIImage(cgImage: result)
          self.images.setObject(Entry(image: restored, url: tab.url, capturedAt: 0),
                                forKey: tab.id as NSUUID, cost: result.bytesPerRow * result.height)
          self.image = restored
          self.diskRead = nil
        }
      }
    }
  }

  func endPresentation() {
    // Keep the last frame through the menu's removal transition. Clearing it
    // immediately would flash the placeholder while the real page appears.
    requestedTab = nil
    cancelDiskRead()
  }

  func capture(_ view: WKWebView, tab: BrowserTab) {
    guard pending[tab.id] == nil, view.window != nil, !view.isLoading,
          view.bounds.width > 0, view.bounds.height > 0, view.url == tab.url else { return }
    if let entry = images.object(forKey: tab.id as NSUUID), entry.url == tab.url,
       ProcessInfo.processInfo.systemUptime - entry.capturedAt < 0.5 { return }
    let token = UUID()
    pending[tab.id] = (token, tab.url)
    let configuration = WKSnapshotConfiguration()
    configuration.rect = view.bounds
    // snapshotWidth is in points; account for screen scale to bound pixel cost.
    let pixelWidth: CGFloat = ProcessInfo.processInfo.isLowPowerModeEnabled ? 280 : 400
    configuration.snapshotWidth = NSNumber(value: Double(min(view.bounds.width, pixelWidth / max(1, view.traitCollection.displayScale))))
    configuration.afterScreenUpdates = false
    view.takeSnapshot(with: configuration) { [weak self, weak view] image, _ in
      guard let self, self.pending[tab.id]?.token == token else { return }
      self.pending.removeValue(forKey: tab.id)
      guard let image, view?.url == tab.url, let cgImage = image.cgImage else { return }
      let cost = cgImage.bytesPerRow * cgImage.height
      guard cost <= 2 * 1024 * 1024 else { return }
      self.images.setObject(Entry(image: image, url: tab.url), forKey: tab.id as NSUUID, cost: cost)
      self.disk.save(cgImage, id: tab.id, url: tab.url)
      if self.requestedTab?.id == tab.id, self.requestedTab?.url == tab.url {
        self.cancelDiskRead()
        self.image = image
      }
    }
  }

  func invalidate(_ id: UUID, navigatingTo url: URL) {
    disk.invalidate(id, navigatingTo: url)
    if pending[id]?.url != url { pending.removeValue(forKey: id) }
    if images.object(forKey: id as NSUUID)?.url != url { images.removeObject(forKey: id as NSUUID) }
    if var tab = requestedTab, tab.id == id {
      tab.url = url
      show(tab)
    }
  }

  func remove(_ id: UUID) {
    disk.remove(id)
    pending.removeValue(forKey: id)
    images.removeObject(forKey: id as NSUUID)
    if requestedTab?.id == id {
      cancelDiskRead()
      image = nil
    }
  }

  func releaseMemory(keepingDisplayedImage: Bool = true) {
    cancelDiskRead()
    pending.removeAll()
    images.removeAllObjects()
    if !keepingDisplayedImage || requestedTab == nil { image = nil }
  }

  func resumePresentation() {
    if let tab = requestedTab { show(tab) }
  }

  func retainOnly(_ ids: Set<UUID>) { disk.retainOnly(ids) }

  func clear() {
    releaseMemory(keepingDisplayedImage: false)
    disk.clear()
  }

  private func cancelDiskRead() {
    diskRead?.cancel()
    diskRead = nil
    diskReadToken = UUID()
  }
}
