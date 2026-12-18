import Combine
import UIKit
import WebKit

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  nonisolated static let homeURL = URL(string: "about:blank")!
  private static let savedTabsKey = "browser.tabs.v1"
  private static let retainedTabLimitKey = "browser.retainedTabLimit"
  private static let unlimitedTabRetentionKey = "browser.unlimitedTabRetention"
  let previews = TabPreviewStore()
  let translation = WebpageTranslationController()
  let downloads = BrowserDownloadController()

  @Published private(set) var webView: BrowserWebView
  @Published private(set) var tabs: [BrowserTab]
  @Published private(set) var groups: [BrowserTabGroup]
  @Published private(set) var selectedGroupID: UUID
  @Published private(set) var isDeletingGroup = false
  @Published private(set) var selectedTabID: UUID
  @Published private(set) var currentURL: URL
  @Published private(set) var canGoBack = false
  @Published private(set) var canGoForward = false
  @Published private(set) var isClearingCache = false
  @Published private(set) var isClearingHistory = false
  @Published private(set) var isLoading = false
  @Published private(set) var loadingProgress: Double = 0
  @Published private(set) var navigationFailure: BrowserNavigationFailure?
  @Published var statusMessage: String?
  @Published private var finiteTabLimit: Int
  var retainedTabLimit: Int {
    get { finiteTabLimit }
    set {
      let limit = max(1, newValue)
      guard limit != finiteTabLimit else { return }
      finiteTabLimit = limit
      UserDefaults.standard.set(limit, forKey: Self.retainedTabLimitKey)
      trimRetainedViews()
    }
  }
  @Published var isRetainedTabLimitUnlimited: Bool {
    didSet {
      guard oldValue != isRetainedTabLimitUnlimited else { return }
      UserDefaults.standard.set(isRetainedTabLimitUnlimited, forKey: Self.unlimitedTabRetentionKey)
      trimRetainedViews()
    }
  }

  private var retainedViews: [UUID: BrowserWebView] = [:]
  private var observations: [UUID: [NSKeyValueObservation]] = [:]
  private struct TabRestoration {
    let state: Data
    let canGoBack: Bool
    let canGoForward: Bool
  }
  private var restorationStates: [UUID: TabRestoration] = [:]
  private var tabsNeedingReload: Set<UUID> = []
  private var recency: [UUID] = []
  private struct LoadingState {
    var isLoading = false
    var progress: Double = 0
    var failure: BrowserNavigationFailure?
    var wasStopped = false
    var isMediaDocument = false
  }
  private var loadingStates: [UUID: LoadingState] = [:]
  private var activeNavigations: [UUID: WKNavigation] = [:]
  private var stoppedNavigations: [UUID: [WKNavigation]] = [:]
  private var requestedURLs: [UUID: URL] = [:]
  private var processTerminations: [UUID: [Date]] = [:]
  private var memoryWarning: AnyCancellable?
  private var pendingSave: DispatchWorkItem?
  private var isInBackground = false
  private var isShowingTabPreview = false

  private var blockedNavigationGroupID: UUID?
  var isClearingData: Bool { isClearingCache || isClearingHistory || isDeletingGroup }
  var currentGroup: BrowserTabGroup { groups.first { $0.id == selectedGroupID }! }
  var currentTabs: [BrowserTab] { tabs.filter { $0.owningGroupID == selectedGroupID } }

  func tabMenu(for groupID: UUID) -> (tabs: [BrowserTab], selectedID: UUID?) {
    let groupTabs = tabs.filter { $0.owningGroupID == groupID }
    guard !groupTabs.isEmpty else { return (groupTabs, nil) }
    if groupID == selectedGroupID { return (groupTabs, selectedTabID) }
    let rememberedID = groups.first { $0.id == groupID }?.selectedTabID
    let selected = groupTabs.first { $0.id == rememberedID } ?? groupTabs.first
    return (groupTabs, selected?.id)
  }

  var isStartPage: Bool { currentURL == Self.homeURL && !isLoading && navigationFailure == nil }
  var addressText: String {
    let url = navigationFailure?.url ?? currentURL
    return url == Self.homeURL ? "" : url.browserDisplayAddress
  }

  private static func dataStore(for group: BrowserTabGroup) -> WKWebsiteDataStore {
    group.dataStoreID.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
  }

  private func dataStore(for tab: BrowserTab) -> WKWebsiteDataStore {
    let group = groups.first { $0.id == tab.owningGroupID }!
    return Self.dataStore(for: group)
  }

  private func rememberSelection() {
    if let index = groups.firstIndex(where: { $0.id == selectedGroupID }) {
      groups[index].selectedTabID = selectedTabID
    }
  }

  private var openerTab: BrowserTab? {
    guard let id = tabs.first(where: { $0.id == selectedTabID })?.openerTabID,
          id != selectedTabID else { return nil }
    return tabs.first { $0.id == id && $0.owningGroupID == selectedGroupID }
  }

  var canReturnToOpener: Bool {
    !isClearingData && !webView.canGoBack && openerTab != nil
  }

  override init() {
    let defaults = UserDefaults.standard
    finiteTabLimit = max(1, defaults.object(forKey: Self.retainedTabLimitKey) as? Int ?? 3)
    isRetainedTabLimitUnlimited = defaults.bool(forKey: Self.unlimitedTabRetentionKey)
    let saved = defaults.data(forKey: Self.savedTabsKey)
      .flatMap { try? JSONDecoder().decode(BrowserSession.self, from: $0) }
    var initialGroups = saved?.groups.flatMap { $0.isEmpty ? nil : $0 } ?? [.legacy]
    if let index = initialGroups.firstIndex(where: { $0.id == BrowserTabGroup.legacyID && $0.name == "기본" }) {
      initialGroups[index].name = "B"
    }
    let validGroups = Set(initialGroups.map(\.id))
    var initialTabs = (saved?.tabs ?? []).filter { $0.isStartPage || ["https", "http"].contains($0.url.scheme ?? "") }.map { tab in
      var tab = tab
      if !validGroups.contains(tab.owningGroupID) { tab.groupID = initialGroups[0].id }
      return tab
    }
    let savedTab = initialTabs.first { $0.id == saved?.selectedID }
    let groupID = saved?.selectedGroupID.flatMap { validGroups.contains($0) ? $0 : nil }
      ?? savedTab?.owningGroupID ?? initialGroups[0].id
    let group = initialGroups.first { $0.id == groupID }!
    if !initialTabs.contains(where: { $0.owningGroupID == groupID }) {
      initialTabs.append(BrowserTab(url: Self.homeURL, groupID: groupID))
    }
    let selected = initialTabs.first { $0.owningGroupID == groupID && $0.id == saved?.selectedID }
      ?? initialTabs.first { $0.owningGroupID == groupID && $0.id == group.selectedTabID }
      ?? initialTabs.first { $0.owningGroupID == groupID }!
    tabs = initialTabs
    groups = initialGroups
    selectedGroupID = groupID
    selectedTabID = selected.id
    currentURL = selected.url
    webView = BrowserWebView.make(dataStore: Self.dataStore(for: group))
    super.init()
    previews.retainOnly(Set(tabs.map(\.id)))
    retainedViews[selected.id] = webView
    recency = [selected.id]
    observe(webView, tabID: selected.id)
    let initialView = webView
    Task { [weak self, weak initialView] in
      // Restore cached compiled filters before the first page request. A first
      // subscription download runs separately so startup does not wait on it.
      await ContentBlockerStore.shared.prepare()
      guard let self else { return }
      if let initialView, self.webView === initialView,
         self.selectedTabID == selected.id, initialView.url == nil,
         !initialView.isLoading, !self.isClearingData, !selected.isStartPage {
        self.startNavigation(URLRequest(url: selected.url), in: initialView, tabID: selected.id)
      }
      self.restorePinnedViews()
    }
    memoryWarning = NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        let pinnedIDs = Set(self.tabs.filter(\.isKeepAlivePinned).map(\.id))
        for id in Array(self.retainedViews.keys) where id != self.selectedTabID && !pinnedIDs.contains(id) {
          self.evict(id)
        }
        FaviconStore.shared.clear()
        self.previews.releaseMemory()
      }
  }

  func selectTab(_ id: UUID) {
    guard !isClearingData, id != selectedTabID,
          let tab = tabs.first(where: { $0.id == id }) else { return }
    activateTab(tab)
    trimRetainedViews()
    scheduleSave()
  }

  // The caller enforces the retention limit once the tab list is final.
  private func activateTab(_ tab: BrowserTab) {
    let id = tab.id
    translation.cancel()
    if !isShowingTabPreview { captureCurrentPreview() }
    webView.setBrowserMediaSuspended(true)
    rememberSelection()
    selectedGroupID = tab.owningGroupID
    selectedTabID = id
    rememberSelection()
    currentURL = tab.url
    recency.removeAll { $0 == id }
    recency.append(id)

    if let retained = retainedViews[id] {
      webView = retained
      if tabsNeedingReload.remove(id) != nil { recoverTerminatedView(retained, tabID: id) }
    } else {
      webView = restoreView(for: tab)
    }
    webView.setBrowserMediaSuspended(isInBackground || isShowingTabPreview)
    updateNavigationAvailability()
    updateLoadingPresentation()
  }

  func isKeepAlivePinned(in id: UUID?) -> Bool {
    tabs.first { $0.id == (id ?? selectedTabID) }?.isKeepAlivePinned ?? false
  }

  func toggleKeepAlive() {
    guard !isClearingData, let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
    tabs[index].isKeepAlivePinned.toggle()
    trimRetainedViews()
    saveTabs()
  }

  private func restoreView(for tab: BrowserTab) -> BrowserWebView {
    let replacement = BrowserWebView.make(dataStore: dataStore(for: tab))
    retainedViews[tab.id] = replacement
    observe(replacement, tabID: tab.id)
    replacement.setBrowserMediaSuspended(isInBackground || isShowingTabPreview || tab.id != selectedTabID)
    if let state = restorationStates.removeValue(forKey: tab.id) {
      // Use the same page, history and form restoration for every tab.
      replacement.interactionState = state.state
    } else if !tab.isStartPage {
      startNavigation(URLRequest(url: tab.url), in: replacement, tabID: tab.id)
    }
    return replacement
  }

  private func restorePinnedViews() {
    guard !isClearingData else { return }
    for tab in tabs where tab.isKeepAlivePinned && retainedViews[tab.id] == nil {
      _ = restoreView(for: tab)
      if !recency.contains(tab.id) { recency.insert(tab.id, at: 0) }
    }
  }

  func addTab(url: URL = BrowserModel.homeURL, openerTabID: UUID? = nil) {
    openTab(request: URLRequest(url: url), openerTabID: openerTabID)
  }

  private func openTab(request: URLRequest, openerTabID: UUID?, groupID: UUID? = nil, inBackground: Bool = false) {
    let groupID = groupID ?? selectedGroupID
    guard let url = request.url, !isClearingData, let group = groups.first(where: { $0.id == groupID }) else { return }
    let opener = openerTabID.flatMap { id in tabs.first { $0.id == id && $0.owningGroupID == groupID }?.id }
    let tab = BrowserTab(url: url, openerTabID: opener, groupID: groupID)
    tabs.append(tab)
    if inBackground {
      scheduleSave()
      // Defer only when both the visible tab and the link need the same slot.
      if !isRetainedTabLimitUnlimited, retainedTabLimit == 1, !group.hasUnlimitedTabRetention,
         limitedRetainedTabIDs.contains(selectedTabID) { return }
    }
    let view = BrowserWebView.make(dataStore: Self.dataStore(for: group))
    retainedViews[tab.id] = view
    observe(view, tabID: tab.id)
    if inBackground {
      recency.append(tab.id)
      view.setBrowserMediaSuspended(true)
    } else {
      selectTab(tab.id)
    }
    if !tab.isStartPage { startNavigation(request, in: view, tabID: tab.id) }
    if inBackground { trimRetainedViews() }
  }

  func addGroup(named name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isClearingData, !name.isEmpty else { return }
    let group = BrowserTabGroup(name: name)
    groups.append(group)
    selectGroup(group.id)
    saveTabs()
  }

  func selectGroup(_ id: UUID) {
    guard !isClearingData, id != selectedGroupID, let group = groups.first(where: { $0.id == id }) else { return }
    let target = tabs.first { $0.owningGroupID == id && $0.id == group.selectedTabID }
      ?? tabs.first { $0.owningGroupID == id }
    if let target {
      selectTab(target.id)
    } else {
      rememberSelection()
      selectedGroupID = id
      addTab()
    }
    if isShowingTabPreview { previewTab(selectedTabID) }
    statusMessage = nil
    saveTabs()
  }

  func reorderGroups(_ ids: [UUID]) {
    guard !isClearingData, ids.count == groups.count, Set(ids) == Set(groups.map(\.id)) else { return }
    groups = ids.compactMap { id in groups.first { $0.id == id } }
    saveTabs()
  }

  func setUnlimitedTabRetention(_ enabled: Bool, for groupID: UUID) {
    guard !isClearingData, let index = groups.firstIndex(where: { $0.id == groupID }),
          groups[index].hasUnlimitedTabRetention != enabled else { return }
    groups[index].hasUnlimitedTabRetention = enabled
    trimRetainedViews()
    saveTabs()
  }

  func deleteGroup(_ id: UUID) async {
    guard !isClearingData, groups.count > 1, let group = groups.first(where: { $0.id == id }) else { return }
    if selectedGroupID == id { selectGroup(groups.first { $0.id != id }!.id) }
    isDeletingGroup = true
    blockedNavigationGroupID = id
    downloads.cancel(groupID: id)
    statusMessage = nil
    let removedIDs = Set(tabs.filter { $0.owningGroupID == id }.map(\.id))
    for tabID in removedIDs { discard(tabID) }
    tabs.removeAll { removedIDs.contains($0.id) }
    recency.removeAll { removedIDs.contains($0) }
    for index in groups.indices where groups[index].id == id { groups[index].selectedTabID = nil }
    saveTabs()
    var errorMessage: String?
    // Release this group's web views before removing its isolated store.
    await WebsiteDataRemoval.clearWebsiteData(for: group.dataStoreID)
    if let storeID = group.dataStoreID {
      do { try await WebsiteDataRemoval.removeStore(for: storeID) }
      catch { errorMessage = error.localizedDescription }
    }
    if errorMessage == nil { groups.removeAll { $0.id == id } }
    blockedNavigationGroupID = nil
    isDeletingGroup = false
    restorePinnedViews()
    saveTabs()
    statusMessage = errorMessage.map { "그룹의 데이터는 지웠지만 저장소 정리가 완료되지 않았습니다. 다시 삭제해 주세요. \($0)" }
      ?? "\(group.name) 그룹과 해당 그룹의 탭·쿠키·방문 기록을 삭제했습니다."
  }

  func closeTab(_ id: UUID, selectNeighbor: Bool = false) {
    let groupTabs = currentTabs
    guard !isClearingData, let index = groupTabs.firstIndex(where: { $0.id == id }) else { return }
    let next: BrowserTab?
    if groupTabs.count == 1 {
      let start = BrowserTab(url: Self.homeURL, groupID: selectedGroupID)
      tabs.append(start)
      next = start
    } else if selectedTabID == id || selectNeighbor {
      // The switcher shows this same order: prefer the row directly above,
      // or the row below when closing the first tab.
      let nextIndex = index > 0 ? index - 1 : index + 1
      next = groupTabs[nextIndex]
    } else {
      next = nil
    }
    closeTab(id, selecting: next)
  }

  private func closeTab(_ id: UUID, selecting next: BrowserTab?) {
    if let next, next.id != selectedTabID { activateTab(next) }
    discard(id)
    tabs.removeAll { $0.id == id }
    for index in tabs.indices where tabs[index].openerTabID == id { tabs[index].openerTabID = nil }
    recency.removeAll { $0 == id }
    // Counting the closing tab while restoring its replacement can evict a third tab.
    trimRetainedViews()
    updateNavigationAvailability()
    rememberSelection()
    scheduleSave()
  }

  func goBack() {
    guard !isClearingData else { return }
    loadingStates[selectedTabID]?.failure = nil
    updateLoadingPresentation()
    if webView.canGoBack {
      webView.goBack()
    } else if let openerTab {
      closeTab(selectedTabID, selecting: openerTab)
    }
  }

  private func updateNavigationAvailability() {
    let nextCanGoBack = webView.canGoBack || openerTab != nil
    if canGoBack != nextCanGoBack { canGoBack = nextCanGoBack }
    if canGoForward != webView.canGoForward { canGoForward = webView.canGoForward }
  }

  func canNavigateBack(in id: UUID?) -> Bool {
    let id = id ?? selectedTabID
    if id == selectedTabID { return canGoBack }
    guard let tab = tabs.first(where: { $0.id == id }) else { return false }
    let pageHistory = retainedViews[id]?.canGoBack ?? restorationStates[id]?.canGoBack ?? false
    let hasOpener = tab.openerTabID.map { opener in tabs.contains { $0.id == opener && $0.owningGroupID == tab.owningGroupID } } ?? false
    return pageHistory || hasOpener
  }

  func canNavigateForward(in id: UUID?) -> Bool {
    let id = id ?? selectedTabID
    if id == selectedTabID { return canGoForward }
    return retainedViews[id]?.canGoForward ?? restorationStates[id]?.canGoForward ?? false
  }

  func load(_ url: URL) {
    guard !isClearingData else { return }
    translation.invalidate(tabID: selectedTabID)
    processTerminations[selectedTabID] = []
    startNavigation(URLRequest(url: url), in: webView, tabID: selectedTabID)
  }

  func reload() {
    guard !isClearingData, !isStartPage else { return }
    translation.invalidate(tabID: selectedTabID)
    if let failure = navigationFailure { load(failure.url); return }
    processTerminations[selectedTabID] = []
    loadingStates[selectedTabID] = LoadingState(isLoading: true, progress: 0)
    updateLoadingPresentation()
    if let navigation = webView.reload() { activeNavigations[selectedTabID] = navigation }
    else { startNavigation(URLRequest(url: currentURL), in: webView, tabID: selectedTabID) }
  }

  func stopLoading() {
    guard !isClearingData else { return }
    rememberStoppedNavigation(selectedTabID)
    activeNavigations.removeValue(forKey: selectedTabID)
    webView.stopLoading()
    loadingStates[selectedTabID] = LoadingState(wasStopped: true)
    updateLoadingPresentation()
  }

  func retryNavigation() {
    guard let failure = navigationFailure else { return }
    load(failure.url)
  }

  func isLoadingTab(_ id: UUID?) -> Bool {
    loadingStates[id ?? selectedTabID]?.isLoading ?? false
  }

  private func startNavigation(_ request: URLRequest, in view: BrowserWebView, tabID: UUID) {
    guard let url = request.url else { return }
    requestedURLs[tabID] = url
    loadingStates[tabID] = LoadingState(isLoading: url != Self.homeURL, progress: 0)
    if tabID == selectedTabID { updateLoadingPresentation() }
    if let navigation = view.load(request) { activeNavigations[tabID] = navigation }
  }

  private func rememberStoppedNavigation(_ tabID: UUID) {
    guard let navigation = activeNavigations[tabID] else { return }
    stoppedNavigations[tabID] = Array(((stoppedNavigations[tabID] ?? []) + [navigation]).suffix(8))
  }

  private func updateLoadingPresentation() {
    let state = loadingStates[selectedTabID] ?? LoadingState()
    if isLoading != state.isLoading { isLoading = state.isLoading }
    if loadingProgress != state.progress { loadingProgress = state.progress }
    if navigationFailure != state.failure { navigationFailure = state.failure }
  }

  nonisolated private func scheduleLoadingUpdate(for view: WKWebView, tabID: UUID) {
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self, let view, self.retainedViews[tabID] === view else { return }
      var state = self.loadingStates[tabID] ?? LoadingState()
      state.isLoading = view.isLoading && state.failure == nil && !state.wasStopped
      state.progress = min(1, max(0, view.estimatedProgress))
      self.loadingStates[tabID] = state
      if tabID == self.selectedTabID { self.updateLoadingPresentation() }
    }
  }

  func setIsInBackground(_ value: Bool) {
    guard isInBackground != value else { return }
    isInBackground = value
    if value { translation.cancel() }
    for (id, view) in retainedViews {
      view.setBrowserMediaSuspended(value || isShowingTabPreview || id != selectedTabID)
    }
    if !value, tabsNeedingReload.remove(selectedTabID) != nil { recoverTerminatedView(webView, tabID: selectedTabID) }
    if !value { previews.resumePresentation() }
    if value { saveTabs() }
  }

  func setTabPreviewing(_ value: Bool) {
    guard isShowingTabPreview != value else { return }
    isShowingTabPreview = value
    if value {
      previewTab(selectedTabID)
      captureCurrentPreview()
    } else {
      previews.endPresentation()
    }
    webView.setBrowserMediaSuspended(value || isInBackground)
  }

  func previewTab(_ id: UUID?) {
    guard isShowingTabPreview else { return }
    // Group scrolling previews saved images without activating/loading each page.
    previews.show(tabs.first { $0.id == id })
  }

  private func captureCurrentPreview() {
    guard !isInBackground, !isClearingData,
          let tab = tabs.first(where: { $0.id == selectedTabID }), !tab.isStartPage else { return }
    previews.capture(webView, tab: tab)
  }

  func capturePreviewBeforeInactivity() {
    if !isShowingTabPreview { captureCurrentPreview() }
  }

  private var limitedRetainedTabIDs: Set<UUID> {
    let unlimitedGroups = Set(groups.lazy.filter(\.hasUnlimitedTabRetention).map(\.id))
    return Set(tabs.lazy.filter {
      !$0.isKeepAlivePinned && !unlimitedGroups.contains($0.owningGroupID) && self.retainedViews[$0.id] != nil
    }.map(\.id))
  }

  private func trimRetainedViews() {
    guard !isRetainedTabLimitUnlimited, retainedViews.count > retainedTabLimit else { return }
    let limitedIDs = limitedRetainedTabIDs
    let excess = limitedIDs.count - retainedTabLimit
    guard excess > 0 else { return }
    let visibleID = selectedTabID
    for id in recency.lazy.filter({ $0 != visibleID && limitedIDs.contains($0) }).prefix(excess) {
      evict(id)
    }
  }

  private func evict(_ id: UUID) {
    guard let view = retainedViews[id], id != selectedTabID else { return }
    // A tab evicted before its first commit should reopen its saved URL.
    if view.backForwardList.currentItem != nil, let state = view.interactionState as? Data, state.count <= 512 * 1024 {
      restorationStates[id] = TabRestoration(state: state, canGoBack: view.canGoBack, canGoForward: view.canGoForward)
    }
    // Bound even the lightweight snapshots; old tabs still retain their URL.
    for oldID in recency where restorationStates.count > 10 {
      restorationStates.removeValue(forKey: oldID)
    }
    releaseView(id)
  }

  private func releaseView(_ id: UUID) {
    translation.invalidate(tabID: id)
    tabsNeedingReload.remove(id)
    activeNavigations.removeValue(forKey: id)
    stoppedNavigations.removeValue(forKey: id)
    loadingStates[id]?.isLoading = false
    observations.removeValue(forKey: id)
    if let view = retainedViews.removeValue(forKey: id) {
      view.navigationDelegate = nil
      view.uiDelegate = nil
      view.setBrowserMediaSuspended(true)
      view.stopLoading()
    }
  }

  private func discard(_ id: UUID) {
    previews.remove(id)
    releaseView(id)
    restorationStates.removeValue(forKey: id)
    loadingStates.removeValue(forKey: id)
    activeNavigations.removeValue(forKey: id)
    requestedURLs.removeValue(forKey: id)
    processTerminations.removeValue(forKey: id)
  }

  func clearCache() {
    guard !isClearingData else { return }
    translation.invalidate(tabID: selectedTabID)
    isClearingCache = true
    blockedNavigationGroupID = selectedGroupID
    let group = currentGroup
    statusMessage = nil
    for tab in currentTabs {
      previews.remove(tab.id)
      if tab.id != selectedTabID { evict(tab.id) }
    }
    webView.stopLoading()
    let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
    Task {
      await Self.dataStore(for: group).removeData(ofTypes: types, modifiedSince: .distantPast)
      self.blockedNavigationGroupID = nil
      self.isClearingCache = false
      if !self.isStartPage { self.webView.reloadFromOrigin() }
      self.restorePinnedViews()
      self.statusMessage = "\(group.name) 그룹의 캐시를 삭제했습니다."
    }
  }

  func clearHistory() {
    guard !isClearingData else { return }
    isClearingHistory = true
    blockedNavigationGroupID = selectedGroupID
    downloads.cancel(groupID: selectedGroupID)
    let group = currentGroup
    statusMessage = nil
    let removedIDs = Set(currentTabs.map(\.id))
    for id in removedIDs { discard(id) }
    tabs.removeAll { removedIDs.contains($0.id) }
    recency.removeAll { removedIDs.contains($0) }
    let tab = BrowserTab(url: Self.homeURL, groupID: group.id)
    tabs.append(tab)
    selectedTabID = tab.id
    recency.append(tab.id)
    currentURL = tab.url
    canGoBack = false
    canGoForward = false
    updateLoadingPresentation()
    let replacement = BrowserWebView.make(dataStore: dataStore(for: tab))
    webView = replacement
    retainedViews[tab.id] = replacement
    observe(replacement, tabID: tab.id)
    replacement.setBrowserMediaSuspended(isInBackground || isShowingTabPreview)
    trimRetainedViews()
    saveTabs()
    Task {
      await WebsiteDataRemoval.clearWebsiteData(for: group.dataStoreID)
      self.blockedNavigationGroupID = nil
      self.isClearingHistory = false
      self.restorePinnedViews()
      self.statusMessage = "\(group.name) 그룹의 탭·방문 기록·캐시·쿠키를 삭제했습니다."
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let sourceID = retainedViews.first(where: { $0.value === webView })?.key,
          let sourceTab = tabs.first(where: { $0.id == sourceID }),
          sourceTab.owningGroupID != blockedNavigationGroupID else { decisionHandler(.cancel); return }
    if navigationAction.shouldPerformDownload {
      if navigationAction.targetFrame?.isMainFrame != false { finishNavigationForDownload(sourceID) }
      decisionHandler(.download)
      return
    }
    if navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url {
      if loadingStates[sourceID]?.wasStopped == true,
         navigationAction.navigationType == .other, requestedURLs[sourceID] == url {
        decisionHandler(.cancel)
        return
      }
      requestedURLs[sourceID] = url
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    guard let sourceID = retainedViews.first(where: { $0.value === webView })?.key,
          let tab = tabs.first(where: { $0.id == sourceID }),
          tab.owningGroupID != blockedNavigationGroupID else { decisionHandler(.cancel); return }
    if navigationResponse.isForMainFrame,
       BrowserDownloadPolicy.shouldDownload(navigationResponse.response, canShowMIMEType: navigationResponse.canShowMIMEType) {
      finishNavigationForDownload(sourceID)
      decisionHandler(.download)
    } else {
      if navigationResponse.isForMainFrame {
        let mime = navigationResponse.response.mimeType?.lowercased() ?? ""
        loadingStates[sourceID]?.isMediaDocument = mime.hasPrefix("video/") || mime.hasPrefix("audio/")
      }
      decisionHandler(.allow)
    }
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    acceptDownload(download, from: webView)
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    acceptDownload(download, from: webView)
  }

  private func acceptDownload(_ download: WKDownload, from view: WKWebView) {
    guard let id = retainedViews.first(where: { $0.value === view })?.key,
          let tab = tabs.first(where: { $0.id == id }),
          tab.owningGroupID != blockedNavigationGroupID else { download.cancel(nil); return }
    downloads.start(download, groupID: tab.owningGroupID)
  }

  private func finishNavigationForDownload(_ id: UUID) {
    activeNavigations.removeValue(forKey: id)
    loadingStates[id] = LoadingState()
    if id == selectedTabID { updateLoadingPresentation() }
  }

  private func observe(_ view: BrowserWebView, tabID: UUID) {
    view.navigationDelegate = self
    view.uiDelegate = self
    observations[tabID] = [
      view.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
        self?.scheduleNavigationUpdate(for: view, tabID: tabID)
      },
      view.observe(\.title, options: [.new]) { [weak self] view, _ in
        self?.scheduleNavigationUpdate(for: view, tabID: tabID)
      },
      view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
        self?.scheduleNavigationUpdate(for: view, tabID: tabID)
      },
      view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
        self?.scheduleNavigationUpdate(for: view, tabID: tabID)
      },
      view.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
        self?.scheduleLoadingUpdate(for: view, tabID: tabID)
      },
      view.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] view, _ in
        self?.scheduleLoadingUpdate(for: view, tabID: tabID)
      }
    ]
  }

  nonisolated private func scheduleNavigationUpdate(for view: WKWebView, tabID: UUID) {
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self, let view, self.retainedViews[tabID] === view,
            let index = self.tabs.firstIndex(where: { $0.id == tabID }) else { return }
      if let url = view.url {
        var tab = self.tabs[index]
        if tab.url != url {
          self.previews.invalidate(tabID, navigatingTo: url)
          if tab.url.host != url.host || tab.url.scheme != url.scheme || tab.url.port != url.port {
            tab.faviconURL = nil
          }
          tab.url = url
          tab.pageTitle = nil
        }
        // A provisional navigation can still expose the previous document's title.
        if !view.isLoading, !tab.isStartPage {
          let title = (view.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          tab.pageTitle = title.isEmpty ? nil : String(title.prefix(256))
        }
        if tab != self.tabs[index] {
          self.tabs[index] = tab
          self.scheduleSave()
        }
      }
      guard tabID == self.selectedTabID else { return }
      if let url = view.url, self.currentURL != url { self.currentURL = url }
      self.updateNavigationAvailability()
    }
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard let id = retainedViews.first(where: { $0.value === webView })?.key else { return }
    if (stoppedNavigations[id] ?? []).contains(where: { $0 === navigation }) {
      // WebKit can start a queued load after stopLoading() returns.
      webView.stopLoading()
      return
    }
    translation.invalidate(tabID: id)
    activeNavigations[id] = navigation
    loadingStates[id] = LoadingState(isLoading: true, progress: 0.05)
    if id == selectedTabID { updateLoadingPresentation() }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    handleNavigationFailure(in: webView, navigation: navigation, error: error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    handleNavigationFailure(in: webView, navigation: navigation, error: error)
  }

  private func handleNavigationFailure(in view: WKWebView, navigation: WKNavigation?, error: Error) {
    let error = error as NSError
    guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled),
          let id = retainedViews.first(where: { $0.value === view })?.key,
          activeNavigations[id] === navigation, !isClearingData else { return }
    // WebKit reports the handoff to its media player as a failed document load.
    // This legacy WebKitErrorDomain code is distinct from WKErrorDomain and HTTP 204.
    if error.domain == "WebKitErrorDomain", error.code == 204, loadingStates[id]?.isMediaDocument == true {
      loadingStates[id] = LoadingState(progress: 1)
      if id == selectedTabID { updateLoadingPresentation() }
      return
    }
    let failedURL = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
      ?? requestedURLs[id] ?? view.url ?? Self.homeURL
    loadingStates[id] = LoadingState(failure: BrowserNavigationFailure(error: error, url: failedURL))
    if id == selectedTabID { updateLoadingPresentation() }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let id = retainedViews.first(where: { $0.value === webView })?.key,
          let pageURL = webView.url,
          !(stoppedNavigations[id] ?? []).contains(where: { $0 === navigation }),
          activeNavigations[id] == nil || activeNavigations[id] === navigation else { return }
    loadingStates[id] = LoadingState(progress: 1)
    if id == selectedTabID { updateLoadingPresentation() }
    scheduleNavigationUpdate(for: webView, tabID: id)
    guard pageURL != Self.homeURL else { return }
    if id == selectedTabID, !isInBackground, !isClearingData,
       var tab = tabs.first(where: { $0.id == id }) {
      tab.url = pageURL
      previews.capture(webView, tab: tab)
    }
    // Read once per finished document in an isolated world. No polling or DOM observer.
    webView.evaluateJavaScript(Self.faviconScript, in: nil, in: .defaultClient) { [weak self, weak webView] result in
      guard let self, let webView, self.retainedViews[id] === webView, webView.url == pageURL,
            let index = self.tabs.firstIndex(where: { $0.id == id }),
            case .success(let value) = result, let raw = value as? String,
            let candidate = URL(string: raw),
            let url = FaviconPolicy.permittedURL(candidate, pageURL: pageURL) else { return }
      if self.tabs[index].faviconURL != url {
        self.tabs[index].faviconURL = url
        self.scheduleSave()
      }
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard let id = retainedViews.first(where: { $0.value === webView })?.key else { return }
    translation.invalidate(tabID: id)
    rememberStoppedNavigation(id)
    activeNavigations.removeValue(forKey: id)
    loadingStates[id]?.isLoading = false
    let recent = (processTerminations[id] ?? []).filter { Date().timeIntervalSince($0) < 60 }
    processTerminations[id] = recent + [Date()]
    if id == selectedTabID, !isInBackground, !isClearingData {
      recoverTerminatedView(webView, tabID: id)
    } else {
      tabsNeedingReload.insert(id)
    }
  }

  private func recoverTerminatedView(_ view: WKWebView, tabID: UUID) {
    let url = requestedURLs[tabID] ?? tabs.first { $0.id == tabID }?.url ?? Self.homeURL
    guard url != Self.homeURL else {
      loadingStates[tabID] = LoadingState()
      if tabID == selectedTabID { updateLoadingPresentation() }
      return
    }
    let recent = (processTerminations[tabID] ?? []).filter { Date().timeIntervalSince($0) < 60 }
    if recent.count > 1 {
      loadingStates[tabID] = LoadingState(failure: .processTerminated(url: url))
      view.stopLoading()
    } else {
      loadingStates[tabID] = LoadingState(isLoading: true, progress: 0)
      if let navigation = view.reload() { activeNavigations[tabID] = navigation }
      else if let navigation = view.load(URLRequest(url: url)) { activeNavigations[tabID] = navigation }
    }
    if tabID == selectedTabID { updateLoadingPresentation() }
  }

  func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
               completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
    let linkURL = elementInfo.linkURL
    let sourceID = retainedViews.first { $0.value === webView }?.key
    let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak webView] suggestedActions in
      // Keep WebKit's actions for links, images and unsupported URL schemes.
      guard let self, let webView, webView === self.webView, !self.isClearingData,
            let sourceID, let url = linkURL,
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
        return UIMenu(children: suggestedActions)
      }
      @MainActor func tabAction(_ title: String, symbol: String, inBackground: Bool) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self, weak webView] _ in
          guard let self, let webView, webView === self.webView, !self.isClearingData,
                self.selectedTabID == sourceID,
                let source = self.tabs.first(where: { $0.id == sourceID }) else { return }
          self.openTab(request: URLRequest(url: url), openerTabID: sourceID,
                       groupID: source.owningGroupID, inBackground: inBackground)
        }
      }
      return UIMenu(children: [
        tabAction("새 탭에서 열기", symbol: "plus.square.on.square", inBackground: false),
        tabAction("백그라운드 탭에서 열기", symbol: "square.stack", inBackground: true)
      ] + suggestedActions)
    }
    completionHandler(configuration)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if webView === self.webView, navigationAction.targetFrame == nil, let url = navigationAction.request.url,
       ["https", "http"].contains(url.scheme ?? "") {
      addTab(url: url, openerTabID: selectedTabID)
    }
    return nil
  }

  private func scheduleSave() {
    pendingSave?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.saveTabs() }
    pendingSave = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }

  private func saveTabs() {
    pendingSave?.cancel()
    pendingSave = nil
    rememberSelection()
    let saved = BrowserSession(tabs: tabs, selectedID: selectedTabID, groups: groups, selectedGroupID: selectedGroupID)
    if let data = try? JSONEncoder().encode(saved) {
      UserDefaults.standard.set(data, forKey: Self.savedTabsKey)
    }
  }

  private static let faviconScript = #"""
  (() => {
    const links = Array.from(document.querySelectorAll('link[rel]')).filter(link => {
      try {
        const url = new URL(link.href, location.href);
        return url.origin === location.origin && !url.username && !url.password;
      } catch { return false; }
    });
    const icons = links.filter(link => /(^|\s)icon(\s|$)/i.test(link.rel));
    const raster = icons.find(link => !/svg/i.test(link.type) && !/\.svg(?:[?#]|$)/i.test(link.href));
    const touch = links.find(link => /apple-touch-icon/i.test(link.rel));
    return (raster || touch || icons[0])?.href || new URL('/favicon.ico', location.href).href;
  })();
  """#
  static func url(from address: String) -> URL? {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    if let address = BrowserAddress(trimmed), isWebHost(address.encodedHost, hasScheme: address.hasScheme) {
      var components = address.components
      if !address.hasScheme, BrowserLocalNetwork.isLocalHost(address.encodedHost) { components.scheme = "http" }
      if let url = components.url { return url }
    }

    var search = URLComponents(string: "https://www.google.com/search")!
    search.queryItems = [URLQueryItem(name: "q", value: trimmed)]
    // Preserve literal plus signs in searches such as "C++".
    search.percentEncodedQuery = search.percentEncodedQuery?
      .replacingOccurrences(of: "+", with: "%2B")
    return search.url
  }

  private static func isWebHost(_ host: String, hasScheme: Bool) -> Bool {
    // URLComponents validates bracketed IPv6 addresses when creating the URL.
    if host.hasPrefix("["), host.hasSuffix("]"), host.contains(":") { return true }

    var hostname = host.lowercased()
    if hostname.hasSuffix(".") { hostname.removeLast() }
    let labels = hostname.split(separator: ".", omittingEmptySubsequences: false)
    let hostCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
    guard !hostname.isEmpty,
          labels.allSatisfy({ label in
            !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
              && label.unicodeScalars.allSatisfy { hostCharacters.contains($0) }
          }) else { return false }

    if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
      return labels.count == 4 && labels.allSatisfy {
        Int($0).map { (0...255).contains($0) } ?? false
      }
    }

    // A bare word is a search. Domains, local hosts and explicit HTTP(S)
    // addresses navigate directly without requiring a network lookup first.
    return hasScheme || hostname == "localhost" || labels.count > 1
  }


}
