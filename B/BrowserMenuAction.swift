import Foundation

enum BrowserMenuAction: String, CaseIterable, Identifiable, Sendable {
  case back, forward, newTab, closeTab, reload, home, favorite, keepAlive, translate, clearCache, clearHistory

  var id: Self { self }

  static func ordered(from storedOrder: String) -> [Self] {
    var seen = Set<Self>()
    let saved = storedOrder.split(separator: ",").compactMap { Self(rawValue: String($0)) }
      .filter { seen.insert($0).inserted }
    return saved + allCases.filter { !seen.contains($0) }
  }

  static func moving(_ action: Self, to target: Self, in storedOrder: String) -> String {
    var order = ordered(from: storedOrder)
    guard let source = order.firstIndex(of: action), let destination = order.firstIndex(of: target),
          source != destination else { return order.map(\.rawValue).joined(separator: ",") }
    order.remove(at: source)
    order.insert(action, at: destination)
    return order.map(\.rawValue).joined(separator: ",")
  }
}
