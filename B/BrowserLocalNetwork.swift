import Darwin
import Foundation

nonisolated enum BrowserLocalNetwork {
  static func isLocalHost(_ host: String) -> Bool {
    let hostname = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    if hostname == "localhost" || hostname.hasSuffix(".localhost") || hostname.hasSuffix(".local") { return true }
    let ipv4 = hostname.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
    if ipv4.count == 4, hostname.split(separator: ".", omittingEmptySubsequences: false).count == 4 {
      return isLocalIPv4(ipv4)
    }
    let literal = hostname.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .split(separator: "%", maxSplits: 1).first.map(String.init) ?? ""
    var bytes = [UInt8](repeating: 0, count: 16)
    guard bytes.withUnsafeMutableBytes({ inet_pton(AF_INET6, literal, $0.baseAddress) }) == 1 else { return false }
    if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes.last == 1 { return true }
    if bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80) { return true }
    if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
      return isLocalIPv4(Array(bytes.suffix(4)))
    }
    return false
  }

  private static func isLocalIPv4(_ bytes: [UInt8]) -> Bool {
    bytes[0] == 10 || bytes[0] == 127
      || (bytes[0] == 172 && (16...31).contains(bytes[1]))
      || (bytes[0] == 192 && bytes[1] == 168)
      || (bytes[0] == 169 && bytes[1] == 254)
  }
}
