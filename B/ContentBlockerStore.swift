import Combine
import CryptoKit
import Foundation
import WebKit

@MainActor
final class ContentBlockerStore: ObservableObject {
  static let shared = ContentBlockerStore()
  private static let prefix = "browser.easyfilters.v1."
  private static let updateInterval: TimeInterval = 4 * 24 * 60 * 60
  private static let subscriptions: [(name: String, url: URL)] = [
    ("EasyList", URL(string: "https://easylist.to/easylist/easylist.txt")!),
    ("EasyPrivacy", URL(string: "https://easylist.to/easylist/easyprivacy.txt")!)
  ]

  @Published var isEnabled: Bool {
    didSet {
      guard oldValue != isEnabled else { return }
      UserDefaults.standard.set(isEnabled, forKey: "contentBlocking.enabled")
      install(replacing: compiledLists)
      if isEnabled { Task { await checkForUpdatesIfNeeded() } }
    }
  }
  @Published var automaticUpdates: Bool {
    didSet { UserDefaults.standard.set(automaticUpdates, forKey: "contentBlocking.automaticUpdates") }
  }
  @Published private(set) var isUpdating = false
  @Published private(set) var isPrepared = false
  @Published private(set) var status = "필터 준비 중…"
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var lastChecked: Date?
  @Published private(set) var statistics: [ContentFilterConverter.Statistics] = []
  @Published private(set) var ruleCount = 0
  @Published private(set) var hasRules = false
  @Published private(set) var errorMessage: String?

  nonisolated private struct SourceRecord: Codable, Sendable {
    let name: String
    let file: String
    let digest: String
    let etag: String?
    let modified: String?
  }
  nonisolated private struct ListRecord: Codable, Sendable {
    let identifier: String
    let file: String
    let count: Int
  }
  nonisolated private struct Manifest: Codable, Sendable {
    let generation: String
    var checkedAt: Date
    let updatedAt: Date
    var sources: [SourceRecord]
    let lists: [ListRecord]
    let statistics: [ContentFilterConverter.Statistics]
  }
  nonisolated private struct Download: Sendable {
    let name: String
    let text: String
    let digest: String
    let etag: String?
    let modified: String?
  }
  nonisolated private enum FilterError: LocalizedError {
    case invalidDownload(String), compilation(String), storage
    var errorDescription: String? {
      switch self {
      case .invalidDownload(let name): return "\(name) 목록을 정상적으로 내려받지 못했습니다."
      case .compilation(let message): return "WebKit 규칙 생성에 실패했습니다: \(message)"
      case .storage: return "필터를 저장할 수 없습니다."
      }
    }
  }

  private var compiledLists: [WKContentRuleList] = []
  private let controllers = NSHashTable<WKUserContentController>.weakObjects()
  private var preparation: Task<Void, Never>?
  private var manifest: Manifest?
  private let directory: URL
  private var lastAutomaticAttempt: Date?

  private init() {
    let defaults = UserDefaults.standard
    isEnabled = defaults.object(forKey: "contentBlocking.enabled") as? Bool ?? true
    automaticUpdates = defaults.object(forKey: "contentBlocking.automaticUpdates") as? Bool ?? true
    lastAutomaticAttempt = defaults.object(forKey: "contentBlocking.lastAutomaticAttempt") as? Date
    directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ContentFilters", isDirectory: true)
  }

  func register(_ controller: WKUserContentController) {
    controllers.add(controller)
    if isEnabled { for list in compiledLists { controller.add(list) } }
  }

  func prepare() async {
    if let preparation { await preparation.value; return }
    let task = Task { await restore() }
    preparation = task
    await task.value
  }

