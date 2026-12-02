import Foundation
import WebKit

@MainActor
enum WebsiteDataRemoval {
  static func clearWebsiteData(for id: UUID?) async {
    await withCheckedContinuation { continuation in
      // init(forIdentifier:) returns an autoreleased object. Keep it out of
      // the caller's async frame and drain the pool before removing its store.
      // The completion handler must not capture the store itself.
      autoreleasepool {
        let store = id.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
          continuation.resume()
        }
      }
    }
  }

  static func removeStore(for id: UUID) async throws {
    try await removeWhenUnused {
      try await WKWebsiteDataStore.remove(forIdentifier: id)
    }
  }

  static func removeWhenUnused(
    operation: () async throws -> Void,
    wait: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
  ) async throws {
    let delays: [UInt64] = [50, 100, 200, 400, 800, 1_600]
    for (index, milliseconds) in delays.enumerated() {
      // Yield even before the first attempt: SwiftUI must detach the old view,
      // and WebKit must finish its removal callback/network-session teardown.
      try await wait(milliseconds * 1_000_000)
      try Task.checkCancellation()
      do {
        try await operation()
        return
      } catch {
        guard isStoreInUse(error), index < delays.count - 1 else { throw error }
      }
    }
  }

  nonisolated static func isStoreInUse(_ error: Error) -> Bool {
    let error = error as NSError
    // WebKit reports both busy cases as WKErrorUnknown in this API-specific
    // domain; the code alone would also retry permanent disk/identifier errors.
    guard error.domain == "WKWebSiteDataStore" else { return false }
    return error.localizedDescription == "Data store is in use"
      || error.localizedDescription == "Data store is in use (by network process)"
  }
}
