import Foundation

struct BrowserTab: Identifiable, Codable, Equatable {
  var id = UUID()
  var url: URL
  var pageTitle: String?
  var faviconURL: URL?
  var openerTabID: UUID?
  var groupID: UUID?
  var isKeepAlivePinned = false

  private enum CodingKeys: String, CodingKey {
    case id, url, pageTitle, faviconURL, openerTabID, groupID, isKeepAlivePinned
  }

  var owningGroupID: UUID { groupID ?? BrowserTabGroup.legacyID }
  var isStartPage: Bool { url == BrowserModel.homeURL }

  var domain: String {
    isStartPage ? "새 탭" : url.browserAddressParts.domain
  }

  var displayTitle: String {
    if isStartPage { return domain }
    guard isGoogleSearch, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return pageTitle ?? domain
    }
    // In a form query, + means a space; an escaped %2B still means a plus.
    components.percentEncodedQuery = components.percentEncodedQuery?
      .replacingOccurrences(of: "+", with: "%20")
    let query = components.queryItems?.first(where: { $0.name == "q" })?.value
    return query.flatMap { $0.isEmpty ? nil : $0 } ?? domain
  }

  var isGoogleSearch: Bool {
    // Match Google's actual search domains, not names such as google.example.com.
    guard url.path == "/search", var host = url.host?.lowercased() else { return false }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    let hosts: Set<String> = [
      "google.com", "google.co.kr", "google.co.jp", "google.co.uk",
      "google.com.au", "google.co.nz", "google.co.in", "google.ca",
      "google.de", "google.fr", "google.es", "google.it", "google.nl",
      "google.com.br", "google.com.mx", "google.com.tw", "google.com.hk",
      "google.com.sg", "google.ch", "google.at", "google.be", "google.pl",
      "google.se", "google.no", "google.dk", "google.fi", "google.ie",
      "google.pt", "google.co.id", "google.co.th", "google.com.tr"
    ]
    return hosts.contains(host)
  }

  var fallbackFaviconURL: URL? {
    guard !isStartPage else { return nil }
    guard var origin = URLComponents(url: url, resolvingAgainstBaseURL: false),
          ["https", "http"].contains(origin.scheme?.lowercased() ?? "") else { return nil }
    origin.path = "/favicon.ico"
    origin.query = nil
    origin.fragment = nil
    origin.user = nil
    origin.password = nil
    return origin.url
  }

  var addressParts: (prefix: String, domain: String, suffix: String) {
    if isStartPage { return ("", "새 탭", "") }
    return url.browserAddressParts
  }
}

extension BrowserTab {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    url = try container.decode(URL.self, forKey: .url)
    pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle)
    faviconURL = try container.decodeIfPresent(URL.self, forKey: .faviconURL)
    openerTabID = try container.decodeIfPresent(UUID.self, forKey: .openerTabID)
    groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
    // Sessions saved before manual keep alive have no pin flag.
    isKeepAlivePinned = try container.decodeIfPresent(Bool.self, forKey: .isKeepAlivePinned) ?? false
  }
}