  private func restore() async {
    do {
      let directory = directory
      let saved = try await Task.detached(priority: .utility) {
        let url = directory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return Optional<Manifest>.none }
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
      }.value
      if let saved {
        var restored: [WKContentRuleList] = []
        for record in saved.lists {
          if let list = await lookup(record.identifier) {
            restored.append(list)
          } else {
            // Compiled WebKit caches can disappear after OS updates. Rebuild
            // from the last successful local JSON without requiring a network.
            let file = directory.appendingPathComponent(record.file)
            let json = try await Task.detached(priority: .utility) {
              try String(contentsOf: file, encoding: .utf8)
            }.value
            restored.append(try await compile(record.identifier, json: json))
          }
        }
        manifest = saved
        compiledLists = restored
        publish(saved)
        install(replacing: [])
      }
      status = hasRules ? "필터 사용 준비 완료" : "필터를 내려받으면 차단이 시작됩니다."
    } catch {
      errorMessage = "저장된 필터를 복원하지 못했습니다. 목록을 다시 업데이트해 주세요."
      status = "필터 복원 실패"
    }
    isPrepared = true
  }

  func checkForUpdatesIfNeeded() async {
    await prepare()
    guard isEnabled, !isUpdating else { return }
    let now = Date()
    guard lastAutomaticAttempt.map({ now.timeIntervalSince($0) > 6 * 60 * 60 }) ?? true else { return }
    // First installation is automatic even when periodic checks are disabled.
    if !hasRules || (automaticUpdates && !ProcessInfo.processInfo.isLowPowerModeEnabled
        && (lastChecked.map { now.timeIntervalSince($0) >= Self.updateInterval } ?? true)) {
      lastAutomaticAttempt = now
      UserDefaults.standard.set(now, forKey: "contentBlocking.lastAutomaticAttempt")
      await updateFilters()
    }
  }

  func updateFilters() async {
    await prepare()
    guard !isUpdating else { return }
    isUpdating = true
    errorMessage = nil
    status = "EasyList · EasyPrivacy 다운로드 중…"
    defer { isUpdating = false }
    let generation = UUID().uuidString
    let folder = directory.appendingPathComponent(generation, isDirectory: true)
    var stagedIdentifiers: [String] = []
    do {
      let previous = manifest
      // At most two downloads, using conditional requests when possible.
      async let easyList = downloadSubscription(index: 0)
      async let easyPrivacy = downloadSubscription(index: 1)
      let downloads = try await [easyList, easyPrivacy]
      let now = Date()
      if var previous, hasRules,
         downloads.allSatisfy({ item in previous.sources.contains { $0.name == item.name && $0.digest == item.digest } }) {
        previous.checkedAt = now
        previous.sources = downloads.map { item in
          let old = previous.sources.first { $0.name == item.name }!
          return SourceRecord(name: item.name, file: old.file, digest: item.digest, etag: item.etag, modified: item.modified)
        }
        try await save(previous)
        manifest = previous
        publish(previous)
        status = "이미 최신 필터입니다."
        return
      }

      status = "필터 변환 중…"
      let output = try await Task.detached(priority: .utility) {
        try ContentFilterConverter.convert(downloads.map { .init(name: $0.name, text: $0.text) })
      }.value
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var nextLists: [WKContentRuleList] = []
      var listRecords: [ListRecord] = []
      for (index, list) in output.lists.enumerated() {
        let identifier = Self.prefix + generation + "." + list.name
        stagedIdentifiers.append(identifier)
        status = "WebKit 규칙 저장 중… \(index + 1)/\(output.lists.count)"
        let compiled = try await compile(identifier, json: list.json)
        nextLists.append(compiled)
        let relativePath = generation + "/" + list.name + ".json"
        let file = directory.appendingPathComponent(relativePath)
        try await Task.detached(priority: .utility) {
          try Data(list.json.utf8).write(to: file, options: .atomic)
        }.value
        listRecords.append(ListRecord(identifier: identifier, file: relativePath, count: list.count))
      }
      let sourceDirectory = directory
      let sourceRecords = try await Task.detached(priority: .utility) {
        try downloads.map { item in
          let relative = generation + "/" + item.name + ".txt"
          try Data(item.text.utf8).write(to: sourceDirectory.appendingPathComponent(relative), options: .atomic)
          return SourceRecord(name: item.name, file: relative, digest: item.digest, etag: item.etag, modified: item.modified)
        }
      }.value
      let next = Manifest(generation: generation, checkedAt: now, updatedAt: now,
                          sources: sourceRecords, lists: listRecords, statistics: output.statistics)
      // The manifest is committed only after BOTH lists have compiled fully.
      try await save(next)
      let oldLists = compiledLists
      compiledLists = nextLists
      manifest = next
      install(replacing: oldLists)
      publish(next)
      status = "필터 업데이트 완료"
      await removeObsoleteFiles(keeping: next)
    } catch {
      // Keep the last successful generation installed and available offline.
      for identifier in stagedIdentifiers { await remove(identifier) }
      try? FileManager.default.removeItem(at: folder)
      errorMessage = error.localizedDescription
      status = hasRules ? "업데이트 실패 · 기존 필터 유지" : "필터 다운로드 또는 변환 실패"
    }
  }

  private func publish(_ saved: Manifest) {
    lastUpdated = saved.updatedAt
    lastChecked = saved.checkedAt
    statistics = saved.statistics
    ruleCount = saved.lists.reduce(0) { $0 + $1.count }
    hasRules = !compiledLists.isEmpty
  }

  private func install(replacing oldLists: [WKContentRuleList]) {
    for controller in controllers.allObjects {
      for list in oldLists { controller.remove(list) }
      if isEnabled { for list in compiledLists { controller.add(list) } }
    }
  }

  private func downloadSubscription(index: Int) async throws -> Download {
    let subscription = Self.subscriptions[index]
    let previous = manifest?.sources.first { $0.name == subscription.name }
    let directory = directory
    return try await Self.download(subscription.name, url: subscription.url, previous: previous, directory: directory)
  }

  nonisolated private static func download(_ name: String, url: URL, previous: SourceRecord?, directory: URL) async throws -> Download {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue("text/plain", forHTTPHeaderField: "Accept")
    if let previous {
      request.setValue(previous.etag, forHTTPHeaderField: "If-None-Match")
      request.setValue(previous.modified, forHTTPHeaderField: "If-Modified-Since")
    }
    var (file, response) = try await session.download(for: request)
    defer { try? FileManager.default.removeItem(at: file) }
    if (response as? HTTPURLResponse)?.statusCode == 304, let previous {
      if let data = try? Data(contentsOf: directory.appendingPathComponent(previous.file)),
         let text = String(data: data, encoding: .utf8), digest(data) == previous.digest {
        return Download(name: name, text: text, digest: previous.digest, etag: previous.etag, modified: previous.modified)
      }
      try? FileManager.default.removeItem(at: file)
      request.setValue(nil, forHTTPHeaderField: "If-None-Match")
      request.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
      (file, response) = try await session.download(for: request)
    }
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
          http.url?.scheme == "https",
          let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
          size.intValue > 1000, size.intValue <= 10 * 1024 * 1024 else { throw FilterError.invalidDownload(name) }
    let data = try Data(contentsOf: file)
    guard let text = String(data: data, encoding: .utf8),
          text.hasPrefix("[Adblock"), text.contains("! Title: " + name),
          hasEnoughFilterLines(text) else { throw FilterError.invalidDownload(name) }
    return Download(name: name, text: text, digest: digest(data), etag: http.value(forHTTPHeaderField: "ETag"),
                    modified: http.value(forHTTPHeaderField: "Last-Modified"))
  }

  // Match split(whereSeparator: \.isNewline) without materializing the whole list.
  nonisolated private static func hasEnoughFilterLines(_ text: String) -> Bool {
    var count = 0
    var atLineStart = true
    for character in text {
      if character.isNewline {
        atLineStart = true
      } else if atLineStart {
        count += 1
        if count > 1000 { return true }
        atLineStart = false
      }
    }
    return false
  }

  nonisolated private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func save(_ value: Manifest) async throws {
    let directory = directory
    try await Task.detached(priority: .utility) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var backupValues = URLResourceValues()
      backupValues.isExcludedFromBackup = true
      var filterDirectory = directory
      try? filterDirectory.setResourceValues(backupValues)
      try JSONEncoder().encode(value).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }.value
  }

  private func lookup(_ identifier: String) async -> WKContentRuleList? {
    await withCheckedContinuation { continuation in
      WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { list, _ in
        continuation.resume(returning: list)
      }
    }
  }

  private func compile(_ identifier: String, json: String) async throws -> WKContentRuleList {
    try await withCheckedThrowingContinuation { continuation in
      WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
        if let list { continuation.resume(returning: list) }
        else { continuation.resume(throwing: FilterError.compilation(error?.localizedDescription ?? "알 수 없는 오류")) }
      }
    }
  }

  private func remove(_ identifier: String) async {
    await withCheckedContinuation { continuation in
      WKContentRuleListStore.default().removeContentRuleList(forIdentifier: identifier) { _ in continuation.resume() }
    }
  }

  private func removeObsoleteFiles(keeping saved: Manifest) async {
    let identifiers: [String] = await withCheckedContinuation { continuation in
      WKContentRuleListStore.default().getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
    }
    let keep = Set(saved.lists.map(\.identifier))
    for id in identifiers where id.hasPrefix(Self.prefix) && !keep.contains(id) { await remove(id) }
    let directory = directory
    let generation = saved.generation
    await Task.detached(priority: .utility) {
      let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
      for file in files where file.lastPathComponent != generation && UUID(uuidString: file.lastPathComponent) != nil {
        try? FileManager.default.removeItem(at: file)
      }
    }.value
  }
}
