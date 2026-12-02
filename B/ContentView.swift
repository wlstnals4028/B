//
//  ContentView.swift
//  B
//
//  Created by 진수민 on 8/29/26.
//

import Combine
import SwiftUI
import UIKit
import WebKit

struct ContentView: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @StateObject private var browser = BrowserModel()
  @ObservedObject private var favorites = FavoritesStore.shared
  @AppStorage("isForwardNavigationEnabled") private var isForwardNavigationEnabled = false
  @State private var isActionMenuVisible = false
  @State private var isSettingsVisible = false
  @State private var isTranslationVisible = false
  @State private var isAddingGroup = false
  @State private var newGroupName = ""
  @State private var address = ""
  @State private var isEditingAddress = false
  @State private var previewTabID: UUID?
  @State private var previewGroupID: UUID?
  @State private var previewMotion = TabPreviewMotion()
  @State private var bottomActionsHeight: CGFloat = 140
  @State private var addressSelection: TextSelection?
  @FocusState private var isAddressFocused: Bool

  var body: some View {
    ZStack {
      WebView(
        webView: browser.webView,
        isActionMenuVisible: $isActionMenuVisible,
        canReturnToOpener: { browser.canReturnToOpener },
        onGoBack: browser.goBack
      )
      .id(ObjectIdentifier(browser.webView))
      .ignoresSafeArea(.container)
      .opacity(browser.isStartPage ? 0 : 1)
      .accessibilityHidden(isActionMenuVisible || browser.isStartPage || browser.navigationFailure != nil)
      .allowsHitTesting(!browser.isClearingData && !isActionMenuVisible && !browser.isStartPage && browser.navigationFailure == nil)

      if browser.isStartPage || browser.navigationFailure != nil {
        localPage
          .accessibilityHidden(isActionMenuVisible)
          .allowsHitTesting(!browser.isClearingData && !isActionMenuVisible)
      }

      if isActionMenuVisible {
        actionMenu
          .transition(.opacity)
      }
    }
    .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    .background {
      BrowserDownloadPresentation(downloads: browser.downloads,
        canPresent: scenePhase == .active && !isSettingsVisible && !isTranslationVisible && !isAddingGroup)
    }
    .overlay(alignment: .top) {
      if browser.isLoading && !isActionMenuVisible {
        ProgressView(value: max(0.03, browser.loadingProgress))
          .progressViewStyle(.linear)
          .tint(.primary)
          .frame(height: 2)
          .allowsHitTesting(false)
          .accessibilityLabel("페이지 로딩")
      }
    }
    .animation(.easeInOut(duration: 0.2), value: isActionMenuVisible)
    .onAppear {
      browser.setIsInBackground(scenePhase == .background)
    }
    .task {
      await ContentBlockerStore.shared.checkForUpdatesIfNeeded()
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .inactive {
        browser.capturePreviewBeforeInactivity()
      } else if phase == .background {
        previewMotion.cancel()
        browser.setIsInBackground(true)
      } else if phase == .active {
        if isActionMenuVisible { previewMotion.reset(reduceMotion: reduceMotion) }
        browser.setIsInBackground(false)
        Task { await ContentBlockerStore.shared.checkForUpdatesIfNeeded() }
      }
    }
    .onChange(of: isActionMenuVisible) { _, isVisible in
      previewGroupID = nil
      browser.setTabPreviewing(isVisible)
      if isVisible {
        previewMotion.reset(reduceMotion: reduceMotion)
        address = browser.addressText
        previewTabID = browser.selectedTabID
        isEditingAddress = false
        addressSelection = nil
        browser.statusMessage = nil
      } else {
        previewMotion.cancel()
      }
    }
    .onChange(of: previewTabID) { _, id in browser.previewTab(id) }
    .onChange(of: isEditingAddress) { _, editing in
      if editing { previewMotion.reset(reduceMotion: reduceMotion) }
    }
    .onChange(of: isSettingsVisible) { _, visible in
      if visible { previewMotion.reset(reduceMotion: reduceMotion) }
    }
    .onChange(of: browser.selectedGroupID) { _, _ in
      previewMotion.reset(reduceMotion: reduceMotion)
      previewTabID = browser.selectedTabID
      isEditingAddress = false
      isAddressFocused = false
    }
    .onChange(of: browser.selectedTabID) { _, id in
      if isActionMenuVisible { previewTabID = id }
    }
    .onChange(of: isAddressFocused) { _, isFocused in
      if isFocused {
        // Apply selection after the field has gained keyboard focus, so the
        // first typed character replaces the entire URL.
        DispatchQueue.main.async {
          guard isAddressFocused, isEditingAddress else { return }
          addressSelection = TextSelection(range: address.startIndex..<address.endIndex)
        }
      }
    }
    .onChange(of: browser.isClearingHistory) { _, isClearing in
      if !isClearing {
        address = browser.addressText
      }
    }
    .sheet(isPresented: $isSettingsVisible) {
      NavigationStack {
        Form {
          Section {
            NavigationLink("탭 그룹 관리") { TabGroupSettings(browser: browser) }
          } footer: {
            Text("쿠키와 방문 기록은 그룹마다 분리됩니다. 하단의 기록·쿠키 삭제와 캐시 삭제는 현재 그룹에만 적용됩니다.")
          }
          Section {
            Toggle("제한 없음", isOn: $browser.isRetainedTabLimitUnlimited)
              .accessibilityLabel("활성 탭 수 제한 없음")
            if !browser.isRetainedTabLimitUnlimited {
              Stepper("최대 \(browser.retainedTabLimit)개", value: $browser.retainedTabLimit, in: 1...Int.max)
                .accessibilityLabel("메모리에 유지할 일반 탭 수")
                .accessibilityValue("\(browser.retainedTabLimit)개")
            }
            NavigationLink("제한 없는 탭 그룹") { TabGroupRetentionSettings(browser: browser) }
          } header: {
            Text("활성 탭")
          } footer: {
            Text("고정 탭과 제한 없는 그룹의 탭은 한도에서 제외됩니다. 메모리가 부족하면 고정하지 않은 백그라운드 탭을 메모리에서 해제할 수 있습니다.")
          }
          Section {
            Toggle("앞으로 가기", isOn: $isForwardNavigationEnabled)
          } footer: {
            Text("켜면 검색 메뉴 하단에 앞으로 가기 버튼이 표시됩니다. 화면 오른쪽 가장자리에서 왼쪽으로 당기면 검색 메뉴가 열리고, 페이지 맨 위에서 아래로 당기면 새로고침합니다.")
          }
          ContentBlockingSettings {
            browser.webView.reload()
            isSettingsVisible = false
            dismissMenu()
          }
        }
        .navigationTitle("설정")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("완료") { isSettingsVisible = false }
          }
        }
      }
    }
    .alert("새 탭 그룹", isPresented: $isAddingGroup) {
      TextField("이름", text: $newGroupName)
      Button("취소", role: .cancel) { }
      Button("추가") {
        browser.addGroup(named: newGroupName)
        previewTabID = browser.selectedTabID
      }
      .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || browser.isClearingData)
    }
    .sheet(isPresented: $isTranslationVisible, onDismiss: { browser.translation.cancel() }) {
      WebpageTranslationView(browser: browser, onShowPage: dismissMenu)
    }
  }

  private var localPage: some View {
    GeometryReader { geometry in
      Group {
        if let failure = browser.navigationFailure {
          BrowserFailureView(failure: failure, onRetry: browser.retryNavigation) {
            address = browser.addressText
            isActionMenuVisible = true
            DispatchQueue.main.async {
              address = browser.addressText
              isEditingAddress = true
              isAddressFocused = true
            }
          }
        } else {
          StartPageView(groupName: browser.currentGroup.name,
            isSearchEnabled: !isActionMenuVisible && !browser.isClearingData,
            favorites: favorites, onOpen: browser.load)
            .id(browser.selectedTabID)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(uiColor: .systemBackground))
      .contentShape(Rectangle())
      .simultaneousGesture(DragGesture(minimumDistance: 15).onEnded { value in
        guard !isActionMenuVisible, !browser.isClearingData,
              abs(value.translation.width) > abs(value.translation.height) else { return }
        if value.startLocation.x >= geometry.size.width - 24,
           value.translation.width < -60 || value.predictedEndTranslation.width < -120 {
          isActionMenuVisible = true
        } else if value.startLocation.x <= 24, value.translation.width > 60, browser.canGoBack {
          browser.goBack()
        }
      })
    }
  }

  private var actionMenu: some View {
    ZStack {
      TabPreviewBackground(
        previews: browser.previews,
        motion: previewMotion,
        tab: menuTabs.first { $0.id == previewTabID }
      )
      Color.clear
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { dismissMenu() }
        .accessibilityHidden(true)

      GeometryReader { geometry in
        Group {
          if isEditingAddress {
            addressEntry
              .padding(.horizontal, 32)
          } else {
            TabSwitcher(
              tabs: menuTabs,
              selectedTabID: menuSelectedTabID,
              previewTabID: $previewTabID,
              onSelect: browser.selectTab,
              onEdit: editTab,
              onDismiss: dismissMenu,
              onScrollCommit: commitScrolledTab,
              previewMotion: previewMotion
            )
            .id(menuGroupID)
            .allowsHitTesting(previewGroupID == nil)
            .frame(height: min(TabSwitcher.maximumCenteredHeight,
                               max(48, geometry.size.height - 2 * max(112, bottomActionsHeight + 20))))
          }
        }
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(browser.isClearingData)
      }
    }
    .overlay(alignment: .top) {
      HStack(alignment: .top, spacing: 8) {
        // Balance the two buttons on the right so group centers match the screen center.
        Color.clear
          .frame(width: 44, height: 88)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        TabGroupSwitcher(groups: browser.groups, selectedID: browser.selectedGroupID, onPreview: previewGroup) { id in
          previewMotion.reset(reduceMotion: reduceMotion)
          browser.selectGroup(id)
          previewGroupID = nil
          previewTabID = browser.selectedTabID
        }
        VStack(spacing: 0) {
          Button {
            isAddressFocused = false
            isEditingAddress = false
            isSettingsVisible = true
          } label: {
            menuIcon("설정", systemImage: "gearshape")
          }
          Button {
            previewMotion.reset(reduceMotion: reduceMotion)
            isAddressFocused = false
            newGroupName = ""
            isAddingGroup = true
          } label: {
            menuIcon("탭 그룹 추가", systemImage: "plus")
          }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
      }
      .padding(12)
      .disabled(browser.isClearingData)
    }
    .overlay(alignment: .bottom) {
      bottomActions
        .disabled(previewGroupID != nil)
        .padding(.horizontal, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomActionsHeight = $0 }
        .opacity(isEditingAddress ? 0 : 1)
        .allowsHitTesting(!isEditingAddress)
        .accessibilityHidden(isEditingAddress)
    }
    .accessibilityAction(.escape) { dismissMenu() }
  }

  private var menuGroupID: UUID { previewGroupID ?? browser.selectedGroupID }

  private var menuTabs: [BrowserTab] {
    browser.tabs.filter { $0.owningGroupID == menuGroupID }
  }

  private var menuSelectedTabID: UUID {
    if menuGroupID == browser.selectedGroupID { return browser.selectedTabID }
    let rememberedID = browser.groups.first { $0.id == menuGroupID }?.selectedTabID
    return menuTabs.first { $0.id == rememberedID }?.id ?? menuTabs.first?.id ?? browser.selectedTabID
  }

  private func previewGroup(_ id: UUID) {
    guard previewGroupID != id else { return }
    previewMotion.reset(reduceMotion: reduceMotion)
    isEditingAddress = false
    isAddressFocused = false
    previewGroupID = id
    previewTabID = menuTabs.first { $0.id == menuSelectedTabID }?.id
  }

  private var addressEntry: some View {
    TextField("", text: $address, selection: $addressSelection)
      .textFieldStyle(.plain)
      .keyboardType(.webSearch)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .submitLabel(.go)
      .focused($isAddressFocused)
      .onSubmit { openAddress() }
      .accessibilityLabel("웹 주소 또는 검색어")
      .onAppear { isAddressFocused = true }
      .font(.title2.weight(.medium))
      .multilineTextAlignment(.center)
      .foregroundStyle(.primary)
      .frame(minHeight: 44)
  }

  private func editTab(_ id: UUID) {
    guard browser.currentTabs.contains(where: { $0.id == id }) else { return }
    browser.selectTab(id)
    previewTabID = id
    address = browser.addressText
    addressSelection = nil
    isEditingAddress = true
  }

  private func selectPreviewTab() {
    if let id = previewTabID, browser.currentTabs.contains(where: { $0.id == id }) { browser.selectTab(id) }
  }

  private var bottomActions: some View {
    VStack(spacing: 4) {
      if let statusMessage = browser.statusMessage {
        Text(statusMessage)
          .font(.caption)
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
          .accessibilityAddTraits(.updatesFrequently)
          .allowsHitTesting(false)
      }

      BrowserBottomMenu(showsForward: isForwardNavigationEnabled) { action in
        bottomActionButton(action)
      }
      .font(.system(size: 24))
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .opacity(0.7)
      .disabled(browser.isClearingData)
    }
  }

  @ViewBuilder
  private func bottomActionButton(_ action: BrowserMenuAction) -> some View {
    switch action {
    case .back:
      Button {
        selectPreviewTab()
        browser.goBack()
        previewTabID = browser.selectedTabID
        dismissMenu()
      } label: {
        menuIcon("뒤로 가기", systemImage: "chevron.backward", size: 52)
      }
      .disabled(!browser.canNavigateBack(in: previewTabID))
    case .forward:
      Button {
        selectPreviewTab()
        browser.webView.goForward()
        dismissMenu()
      } label: {
        menuIcon("앞으로 가기", systemImage: "chevron.forward", size: 52)
      }
      .disabled(!browser.canNavigateForward(in: previewTabID))
    case .newTab:
      Button {
        browser.addTab()
        previewTabID = browser.selectedTabID
        dismissMenu()
      } label: {
        menuIcon("새 탭", systemImage: "plus", size: 52)
      }
    case .closeTab:
      Button {
        browser.closeTab(previewTabID ?? browser.selectedTabID, selectNeighbor: true)
        previewTabID = browser.selectedTabID
      } label: {
        menuIcon("탭 닫기", systemImage: "minus.square", size: 52)
      }
    case .reload:
      Button {
        selectPreviewTab()
        if browser.isLoading { browser.stopLoading() }
        else { browser.reload() }
        dismissMenu()
      } label: {
        menuIcon(browser.isLoadingTab(previewTabID) ? "로딩 중지" : "새로고침",
                 systemImage: browser.isLoadingTab(previewTabID) ? "xmark" : "arrow.clockwise", size: 52)
      }
      .disabled(menuTabs.first { $0.id == previewTabID }?.isStartPage == true && !browser.isLoadingTab(previewTabID) && browser.navigationFailure == nil)
    case .home:
      Button {
        selectPreviewTab()
        browser.load(BrowserModel.homeURL)
        previewTabID = browser.selectedTabID
        dismissMenu()
      } label: {
        menuIcon("홈", systemImage: "house", size: 52)
      }
    case .favorite:
      Button {
        selectPreviewTab()
        if let favorite = favorites.favorite(for: browser.currentURL) {
          favorites.remove(id: favorite.id)
          browser.statusMessage = "즐겨찾기에서 삭제했습니다."
        } else if favorites.add(url: browser.currentURL, title: browser.webView.title ?? "") != nil {
          browser.statusMessage = "즐겨찾기에 추가했습니다."
        }
      } label: {
        let url = menuTabs.first { $0.id == previewTabID }?.url ?? browser.currentURL
        menuIcon(favorites.contains(url: url) ? "즐겨찾기 삭제" : "즐겨찾기 추가",
                 systemImage: favorites.contains(url: url) ? "star.fill" : "star", size: 52)
      }
      .disabled(menuTabs.first { $0.id == previewTabID }?.isStartPage != false)
    case .keepAlive:
      Button {
        selectPreviewTab()
        browser.toggleKeepAlive()
      } label: {
        let isPinned = browser.isKeepAlivePinned(in: previewTabID)
        menuIcon(isPinned ? "Keep Alive 고정 해제" : "Keep Alive 고정",
                 systemImage: isPinned ? "pin.fill" : "pin", size: 52)
      }
      .accessibilityValue(browser.isKeepAlivePinned(in: previewTabID) ? "고정됨" : "자동 관리")
      .accessibilityIdentifier("keepAliveButton")
    case .translate:
      Button {
        selectPreviewTab()
        isAddressFocused = false
        isEditingAddress = false
        isTranslationVisible = true
      } label: {
        menuIcon("웹사이트 번역", systemImage: "translate", size: 52)
      }
      .disabled(menuTabs.first { $0.id == previewTabID }?.isStartPage != false)
    case .clearCache:
      Button(action: browser.clearCache) {
        if browser.isClearingCache {
          ProgressView().frame(width: 52, height: 64)
        } else {
          menuIcon("캐시 삭제", systemImage: "externaldrive.badge.minus", size: 52)
        }
      }
      .accessibilityLabel("캐시 삭제")
    case .clearHistory:
      Button(role: .destructive, action: browser.clearHistory) {
        if browser.isClearingHistory {
          ProgressView().frame(width: 52, height: 64)
        } else {
          menuIcon("방문 기록·사이트 데이터 삭제", systemImage: "clock.arrow.circlepath", size: 52)
        }
      }
      .accessibilityLabel("방문 기록·사이트 데이터 삭제")
    }
  }

  private func menuIcon(_ title: String, systemImage: String, size: CGFloat = 44) -> some View {
    Label(title, systemImage: systemImage)
      .labelStyle(.iconOnly)
      .frame(width: size, height: size == 44 ? 44 : 64)
      .contentShape(Rectangle())
  }

  private func openAddress() {
    let current = browser.navigationFailure?.url ?? browser.currentURL
    guard let url = BrowserModel.url(from: current.browserAddressInput(address)) else { return }
    browser.load(url)
    previewTabID = browser.selectedTabID
    dismissMenu()
  }

  private func dismissMenu() {
    previewMotion.cancel()
    selectPreviewTab()
    isAddressFocused = false
    isEditingAddress = false
    addressSelection = nil
    isActionMenuVisible = false
  }

  private func commitScrolledTab(_ id: UUID) {
    guard isActionMenuVisible, !isSettingsVisible, !isTranslationVisible, !isAddingGroup, !isEditingAddress,
          scenePhase == .active, !browser.isClearingData,
          browser.currentTabs.contains(where: { $0.id == id }) else { return }
    previewTabID = id
    // Finger release commits immediately, including removal of the menu.
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) { dismissMenu() }
  }
}

