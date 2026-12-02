import Foundation

struct BrowserTabGroup: Identifiable, Codable, Equatable {
  static let legacyID = UUID(uuidString: "B809AD2C-9350-4381-9EA1-8E1F88D51CF7")!
  var id = UUID()
  var name: String
  var usesLegacyStore = false
  var selectedTabID: UUID?
  var hasUnlimitedTabRetention = false

  var dataStoreID: UUID? { usesLegacyStore ? nil : id }

  static var legacy: BrowserTabGroup {
    BrowserTabGroup(id: legacyID, name: "B", usesLegacyStore: true)
  }
}

extension BrowserTabGroup {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    usesLegacyStore = try container.decode(Bool.self, forKey: .usesLegacyStore)
    selectedTabID = try container.decodeIfPresent(UUID.self, forKey: .selectedTabID)
    hasUnlimitedTabRetention = try container.decodeIfPresent(Bool.self, forKey: .hasUnlimitedTabRetention) ?? false
  }
}

struct BrowserSession: Codable {
  var tabs: [BrowserTab]
  var selectedID: UUID
  var groups: [BrowserTabGroup]?
  var selectedGroupID: UUID?
}
