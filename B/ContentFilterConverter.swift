import Foundation

// Conversion only runs when filter lists change. Page requests are evaluated
// by WebKit's compiled rule lists, not by Swift or injected JavaScript.
nonisolated enum ContentFilterConverter {
  struct Source: Sendable {
    let name: String
    let text: String
  }

  struct Statistics: Codable, Sendable {
    let name: String
    var version: String = ""
    var total = 0
    var converted = 0
    var skipped = 0
  }

  struct Output: Sendable {
    var lists: [EncodedList]
    var statistics: [Statistics]
  }

  struct EncodedList: Sendable {
    let name: String
    let json: String
    let count: Int
  }

  struct Trigger: Codable, Hashable, Sendable {
    var urlFilter: String
    var caseSensitive: Bool = false
    var resources: [String]?
    var loadTypes: [String]?
    var loadContext: [String]?
    var ifDomains: [String]?
    var unlessDomains: [String]?
    var ifTopURLs: [String]?

    enum CodingKeys: String, CodingKey {
      case urlFilter = "url-filter", caseSensitive = "url-filter-is-case-sensitive"
      case resources = "resource-type", loadTypes = "load-type", loadContext = "load-context"
      case ifDomains = "if-domain", unlessDomains = "unless-domain", ifTopURLs = "if-top-url"
    }
  }

  struct Action: Codable, Hashable, Sendable {
    var type: String
    var selector: String?
  }

  struct Rule: Codable, Hashable, Sendable {
    var trigger: Trigger
    var action: Action
  }

  private struct Cosmetic {
    var selector: String
    var included: [String]
    var excluded: [String]
    var source: Int
  }

  private struct Network {
    var rules: [Rule]
    var isException: Bool
    var genericHide = false
    var allHide = false
    var networkException = false
  }

  enum ConversionError: LocalizedError {
    case empty, tooManyExceptions
    var errorDescription: String? {
      switch self {
      case .empty: return "변환할 수 있는 필터가 없습니다."
      case .tooManyExceptions: return "필터의 예외 규칙 수가 지원 범위를 넘었습니다."
      }
    }
  }

  static func convert(_ sources: [Source]) throws -> Output {
    var statistics = sources.map { Statistics(name: $0.name) }
    var blocks: [Rule] = []
    var exceptions: [Rule] = []
    var genericExceptions: [Rule] = []
    var specificExceptions: [Rule] = []
    var cosmetics: [Cosmetic] = []
    var cosmeticExceptions: [String: [Cosmetic]] = [:]
    var disabled = Set<String>()

    // badfilter applies regardless of the order in which subscriptions appear.
    for source in sources {
      for raw in source.text.split(whereSeparator: \.isNewline) {
        let line = String(raw).trimmingCharacters(in: .whitespaces)
        if !line.hasPrefix("!"), let dollar = line.lastIndex(of: "$") {
          let options = line[line.index(after: dollar)...].split(separator: ",").map(String.init)
          if options.contains("badfilter") { disabled.insert(canonical(line)) }
        }
      }
    }

    for (sourceIndex, source) in sources.enumerated() {
      for raw in source.text.split(whereSeparator: \.isNewline) {
        let line = String(raw).trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("! Version:") {
          statistics[sourceIndex].version = String(line.dropFirst(10)).trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("[") else { continue }
        statistics[sourceIndex].total += 1
        if disabled.contains(canonical(line)) {
          statistics[sourceIndex].skipped += 1
          continue
        }
        if let range = line.range(of: "#@#") {
          if let rule = cosmetic(line, marker: range, source: sourceIndex) {
            cosmeticExceptions[rule.selector, default: []].append(rule)
            statistics[sourceIndex].converted += 1
          } else { statistics[sourceIndex].skipped += 1 }
        } else if let range = line.range(of: "##") {
          if let rule = cosmetic(line, marker: range, source: sourceIndex) {
            cosmetics.append(rule)
          } else { statistics[sourceIndex].skipped += 1 }
        } else if line.contains("#?#") || line.contains("#$") || line.contains("#%") {
          statistics[sourceIndex].skipped += 1
        } else if let network = network(line) {
          if network.genericHide { genericExceptions += network.rules }
          if network.allHide { specificExceptions += network.rules }
          if !network.genericHide || network.networkException {
            if network.isException { exceptions += network.rules }
            else { blocks += network.rules }
          }
          statistics[sourceIndex].converted += 1
        } else {
          statistics[sourceIndex].skipped += 1
        }
      }
    }

    var genericCSS: [Rule] = []
    var specificCSS: [Rule] = []
    for var rule in cosmetics {
      var unrepresentable = false
      for exception in cosmeticExceptions[rule.selector] ?? [] {
        // A global exception cancels this selector everywhere. Complicated
        // inverse exceptions are conservatively omitted along with the hide rule.
        if exception.included.isEmpty || !exception.excluded.isEmpty {
          unrepresentable = true
          break
        }
        rule.excluded += exception.included
      }
      if unrepresentable {
        statistics[rule.source].skipped += 1
        continue
      }
      rule.excluded = Array(Set(rule.excluded)).sorted()
      if rule.included.isEmpty {
        var trigger = Trigger(urlFilter: ".*")
        if !rule.excluded.isEmpty { trigger.unlessDomains = rule.excluded.map { "*" + $0 } }
        genericCSS.append(Rule(trigger: trigger, action: Action(type: "css-display-none", selector: rule.selector)))
      } else {
        // WKContentRuleList cannot combine if-domain and unless-domain.
        // Drop only positive domains overlapping an exclusion, never widen them.
        let allowed = rule.included.filter { domain in
          !rule.excluded.contains(where: { overlaps(domain, $0) })
        }
        guard !allowed.isEmpty else {
          statistics[rule.source].skipped += 1
          continue
        }
        let trigger = Trigger(urlFilter: ".*", ifDomains: allowed.map { "*" + $0 })
        specificCSS.append(Rule(trigger: trigger, action: Action(type: "css-display-none", selector: rule.selector)))
      }
      statistics[rule.source].converted += 1
    }

    var lists: [EncodedList] = []
    // All network exceptions from BOTH subscriptions are appended to EVERY
    // chunk: ignore-previous-rules cannot affect a different WKContentRuleList.
    lists += try encodeChunks(name: "network", blocks: unique(blocks), exceptions: unique(exceptions))
    lists += try encodeChunks(name: "generic-hide", blocks: groupCSS(genericCSS), exceptions: unique(genericExceptions))
    lists += try encodeChunks(name: "site-hide", blocks: groupCSS(specificCSS), exceptions: unique(specificExceptions))
    guard !lists.isEmpty else { throw ConversionError.empty }
    return Output(lists: lists, statistics: statistics)
  }

  private static func network(_ original: String) -> Network? {
    let isException = original.hasPrefix("@@")
    let line = isException ? String(original.dropFirst(2)) : original
    let pieces = line.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
    let pattern = String(pieces[0])
    let options = pieces.count > 1 ? pieces[1].split(separator: ",").map(String.init) : []
    guard let regex = urlFilter(pattern) else { return nil }
    var trigger = Trigger(urlFilter: regex)
    var positives = Set<String>()
    var negatives = Set<String>()
    var hasPositiveTypes = false
    var pageException = false
    var genericHide = false
    var elementHide = false
    for option in options {
      let inverse = option.hasPrefix("~")
      let key = inverse ? String(option.dropFirst()) : option
      if let types = resourceTypes[key] {
        if !inverse { hasPositiveTypes = true }
        if inverse { negatives.formUnion(types) } else { positives.formUnion(types) }
        if key == "document", isException, !inverse { pageException = true }
      } else if option == "third-party" || option == "~third-party" {
        trigger.loadTypes = [option == "third-party" ? "third-party" : "first-party"]
      } else if option == "match-case" {
        trigger.caseSensitive = true
      } else if option.hasPrefix("domain=") {
        guard let domains = domains(String(option.dropFirst(7)), separator: "|") else { return nil }
        guard domains.included.isEmpty || domains.excluded.isEmpty else { return nil }
        if !domains.included.isEmpty { trigger.ifDomains = domains.included.map { "*" + $0 } }
        if !domains.excluded.isEmpty { trigger.unlessDomains = domains.excluded.map { "*" + $0 } }
      } else if isException, option == "generichide" {
        genericHide = true
      } else if isException, option == "elemhide" {
        elementHide = true
      } else {
        // Never discard an unknown modifier and accidentally broaden a rule.
        return nil
      }
    }
    if pageException || genericHide || elementHide {
      guard isException, trigger.ifDomains == nil, trigger.unlessDomains == nil,
            trigger.loadTypes == nil else { return nil }
      let pageTrigger = Trigger(urlFilter: ".*", ifTopURLs: [regex])
      let rule = Rule(trigger: pageTrigger, action: Action(type: "ignore-previous-rules"))
      return Network(rules: [rule], isException: true,
                     genericHide: true, allHide: pageException || elementHide, networkException: pageException)
    }
    // WebKit's `other` includes ping; excluding ping from that union cannot
    // be expressed without changing the meaning of the filter.
    if negatives.contains("ping"), !hasPositiveTypes || positives.contains("other") { return nil }
    var resources = hasPositiveTypes ? positives : defaultResources
    resources.subtract(negatives)
    guard !resources.isEmpty else { return nil }
    let action = Action(type: isException ? "ignore-previous-rules" : "block")
    trigger.resources = resources.sorted()
    let rules = [Rule(trigger: trigger, action: action)]
    return Network(rules: rules, isException: isException)
  }

  private static let resourceTypes: [String: Set<String>] = [
    "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"],
    "font": ["font"], "media": ["media"], "xmlhttprequest": ["fetch"],
    "websocket": ["websocket"], "ping": ["ping"], "other": ["other"],
    "subdocument": ["child-document"], "document": ["top-document"], "popup": ["popup"],
    // Plug-in content has no corresponding resource type on iOS.
    "object": []
  ]
  private static let defaultResources: Set<String> = [
    "image", "style-sheet", "script", "font", "media", "fetch", "websocket",
    "ping", "other", "svg-document", "child-document"
  ]

  static func urlFilter(_ original: String) -> String? {
    guard original.utf8.allSatisfy({ $0 < 128 }), !original.contains("\\"),
          !(original.hasPrefix("/") && original.hasSuffix("/") && original.count > 1) else { return nil }
    var pattern = original
    var prefix = ""
    let domainAnchored = pattern.hasPrefix("||")
    if domainAnchored {
      pattern.removeFirst(2)
      prefix = "^[a-z][a-z0-9+.-]*://([a-z0-9-]+\\.)*"
    } else if pattern.hasPrefix("|") {
      pattern.removeFirst()
      prefix = "^"
    }
    let endsAtURL = pattern.hasSuffix("|")
    if endsAtURL { pattern.removeLast() }
    // A canonical HTTP URL always has a slash after its host (or a port).
    if domainAnchored, pattern.hasSuffix("^"),
       let domain = normalizedDomain(String(pattern.dropLast())) {
      return prefix + escape(domain) + "[:/]" + (endsAtURL ? "$" : "")
    }
    var result = prefix
    let characters = Array(pattern)
    for (index, character) in characters.enumerated() {
      switch character {
      case "*":
        if !result.hasSuffix(".*") { result += ".*" }
      case "^":
        if index == characters.count - 1 {
          result += "([^a-zA-Z0-9_.%-].*)?$"
        } else { result += "[^a-zA-Z0-9_.%-]" }
      default: result += escape(String(character))
      }
    }
    if endsAtURL, !result.hasSuffix("$") { result += "$" }
    return result.isEmpty ? ".*" : result
  }

  private static func escape(_ value: String) -> String {
    var result = ""
    for character in value {
      if ".+?()[]{}^$|\\".contains(character) { result.append("\\") }
      result.append(character)
    }
    return result
  }

  private static func normalizedDomain(_ raw: String) -> String? {
    let domain = raw.lowercased()
    let characters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
    guard !domain.isEmpty, !domain.contains("*"), !domain.contains("/"), !domain.contains(":"),
          domain.unicodeScalars.allSatisfy({ characters.contains($0) }),
          let host = URL(string: "https://" + domain)?.host,
          host.utf8.allSatisfy({ $0 < 128 }),
          host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
            !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
          }) else { return nil }
    return host
  }

  private static func domains(_ text: String, separator: Character) -> (included: [String], excluded: [String])? {
    if text.isEmpty { return ([], []) }
    var included: [String] = []
    var excluded: [String] = []
    for raw in text.split(separator: separator, omittingEmptySubsequences: false) {
      let isExcluded = raw.hasPrefix("~")
      let value = isExcluded ? String(raw.dropFirst()) : String(raw)
      guard let domain = normalizedDomain(value) else { return nil }
      if isExcluded { excluded.append(domain) } else { included.append(domain) }
    }
    return (Array(Set(included)).sorted(), Array(Set(excluded)).sorted())
  }

  private static func cosmetic(_ line: String, marker: Range<String.Index>, source: Int) -> Cosmetic? {
    let selector = String(line[marker.upperBound...])
    let unsupported = ["+js(", ":has-text(", ":contains(", ":matches-css", ":xpath(",
                       ":style(", ":remove(", ":upward(", ":-abp-", "{", "}"]
    guard !selector.isEmpty, !unsupported.contains(where: selector.contains),
          let scope = domains(String(line[..<marker.lowerBound]), separator: ",") else { return nil }
    return Cosmetic(selector: selector, included: scope.included, excluded: scope.excluded, source: source)
  }

  private static func overlaps(_ a: String, _ b: String) -> Bool {
    a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
  }

  private static func canonical(_ line: String) -> String {
    guard let dollar = line.lastIndex(of: "$"), !line.contains("##"), !line.contains("#@#") else { return line }
    let options = line[line.index(after: dollar)...].split(separator: ",").map(String.init)
      .filter { $0 != "badfilter" }.sorted()
    return String(line[..<dollar]) + (options.isEmpty ? "" : "$" + options.joined(separator: ","))
  }

  private static func unique(_ rules: [Rule]) -> [Rule] {
    var seen = Set<Rule>()
    return rules.filter { seen.insert($0).inserted }
  }

  private static func groupCSS(_ rules: [Rule]) -> [Rule] {
    // Let WebKit merge compatible selectors. One invalid selector must not
    // invalidate a comma-joined group of otherwise valid hiding rules.
    unique(rules)
  }

  private static func encodeChunks(name: String, blocks: [Rule], exceptions: [Rule]) throws -> [EncodedList] {
    guard !blocks.isEmpty else { return [] }
    let chunkSize = 40000 - exceptions.count
    guard chunkSize > 0 else { throw ConversionError.tooManyExceptions }
    var result: [EncodedList] = []
    for start in stride(from: 0, to: blocks.count, by: chunkSize) {
      let chunk = Array(blocks[start..<min(start + chunkSize, blocks.count)]) + exceptions
      let data = try JSONEncoder().encode(chunk)
      result.append(EncodedList(name: "\(name)-\(result.count)", json: String(decoding: data, as: UTF8.self), count: chunk.count))
    }
    return result
  }
}