struct WebView: UIViewRepresentable {
  let webView: WKWebView
  @Binding var isActionMenuVisible: Bool
  let canReturnToOpener: () -> Bool
  let onGoBack: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      isActionMenuVisible: $isActionMenuVisible,
      canReturnToOpener: canReturnToOpener,
      onGoBack: onGoBack
    )
  }

  func makeUIView(context: Context) -> WKWebView {
    // WebKit couples both directions. Keep its back-page previews and block
    // forward navigation independently of the right-edge search gesture.
    webView.semanticContentAttribute = .forceLeftToRight
    webView.allowsBackForwardNavigationGestures = true
    // BrowserWebView supplies a scrollable top inset instead of reserving a
    // permanent safe area above the web view.
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.scrollView.alwaysBounceVertical = true
    context.coordinator.attachControls(to: webView)
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    context.coordinator.isActionMenuVisible = $isActionMenuVisible
    context.coordinator.canReturnToOpener = canReturnToOpener
    context.coordinator.onGoBack = onGoBack
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    coordinator.detachControls(from: webView)
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var isActionMenuVisible: Binding<Bool>
    var canReturnToOpener: () -> Bool
    var onGoBack: () -> Void
    private weak var webView: WKWebView?
    private var menuGesture: UIScreenEdgePanGestureRecognizer?
    private var forwardSwipeBlocker: UIPanGestureRecognizer?
    private var returnToOpenerGesture: UIScreenEdgePanGestureRecognizer?
    private var refreshControl: UIRefreshControl?
    private var loadingObservation: NSKeyValueObservation?

    init(isActionMenuVisible: Binding<Bool>, canReturnToOpener: @escaping () -> Bool,
         onGoBack: @escaping () -> Void) {
      self.isActionMenuVisible = isActionMenuVisible
      self.canReturnToOpener = canReturnToOpener
      self.onGoBack = onGoBack
    }

    func attachControls(to webView: WKWebView) {
      self.webView = webView
      let blocker = UIPanGestureRecognizer(target: nil, action: nil)
      blocker.delegate = self
      blocker.cancelsTouchesInView = false
      forwardSwipeBlocker = blocker
      // Make WebKit's installed navigation pans wait for our direction check.
      // A rightward (back) swipe passes; a leftward (forward) swipe is consumed.
      for navigationGesture in webView.gestureRecognizers ?? [] {
        if navigationGesture is UIPanGestureRecognizer {
          navigationGesture.require(toFail: blocker)
        }
      }
      webView.addGestureRecognizer(blocker)

      // WebKit handles normal back navigation. At the first page of a tab
      // opened by a site, a left-edge swipe returns to its opener instead.
      let returnGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(returnToOpener(_:)))
      returnGesture.edges = .left
      returnGesture.delegate = self
      returnGesture.maximumNumberOfTouches = 1
      returnToOpenerGesture = returnGesture
      for navigationGesture in webView.gestureRecognizers ?? [] {
        if isWebKitNavigationPan(navigationGesture) {
          navigationGesture.require(toFail: returnGesture)
        }
      }
      webView.addGestureRecognizer(returnGesture)

      let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(openMenu(_:)))
      gesture.edges = .right
      gesture.delegate = self
      gesture.maximumNumberOfTouches = 1
      webView.addGestureRecognizer(gesture)
      menuGesture = gesture

      let refresh = UIRefreshControl()
      refresh.addTarget(self, action: #selector(refreshPage(_:)), for: .valueChanged)
      webView.scrollView.refreshControl = refresh
      refreshControl = refresh
      loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
        guard change.newValue == false else { return }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.webView?.isLoading == false,
                self.refreshControl?.isRefreshing == true else { return }
          self.refreshControl?.endRefreshing()
        }
      }
    }

    func detachControls(from webView: WKWebView) {
      loadingObservation?.invalidate()
      loadingObservation = nil
      refreshControl?.endRefreshing()
      webView.scrollView.refreshControl = nil
      refreshControl = nil
      if let menuGesture {
        webView.removeGestureRecognizer(menuGesture)
      }
      if let forwardSwipeBlocker {
        webView.removeGestureRecognizer(forwardSwipeBlocker)
      }
      if let returnToOpenerGesture {
        webView.removeGestureRecognizer(returnToOpenerGesture)
      }
      menuGesture = nil
      forwardSwipeBlocker = nil
      returnToOpenerGesture = nil
      self.webView = nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let webView, !isActionMenuVisible.wrappedValue,
            let gesture = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let velocity = gesture.velocity(in: webView)
      if gestureRecognizer === returnToOpenerGesture {
        return !webView.canGoBack && canReturnToOpener()
          && velocity.x > 0 && abs(velocity.x) > abs(velocity.y)
      }
      return velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Also cover navigation recognizers WebKit installs after initial setup.
      (gestureRecognizer === forwardSwipeBlocker || gestureRecognizer === returnToOpenerGesture)
        && isWebKitNavigationPan(otherGestureRecognizer)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      if gestureRecognizer === forwardSwipeBlocker {
        // The blocker only suppresses browser navigation. Page scrolling,
        // carousels, video controls and our edge menu can still recognize.
        return !isWebKitNavigationPan(otherGestureRecognizer)
      }
      if otherGestureRecognizer === forwardSwipeBlocker {
        return !isWebKitNavigationPan(gestureRecognizer)
      }
      return otherGestureRecognizer === webView?.scrollView.panGestureRecognizer
    }

    private func isWebKitNavigationPan(_ gesture: UIGestureRecognizer) -> Bool {
      gesture is UIPanGestureRecognizer
        && gesture.view === webView
        && gesture !== menuGesture
        && gesture !== forwardSwipeBlocker
        && gesture !== returnToOpenerGesture
    }

    @objc private func returnToOpener(_ gesture: UIScreenEdgePanGestureRecognizer) {
      guard gesture.state == .ended, let webView, !isActionMenuVisible.wrappedValue,
            !webView.canGoBack, canReturnToOpener() else { return }
      let distance = gesture.translation(in: webView).x
      let velocity = gesture.velocity(in: webView).x
      guard distance > 60 || (distance > 15 && velocity > 500) else { return }
      onGoBack()
    }

    @objc private func openMenu(_ gesture: UIScreenEdgePanGestureRecognizer) {
      guard gesture.state == .ended, let webView,
            !isActionMenuVisible.wrappedValue else { return }
      let distance = -gesture.translation(in: webView).x
      let velocity = -gesture.velocity(in: webView).x
      guard distance > 60 || (distance > 15 && velocity > 500) else { return }
      isActionMenuVisible.wrappedValue = true
    }

    @objc private func refreshPage(_ control: UIRefreshControl) {
      guard let webView, !isActionMenuVisible.wrappedValue else {
        control.endRefreshing()
        return
      }
      if webView.reload() == nil { control.endRefreshing() }
    }
  }
}

#Preview {
  ContentView()
}
