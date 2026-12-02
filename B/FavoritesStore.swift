import Combine
import Foundation

struct BrowserFavorite: Identifiable, Codable, Equatable {
  var id = UUID()
  var title: String
  var url: URL

  var domain: String {
    url.browserAddressParts.domain
  }

  var displayTitle: String {
    // Older favorites stored the Punycode domain as their default title.
    guard title.range(of: "xn--", options: .caseInsensitive) != nil, let host = url.host,
          title == (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) else { return title }
    return domain
  }

  var monogram: String {
    String(displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
  }
}

@MainActor
final class FavoritesStore: ObservableObject {
  static let shared = FavoritesStore()
  private static let savedKey = "browser.favorites.v1"
  @Published private(set) var favorites: [BrowserFavorite]

  private init() {
    let saved = UserDefaults.standard.data(forKey: Self.savedKey)
      .flatMap { try? JSONDecoder().decode([BrowserFavorite].self, from: $0) } ?? []
    var seenIDs = Set<UUID>()
    var seenURLs = Set<String>()
    favorites = saved.compactMap { favorite in
      guard let url = Self.normalizedURL(from: favorite.url.absoluteString),
            seenIDs.insert(favorite.id).inserted,
            seenURLs.insert(url.absoluteString).inserted else { return nil }
      return BrowserFavorite(id: favorite.id, title: Self.resolvedTitle(favorite.title, for: url), url: url)
    }
  }

  func favorite(for url: URL) -> BrowserFavorite? {
    guard let normalized = Self.normalizedURL(from: url.absoluteString) else { return nil }
    return favorites.first { $0.url == normalized }
  }

  func contains(url: URL) -> Bool { favorite(for: url) != nil }

  @discardableResult
  func add(url: URL, title: String) -> BrowserFavorite? {
    guard let url = Self.normalizedURL(from: url.absoluteString) else { return nil }
    if let existing = favorite(for: url) { return existing }
    let favorite = BrowserFavorite(title: Self.resolvedTitle(title, for: url), url: url)
    favorites.append(favorite)
    save()
    return favorite
  }

  func update(id: UUID, url: URL, title: String) {
    guard let url = Self.normalizedURL(from: url.absoluteString),
          let index = favorites.firstIndex(where: { $0.id == id }),
          !favorites.contains(where: { $0.id != id && $0.url == url }) else { return }
    favorites[index].url = url
    favorites[index].title = Self.resolvedTitle(title, for: url)
    save()
  }

  func remove(id: UUID) {
    favorites.removeAll { $0.id == id }
    save()
  }

  /// Favorites are addresses, so plain search text never becomes a search request.
  static func normalizedURL(from text: String) -> URL? {
    guard let address = BrowserAddress(text) else { return nil }
    let host = address.encodedHost.lowercased()
    // A manually entered single word is usually a search, not a favorite address.
    guard address.hasScheme || host.contains(".") || host.contains(":") || host == "localhost" else { return nil }
    var components = address.components
    components.scheme = components.scheme?.lowercased()
    components.encodedHost = host
    if components.percentEncodedPath.isEmpty { components.path = "/" }
    return components.url
  }

  private static func resolvedTitle(_ title: String, for url: URL) -> String {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard title.isEmpty else { return title }
    return url.browserAddressParts.domain
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(favorites) else { return }
    UserDefaults.standard.set(data, forKey: Self.savedKey)
  }
}
