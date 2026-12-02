import Foundation

nonisolated struct BrowserAddress {
  let components: URLComponents
  let encodedHost: String
  let hasScheme: Bool

  init?(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
    let firstDelimiter = text.firstIndex { ":/?#".contains($0) }
    hasScheme = firstDelimiter.map { text[$0...].hasPrefix("://") } ?? false
    var candidate = hasScheme ? text : "https://" + text
    if candidate.contains("%"), !candidate.utf8.allSatisfy({ $0 < 128 }) {
      // Foundation can re-escape an existing %HH when the same component contains raw Unicode.
      let ascii = CharacterSet(charactersIn: "\u{0}"..."\u{7F}")
      guard let escaped = candidate.addingPercentEncoding(withAllowedCharacters: ascii) else { return nil }
      candidate = escaped
    }
    guard var parts = URLComponents(string: candidate),
          ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
          parts.user == nil, parts.password == nil,
          parts.port.map({ (1...65535).contains($0) }) ?? true,
          let host = parts.normalizeBrowserHost() else { return nil }
    components = parts
    encodedHost = host
  }
}

private extension URLComponents {
  nonisolated func displaySuffix(in full: String, after hostEnd: String.Index) -> String {
    guard let path = rangeOfPath else { return String(full[hostEnd...]) }
    var suffix = ""
    var literalStart = hostEnd
    var cursor = path.lowerBound
    while let escape = full[cursor..<path.upperBound].utf8.firstIndex(of: 0x25) {
      cursor = full.index(after: escape)
      guard cursor < path.upperBound else { break }
      // The first hex digit of a UTF-8 lead byte gives the number of %HH triplets.
      let byteCount: Int
      switch full[cursor] {
      case "C", "c", "D", "d": byteCount = 2
      case "E", "e": byteCount = 3
      case "F", "f": byteCount = 4
      default: continue
      }
      guard let end = full.index(escape, offsetBy: byteCount * 3, limitedBy: path.upperBound),
            let decoded = full[escape..<end].removingPercentEncoding, let scalar = Unicode.Scalar(decoded),
            !scalar.properties.isWhitespace, !scalar.properties.isDefaultIgnorableCodePoint,
            scalar.properties.generalCategory != .control else { continue }
      suffix += full[literalStart..<escape]
      suffix += decoded
      literalStart = end
      cursor = end
    }
    suffix += full[literalStart...]
    return suffix
  }

  nonisolated mutating func normalizeBrowserHost() -> String? {
    guard let original = encodedHost, !original.isEmpty, let decoded = host else { return nil }
    if original.hasPrefix("[") || (!original.contains("%") && decoded.utf8.allSatisfy({ $0 < 128 })) {
      return original
    }
    // Assign the decoded DNS name so Foundation applies IDNA to pasted UTF-8 escapes as well.
    host = decoded
    guard let ascii = encodedHost, !ascii.isEmpty,
          ascii.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { return nil }
    guard original.contains("%") || ascii.caseInsensitiveCompare(original) == .orderedSame else { return nil }
    return ascii
  }
}

nonisolated extension URL {
  var browserAddressParts: (prefix: String, domain: String, suffix: String) {
    guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: false),
          let full = parts.string, let range = parts.rangeOfHost, !range.isEmpty else {
      return ("", absoluteString, "")
    }
    var prefix = String(full[..<range.lowerBound])
    var domain = String(full[range])
    var suffix = parts.displaySuffix(in: full, after: range.upperBound)
    if domain.hasPrefix("["), domain.hasSuffix("]") {
      prefix += "["
      domain = String(domain.dropFirst().dropLast())
      suffix = "]" + suffix
    } else {
      if domain.contains("%") || domain.range(of: "xn--", options: .caseInsensitive) != nil,
         parts.normalizeBrowserHost() != nil, let decoded = parts.host,
         !decoded.unicodeScalars.contains(where: { $0.properties.isDefaultIgnorableCodePoint }) {
        domain = decoded
      }
      if domain.lowercased().hasPrefix("www.") {
        prefix += domain.prefix(4)
        domain = String(domain.dropFirst(4))
      }
    }
    return (prefix, domain, suffix)
  }

  var browserDisplayAddress: String {
    let parts = browserAddressParts
    return parts.prefix + parts.domain + parts.suffix
  }

  func browserAddressInput(_ text: String) -> String {
    // Keep the original escape spelling when reopening the displayed URL or editing only a favorite's name.
    text.utf8.elementsEqual(browserDisplayAddress.utf8) ? absoluteString : text
  }
}
