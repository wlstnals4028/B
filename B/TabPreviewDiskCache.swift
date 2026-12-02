import Foundation
import ImageIO

/// All file access and image compression/decoding run on one utility queue.
nonisolated final class TabPreviewDiskCache: @unchecked Sendable {
  private let directory: URL
  private let queue = DispatchQueue(label: "browser.tab-preview-files", qos: .utility)
  private let maximumCount: Int
  private let maximumBytes: Int
  private let maximumFileBytes = 768 * 1024

  private struct Archive: Codable {
    var version = 1
    var url: URL
    var jpeg: Data
  }

  init(directory: URL, maximumCount: Int = 100, maximumBytes: Int = 32 * 1024 * 1024) {
    self.directory = directory
    self.maximumCount = maximumCount
    self.maximumBytes = maximumBytes
  }

  func save(_ image: CGImage, id: UUID, url: URL) {
    queue.async { [self] in
      autoreleasepool {
        guard image.width * image.height <= 500_000 else { return }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Archive(url: url, jpeg: jpeg as Data)),
              data.count <= maximumFileBytes else { return }
        do {
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          var folder = directory
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try folder.setResourceValues(values)
          var options: Data.WritingOptions = [.atomic]
          #if os(iOS)
          options.insert(.completeFileProtectionUntilFirstUserAuthentication)
          #endif
          try data.write(to: file(id), options: options)
          prune()
        } catch {
          // Disk pressure/protected data can temporarily prevent a write.
          // The in-memory preview and the previous atomic file remain usable.
        }
      }
    }
  }

  @discardableResult
  func load(id: UUID, url: URL, completion: @escaping @Sendable (CGImage?) -> Void) -> DispatchWorkItem {
    let work = DispatchWorkItem { [self] in
      autoreleasepool {
        guard let archive = read(id), archive.url == url,
              let source = CGImageSourceCreateWithData(archive.jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, width <= 1600, height > 0, height <= 1600,
              width * height <= 500_000,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
          completion(nil)
          return
        }
        // Least recently viewed images are discarded first when the disk cap is reached.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file(id).path)
        completion(image)
      }
    }
    queue.async(execute: work)
    return work
  }

  func invalidate(_ id: UUID, navigatingTo url: URL) {
    queue.async { [self] in
      if let archive = read(id), archive.url != url { try? FileManager.default.removeItem(at: file(id)) }
    }
  }

  func remove(_ id: UUID) {
    queue.async { [self] in try? FileManager.default.removeItem(at: file(id)) }
  }

  func clear() {
    // Ordered after any queued save, so a late write cannot resurrect deleted history.
    queue.async { [self] in try? FileManager.default.removeItem(at: directory) }
  }

  func retainOnly(_ ids: Set<UUID>) {
    queue.async { [self] in
      for url in files() {
        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
        if !ids.contains(id) { try? FileManager.default.removeItem(at: url) }
      }
      prune()
    }
  }

  private func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".preview") }

  private func read(_ id: UUID) -> Archive? {
    guard let size = try? file(id).resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size <= maximumFileBytes,
          let data = try? Data(contentsOf: file(id)),
          let archive = try? PropertyListDecoder().decode(Archive.self, from: data), archive.version == 1 else { return nil }
    return archive
  }

  private func files() -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]))?
      .filter { $0.pathExtension == "preview" } ?? []
  }

  private func prune() {
    let entries = files().compactMap { url -> (URL, Int, Date)? in
      guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
      return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
    }.sorted { $0.2 > $1.2 }
    var bytes = 0
    for (index, entry) in entries.enumerated() {
      bytes += entry.1
      if index >= maximumCount || bytes > maximumBytes { try? FileManager.default.removeItem(at: entry.0) }
    }
  }
}
