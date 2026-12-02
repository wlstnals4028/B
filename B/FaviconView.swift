import Combine
import ImageIO
import SwiftUI
import UIKit

// Icon requests stay within the page's origin, including scheme and port.
// This policy is also used when accepting icons discovered by WebKit.
nonisolated enum FaviconPolicy {
  private struct Origin: Equatable {
    let scheme: String
    let host: String
    let port: Int
  }

  static func permittedURL(_ candidate: URL, pageURL: URL) -> URL? {
    guard let pageOrigin = origin(of: pageURL), origin(of: candidate) == pageOrigin,
          var components = URLComponents(url: candidate.absoluteURL, resolvingAgainstBaseURL: false) else { return nil }
    components.fragment = nil
    return components.url
  }

  static func fallbackURL(for pageURL: URL) -> URL? {
    guard origin(of: pageURL) != nil,
          var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else { return nil }
    components.path = "/favicon.ico"
    components.query = nil
    components.fragment = nil
    return components.url
  }

  private static func origin(of url: URL) -> Origin? {
    guard let components = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: false),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host?.lowercased(), !host.isEmpty,
          components.user == nil, components.password == nil else { return nil }
    let port = components.port ?? (scheme == "https" ? 443 : 80)
    guard (1...65535).contains(port) else { return nil }
    return Origin(scheme: scheme, host: host, port: port)
  }
}

// Cancelable FIFO permits bound downloads across every origin without blocking a thread.
private actor FaviconDownloadGate {
  static let shared = FaviconDownloadGate(limit: 4)
  private let limit: Int
  private var active = 0
  private var queue: [UUID] = []
  private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

  init(limit: Int) { self.limit = limit }

  func acquire() async -> Bool {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else {
          continuation.resume(returning: false)
          return
        }
        if active < limit {
          active += 1
          continuation.resume(returning: true)
        } else {
          queue.append(id)
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }

  func release() {
    if !queue.isEmpty {
      let id = queue.removeFirst()
      waiters.removeValue(forKey: id)?.resume(returning: true)
    } else {
      active -= 1
    }
  }

  private func cancel(_ id: UUID) {
    guard let continuation = waiters.removeValue(forKey: id) else { return }
    queue.removeAll { $0 == id }
    continuation.resume(returning: false)
  }
}

nonisolated private final class FaviconSessionDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    guard let original = task.originalRequest?.url, let destination = request.url,
          FaviconPolicy.permittedURL(destination, pageURL: original) != nil else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
      completionHandler(.performDefaultHandling, nil)
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }
}

@MainActor
final class FaviconStore: ObservableObject {
  static let shared = FaviconStore()

  private final class CachedIcon {
    let image: UIImage?
    let expiresAt: Date

    init(_ image: UIImage?) {
      self.image = image
      expiresAt = Date().addingTimeInterval(image == nil ? 60 : 24 * 60 * 60)
    }
  }

  private struct Request {
    let id: UUID
    let task: Task<UIImage?, Never>
  }

  private let cache = NSCache<NSURL, CachedIcon>()
  private var requests: [URL: Request] = [:]
  private var generation = 0
  private let session: URLSession

  private init() {
    cache.countLimit = 64
    cache.totalCostLimit = 2 * 1024 * 1024
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 8
    configuration.timeoutIntervalForResource = 12
    configuration.httpMaximumConnectionsPerHost = 2
    session = URLSession(configuration: configuration, delegate: FaviconSessionDelegate(), delegateQueue: nil)
  }

  func image(for candidate: URL, pageURL: URL) async -> UIImage? {
    guard !Task.isCancelled, let url = FaviconPolicy.permittedURL(candidate, pageURL: pageURL) else { return nil }
    if let cached = cache.object(forKey: url as NSURL) {
      if cached.expiresAt > Date() { return cached.image }
      cache.removeObject(forKey: url as NSURL)
    }
    if let request = requests[url] {
      let image = await request.task.value
      return Task.isCancelled ? nil : image
    }

    let requestID = UUID()
    let generation = generation
    let session = session
    let task = Task { [weak self] () -> UIImage? in
      let thumbnail = await Self.download(url, session: session)
      guard let self, !Task.isCancelled, self.generation == generation,
            self.requests[url]?.id == requestID else { return nil }
      let image = thumbnail.map { UIImage(cgImage: $0) }
      self.cache.setObject(CachedIcon(image), forKey: url as NSURL, cost: image == nil ? 1 : 64 * 64 * 4)
      self.requests[url] = nil
      return image
    }
    requests[url] = Request(id: requestID, task: task)
    let image = await task.value
    return Task.isCancelled ? nil : image
  }

  func clear() {
    generation += 1
    for request in requests.values { request.task.cancel() }
    requests.removeAll()
    cache.removeAllObjects()
    // No observable revision: a memory warning must not restart visible requests.
  }

  func releaseMemory() { clear() }

  var memoryGeneration: Int { generation }

  @concurrent private static func download(_ url: URL, session: URLSession) async -> CGImage? {
    guard await FaviconDownloadGate.shared.acquire() else { return nil }
    let image = await downloadWithPermit(url, session: session)
    await FaviconDownloadGate.shared.release()
    return image
  }

  @concurrent private static func downloadWithPermit(_ url: URL, session: URLSession) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    do {
      let (bytes, response) = try await session.bytes(from: url)
      defer { bytes.task.cancel() }
      guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
            let responseURL = response.url,
            FaviconPolicy.permittedURL(responseURL, pageURL: url) != nil,
            response.expectedContentLength <= 512 * 1024 else { return nil }
      var data = Data()
      if response.expectedContentLength > 0 {
        data.reserveCapacity(Int(response.expectedContentLength))
      }
      for try await byte in bytes {
        guard data.count < 512 * 1024, !Task.isCancelled else { return nil }
        data.append(byte)
      }
      guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 64,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    } catch {
      return nil
    }
  }
}

struct FaviconView: View {
  let tab: BrowserTab
  @ObservedObject private var store = FaviconStore.shared
  @State private var image: UIImage?

  private var primaryURL: URL? {
    tab.faviconURL.flatMap { FaviconPolicy.permittedURL($0, pageURL: tab.url) }
      ?? FaviconPolicy.fallbackURL(for: tab.url)
  }

  private var requestID: String {
    "\(tab.url.absoluteString)|\(primaryURL?.absoluteString ?? "")"
  }

  var body: some View {
    Group {
      if let image {
        Image(uiImage: image).resizable().scaledToFit()
      } else {
        Image(systemName: tab.isStartPage ? "star" : "globe")
          .resizable().scaledToFit().foregroundStyle(.secondary)
      }
    }
    .frame(width: 22, height: 22)
    .accessibilityHidden(true)
    .task(id: requestID) {
      let generation = store.memoryGeneration
      image = nil
      let primary = primaryURL
      if let primary {
        let result = await store.image(for: primary, pageURL: tab.url)
        guard !Task.isCancelled, generation == store.memoryGeneration else { return }
        if let result { image = result; return }
      }
      if let fallback = FaviconPolicy.fallbackURL(for: tab.url), fallback != primary {
        let result = await store.image(for: fallback, pageURL: tab.url)
        guard !Task.isCancelled, generation == store.memoryGeneration else { return }
        image = result
      }
    }
  }
}
